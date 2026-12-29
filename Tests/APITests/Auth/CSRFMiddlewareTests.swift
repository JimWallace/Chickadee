import Core
import Testing
import VaporTesting

@testable import APIServer

/// `CSRFMiddleware` replaced the `vapor-community/CSRF` package. These tests pin
/// what it must keep: safe methods pass, an unsafe method needs a token from
/// the same session, and the token format is the package's, so a page rendered
/// before the deploy still validates after it.
@Suite(.timeLimit(.minutes(1))) struct CSRFMiddlewareTests {

    /// A session secret that `/seed` writes, as the package would have.
    private static let knownSecret = "00112233445566778899aabbccddeeff"

    private func makeApp() async throws -> Application {
        let app = try await Application.make(.testing)
        app.sessions.use(.memory)
        app.middleware.use(app.sessions.middleware)
        app.get("token") { req in CSRFMiddleware.createToken(from: req) }
        app.get("seed") { req -> String in
            req.session.data["CSRFSecret"] = Self.knownSecret
            return "seeded"
        }
        let protected = app.grouped(CSRFMiddleware())
        protected.get("read") { _ in "read" }
        protected.on(.OPTIONS, "read") { _ in "options" }
        protected.post("write") { _ in "written" }
        return app
    }

    /// The token and session cookie from one GET of `path`.
    private func fetch(_ path: String, on app: Application) async throws -> (body: String, cookie: String) {
        var body = ""
        var cookie = ""
        try await app.asyncTest(.GET, path) { res in
            body = res.body.string
            let setCookie = try #require(res.headers.first(name: .setCookie))
            cookie = String(setCookie.prefix { $0 != ";" })
        }
        return (body, cookie)
    }

    private func post(
        token: String?, asFormField: Bool = false, header: String = "x-csrf-token", cookie: String,
        on app: Application
    ) async throws -> (status: HTTPStatus, body: String) {
        var result: (HTTPStatus, String) = (.ok, "")
        try await app.asyncTest(
            .POST, "write",
            beforeRequest: { req in
                req.headers.add(name: .cookie, value: cookie)
                guard let token else { return }
                if asFormField {
                    try req.content.encode(["_csrf": token], as: .urlEncodedForm)
                } else {
                    req.headers.add(name: header, value: token)
                }
            },
            afterResponse: { res in result = (res.status, res.body.string) })
        return result
    }

    @Test func aSafeMethodNeedsNoToken() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "read") { res in
                #expect(res.status == .ok)
                #expect(res.body.string == "read")
            }
        }
    }

    @Test func aTokenFromTheSameSessionPassesInAHeader() async throws {
        try await withApp(try await makeApp()) { app in
            let (token, cookie) = try await fetch("token", on: app)
            let result = try await post(token: token, cookie: cookie, on: app)
            #expect(result.status == .ok)
            #expect(result.body == "written")
        }
    }

    @Test func aTokenFromTheSameSessionPassesInTheFormField() async throws {
        try await withApp(try await makeApp()) { app in
            let (token, cookie) = try await fetch("token", on: app)
            let result = try await post(token: token, asFormField: true, cookie: cookie, on: app)
            #expect(result.status == .ok)
        }
    }

    @Test func aMissingTokenIsRefused() async throws {
        try await withApp(try await makeApp()) { app in
            let (_, cookie) = try await fetch("token", on: app)
            let result = try await post(token: nil, cookie: cookie, on: app)
            #expect(result.status == .forbidden)
            #expect(result.body.contains("No CSRF token provided."))
        }
    }

    @Test func aChangedTokenIsRefused() async throws {
        try await withApp(try await makeApp()) { app in
            let (token, cookie) = try await fetch("token", on: app)
            let changed = String(token.dropLast()) + (token.hasSuffix("0") ? "1" : "0")
            let result = try await post(token: changed, cookie: cookie, on: app)
            #expect(result.status == .forbidden)
            #expect(result.body.contains("Invalid CSRF token."))
        }
    }

    @Test func aTokenFromAnotherSessionIsRefused() async throws {
        try await withApp(try await makeApp()) { app in
            let (token, _) = try await fetch("token", on: app)
            let (_, otherCookie) = try await fetch("token", on: app)
            let result = try await post(token: token, cookie: otherCookie, on: app)
            #expect(result.status == .forbidden)
        }
    }

    /// A token in the package's format, made from the session secret, passes.
    /// This is the compatibility promise for pages open during a deploy.
    @Test func aTokenInThePackageFormatPasses() async throws {
        try await withApp(try await makeApp()) { app in
            let (_, cookie) = try await fetch("seed", on: app)
            let salt = "0123456789abcdef"
            let digest = SHA256.hash(data: Array("\(salt)-\(Self.knownSecret)".utf8))
            let token = "\(salt)-\(digest.map { String(cFormat: "%02x", $0) }.joined())"
            let result = try await post(token: token, cookie: cookie, on: app)
            #expect(result.status == .ok)
        }
    }

    /// HEAD and OPTIONS change nothing, so they need no token either. Vapor
    /// answers HEAD with the GET route.
    @Test func headAndOptionsNeedNoToken() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.HEAD, "read") { res in
                #expect(res.status == .ok)
            }
            try await app.asyncTest(.OPTIONS, "read") { res in
                #expect(res.status == .ok)
                #expect(res.body.string == "options")
            }
        }
    }

    /// A token is a 16-hex-digit salt, a dash and a 64-hex-digit SHA-256
    /// digest. Each token has a new salt, and each token of the session passes.
    @Test func eachTokenHasANewSaltAndEveryTokenOfTheSessionPasses() async throws {
        try await withApp(try await makeApp()) { app in
            let (first, cookie) = try await fetch("token", on: app)
            var second = ""
            try await app.asyncTest(
                .GET, "token", beforeRequest: { req in req.headers.add(name: .cookie, value: cookie) },
                afterResponse: { res in second = res.body.string })
            for token in [first, second] {
                let parts = token.split(separator: "-", omittingEmptySubsequences: false)
                #expect(parts.count == 2)
                let hex = Set("0123456789abcdef")
                #expect(parts.first?.count == 16)
                #expect(parts.last?.count == 64)
                #expect(token.allSatisfy { hex.contains($0) || $0 == "-" })
                #expect(try await post(token: token, cookie: cookie, on: app).status == .ok)
            }
            #expect(first.prefix(16) != second.prefix(16))
        }
    }

    /// A token with a correct prefix, but shorter or longer than the real
    /// token, is refused: the comparison checks the length first.
    @Test func aTruncatedOrExtendedTokenIsRefused() async throws {
        try await withApp(try await makeApp()) { app in
            let (token, cookie) = try await fetch("token", on: app)
            for changed in [String(token.dropLast()), String(token.dropLast(32)), token + "0"] {
                let result = try await post(token: changed, cookie: cookie, on: app)
                #expect(result.status == .forbidden)
                #expect(result.body.contains("Invalid CSRF token."))
            }
        }
    }

    /// The retrieval reads the token under each header name that the
    /// `vapor-community/CSRF` package accepted, not only `x-csrf-token`.
    @Test(arguments: ["_csrf", "csrf-token", "xsrf-token", "x-csrf-token", "x-xsrf-token", "x-csrftoken"])
    func eachAcceptedHeaderNameCarriesTheToken(_ header: String) async throws {
        try await withApp(try await makeApp()) { app in
            let (token, cookie) = try await fetch("token", on: app)
            let result = try await post(token: token, header: header, cookie: cookie, on: app)
            #expect(result.status == .ok)
            #expect(result.body == "written")
        }
    }

    /// A header that the retrieval does not accept is not a token, so the
    /// request is refused as a request with no token.
    @Test func aTokenUnderAnotherHeaderNameIsNotRead() async throws {
        try await withApp(try await makeApp()) { app in
            let (token, cookie) = try await fetch("token", on: app)
            let result = try await post(token: token, header: "x-token", cookie: cookie, on: app)
            #expect(result.status == .forbidden)
            #expect(result.body.contains("No CSRF token provided."))
        }
    }

    /// A miss logs one `csrf_token_missing` warning with the method, the path,
    /// the content type and the content length, so a 403 in production tells
    /// a lost body from a form without the field.
    @Test func aMissingTokenLogsTheRequestShape() async throws {
        let capture = CapturedLog()
        let app = try await makeApp()
        app.logger = capture.logger
        try await withApp(app) { app in
            let (_, cookie) = try await fetch("token", on: app)
            try await app.asyncTest(
                .POST, "write",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: cookie)
                    try req.content.encode(["name": "value"], as: .urlEncodedForm)
                },
                afterResponse: { res in #expect(res.status == .forbidden) })
        }
        let lines = capture.messages(at: .warning, containing: "csrf_token_missing")
        #expect(
            lines == [
                "csrf_token_missing method=POST path=/write "
                    + "content-type=application/x-www-form-urlencoded; charset=utf-8 content-length=10"
            ])
    }

    /// A request that carries a token logs no `csrf_token_missing` line.
    @Test func aTokenInTheFormFieldLogsNoMiss() async throws {
        let capture = CapturedLog()
        let app = try await makeApp()
        app.logger = capture.logger
        try await withApp(app) { app in
            let (token, cookie) = try await fetch("token", on: app)
            let result = try await post(token: token, asFormField: true, cookie: cookie, on: app)
            #expect(result.status == .ok)
        }
        #expect(capture.messages(containing: "csrf_token_missing").isEmpty)
    }
}
