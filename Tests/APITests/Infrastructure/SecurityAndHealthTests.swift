import Core
import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import APIServer

@Suite struct SecurityAndHealthTests {

    private struct InjectAuthMiddleware: AsyncMiddleware {
        let user: APIUser?

        func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
            if let user {
                request.auth.login(user)
            }
            return try await next.respond(to: request)
        }
    }

    private func makeUser(id: UUID = UUID(), role: String) -> APIUser {
        APIUser(id: id, username: "test-\(role)-\(id.uuidString)", passwordHash: "unused", role: role)
    }

    private func makeNamespaceApp(user: APIUser?) async throws -> Application {
        try await makeTestingApplication { app in
            // The namespace guard now resolves per-course staff status through
            // `req.db` (#417 Slice G), so the app needs a database — it used to read
            // the global `caller.isInstructor` off the injected user with no DB.
            try await configureTestDatabase(app)
            app.middleware.use(InjectAuthMiddleware(user: user))
            app.middleware.use(UserFileNamespaceMiddleware())
            app.get("ok") { _ in
                Response(status: .ok, body: .init(string: "ok"))
            }
            app.get("jupyterlite", "files", "users", ":userID", "assignment.ipynb") { _ in
                Response(status: .ok, body: .init(string: "notebook"))
            }
        }
    }

    private func makeSecurityHeadersApp() async throws -> Application {
        let app = try await Application.make(.testing)
        app.middleware.use(SecurityHeadersMiddleware())
        app.get("headers") { _ in
            Response(status: .ok, body: .init(string: "ok"))
        }
        app.get("htmlpage") { _ -> Response in
            let res = Response(status: .ok, body: .init(string: "<html></html>"))
            res.headers.contentType = .html
            return res
        }
        // Mimics the MCP consent page: a handler that relaxes form-action +
        // COOP for a single response so its Authorize-button redirect to a
        // cross-origin connector isn't blocked.
        app.get("consent-style") { req -> Response in
            SecurityHeadersMiddleware.allowFormAction("https://app.example", on: req)
            SecurityHeadersMiddleware.setOpenerPolicy("same-origin-allow-popups", on: req)
            return Response(status: .ok, body: .init(string: "ok"))
        }
        return app
    }

    private func makeErrorPageApp() async throws -> Application {
        let app = try await Application.make(.testing)
        app.middleware.use(ErrorPageMiddleware())
        app.get("api", "boom") { _ async throws -> Response in
            throw Abort(.badRequest, reason: "api exploded")
        }
        app.get("boom") { _ async throws -> Response in
            throw Abort(.notFound, reason: "page missing")
        }
        // Bare `Abort` sites (no `reason:`) — used to verify the friendlyReason
        // substitution that makes user-facing output consistent with the
        // explicit-reason path.
        app.get("bare-404") { _ async throws -> Response in throw Abort(.notFound) }
        app.get("bare-403") { _ async throws -> Response in throw Abort(.forbidden) }
        app.get("bare-400") { _ async throws -> Response in throw Abort(.badRequest) }
        // Mirrors how the vendored CSRF middleware aborts on a token mismatch.
        app.get("csrf-fail") { _ async throws -> Response in
            throw Abort(.forbidden, reason: "Invalid CSRF token.")
        }
        app.get("api", "bare-500") { _ async throws -> Response in
            throw Abort(.internalServerError)
        }
        // The runner's routes are machine routes too, as `/api/` is.
        app.get("worker", "boom") { _ async throws -> Response in
            throw Abort(.conflict, reason: "job already claimed")
        }
        // A reason with a quote and a backslash, which the JSON body escapes.
        app.get("api", "quoted") { _ async throws -> Response in
            throw Abort(.badRequest, reason: #"bad "name" in C:\temp"#)
        }
        // A CSRF rejection on a machine route keeps its own reason.
        app.get("api", "csrf-fail") { _ async throws -> Response in
            throw Abort(.forbidden, reason: "Invalid CSRF token.")
        }
        // A reason that names CSRF on a status other than 403 is not a CSRF
        // rejection.
        app.get("csrf-bad-request") { _ async throws -> Response in
            throw Abort(.badRequest, reason: "The csrf field is malformed.")
        }
        // An error that is not an `AbortError`.
        app.get("api", "crash") { _ async throws -> Response in
            throw ErrorPageProbeError.internalDetail
        }
        return app
    }

    private func makeHealthApp(withDatabase: Bool) async throws -> Application {
        try await makeTestingApplication { app in
            if withDatabase {
                try await configureTestDatabase(app)
            }
            try app.register(collection: HealthRoutes())
        }
    }

    @Test func userFileNamespaceAllowsStudentOwnNamespace() async throws {
        let userID = UUID()
        try await withApp(try await makeNamespaceApp(user: makeUser(id: userID, role: "student"))) { app in
            try await app.asyncTest(.GET, "/jupyterlite/files/users/\(userID.uuidString.lowercased())/assignment.ipynb")
            { res in
                #expect(res.status == .ok)
            }
        }
    }

    @Test func userFileNamespaceRejectsDifferentStudentNamespace() async throws {
        try await withApp(try await makeNamespaceApp(user: makeUser(role: "student"))) { app in
            try await app.asyncTest(.GET, "/jupyterlite/files/users/\(UUID().uuidString.lowercased())/assignment.ipynb")
            { res in
                #expect(res.status == .forbidden)
            }
        }
    }

    @Test func userFileNamespaceRefusesCourseStaffOutsideTheirSetups() async throws {
        // Staff in a course do NOT reach another user's folder outside a setup
        // of that course (#2895). Before #2895 staff in ANY course reached
        // every folder, so a TA read other courses' solutions. The per-setup
        // cases are in `UserFileAccessTests`.
        let staff = makeUser(role: "student")
        try await withApp(try await makeNamespaceApp(user: staff)) { app in
            // Persist the staff user: the enrollment's FK to `users` is enforced
            // on Postgres, and the injected auth user isn't otherwise saved.
            try await staff.save(on: app.db)
            let course = try await makeTestCourse(on: app, code: "NSSTAFF", mode: .closed)
            try await APICourseEnrollment(
                userID: try staff.requireID(), courseID: try course.requireID(), role: .instructor
            ).save(on: app.db)
            try await app.asyncTest(.GET, "/jupyterlite/files/users/\(UUID().uuidString.lowercased())/assignment.ipynb")
            { res in
                #expect(res.status == .forbidden)
            }
        }
    }

    @Test func userFileNamespaceAllowsAdminAcrossNamespaces() async throws {
        try await withApp(try await makeNamespaceApp(user: makeUser(role: "admin"))) { app in
            try await app.asyncTest(.GET, "/jupyterlite/files/users/\(UUID().uuidString.lowercased())/assignment.ipynb")
            { res in
                #expect(res.status == .ok)
            }
        }
    }

    @Test func userFileNamespaceRequiresAuthenticationForGuardedPaths() async throws {
        try await withApp(try await makeNamespaceApp(user: nil)) { app in
            try await app.asyncTest(.GET, "/jupyterlite/files/users/\(UUID().uuidString.lowercased())/assignment.ipynb")
            { res in
                #expect(res.status == .unauthorized)
            }
        }
    }

    @Test func userFileNamespaceIgnoresUnguardedPaths() async throws {
        try await withApp(try await makeNamespaceApp(user: nil)) { app in
            try await app.asyncTest(.GET, "/ok") { res in
                #expect(res.status == .ok)
            }
        }
    }

    @Test func securityHeadersMiddlewareAddsExpectedHeaders() async throws {
        try await withApp(try await makeSecurityHeadersApp()) { app in
            try await app.asyncTest(.GET, "/headers") { res in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: "X-Content-Type-Options") == "nosniff")
                #expect(res.headers.first(name: "X-Frame-Options") == "SAMEORIGIN")
                #expect(res.headers.first(name: "Referrer-Policy") == "strict-origin-when-cross-origin")
                #expect(res.headers.first(name: "Cross-Origin-Opener-Policy") == "same-origin")
                #expect(res.headers.first(name: "Cross-Origin-Resource-Policy") == "same-origin")
            }
        }
    }

    @Test func htmlResponsesAreNotCacheable() async throws {
        // After logout the browser must re-request from the server rather than
        // show a cached, logged-in dashboard. Authenticated pages are HTML, so
        // every text/html response carries Cache-Control: no-store.
        try await withApp(try await makeSecurityHeadersApp()) { app in
            try await app.asyncTest(.GET, "/htmlpage") { res in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: .cacheControl) == "no-store")
            }
        }
    }

    @Test func nonHtmlResponsesStayCacheable() async throws {
        // Static assets (Pyodide ~1.4GB, JupyterLite, CodeMirror) must keep
        // their long-lived caching — no-store is scoped to text/html only, so a
        // non-HTML response gets no Cache-Control override from us.
        try await withApp(try await makeSecurityHeadersApp()) { app in
            try await app.asyncTest(.GET, "/headers") { res in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: .contentType)?.hasPrefix("text/html") != true)
                #expect(res.headers.first(name: .cacheControl) == nil)
            }
        }
    }

    @Test func cSPFormActionDefaultsToSelfOnly() async throws {
        try await withApp(try await makeSecurityHeadersApp()) { app in
            try await app.asyncTest(.GET, "/headers") { res in
                let csp = res.headers.first(name: "Content-Security-Policy") ?? ""
                #expect(
                    csp.contains("form-action 'self'"),
                    "expected form-action 'self' in CSP, got: \(csp)"
                )
            }
        }
    }

    @Test func cSPHasNoExternalScriptConnectOrWorkerOrigins() async throws {
        // End-state guard against the #574 regression CLASS (replaces the
        // transitional cSPAllowsEditorKernelPyodideCDN hotfix guard).
        //
        // Every browser runtime — the JupyterLite editor kernel and
        // Chickadee's own Pyodide paths — now loads the one vended,
        // same-origin Pyodide (pyodideUrl = /pyodide/... in
        // Tools/jupyterlite/jupyter-lite.json). So script-src / connect-src /
        // worker-src must carry only same-origin keywords (self, blob:,
        // unsafe-*) and NO http(s) origin. If a CDN dependency ever creeps
        // back in, this fails — paired with verify-jupyterlite.sh's
        // pyodideUrl-is-same-origin check, the editor can't silently revert to
        // a third-party Pyodide while the CSP quietly drifts out of sync.
        try await withApp(try await makeSecurityHeadersApp()) { app in
            try await app.asyncTest(.GET, "/headers") { res in
                let csp = res.headers.first(name: "Content-Security-Policy") ?? ""
                let directives = csp.split(separator: ";").map {
                    $0.trimmingCharacters(in: .whitespaces)
                }
                for name in ["script-src", "connect-src", "worker-src"] {
                    let directive = directives.first { $0.hasPrefix(name + " ") }
                    #expect(directive != nil, "CSP missing \(name) directive; got: \(csp)")
                    #expect(
                        directive?.contains("://") != true,
                        "\(name) must contain no external origins (Pyodide is served same-origin); got: \(directive ?? "<nil>")"
                    )
                }
            }
        }
    }

    @Test func consentPageRelaxesFormActionAndOpenerPolicy() async throws {
        // Regression: the MCP consent Authorize button POSTs and the server
        // 303s to the OAuth client's redirect_uri. Browsers enforce
        // `form-action` across that redirect, so the default `form-action
        // 'self'` silently blocks the hop back to the connector (the consent
        // token burns, the page just sits there — the reported symptom). The
        // page must add the redirect origin to form-action and relax COOP so a
        // popup-driven connector keeps its `window.opener`.
        try await withApp(try await makeSecurityHeadersApp()) { app in
            try await app.asyncTest(.GET, "/consent-style") { res in
                #expect(res.status == .ok)
                let csp = res.headers.first(name: "Content-Security-Policy") ?? ""
                #expect(
                    csp.contains("form-action 'self' https://app.example"),
                    "expected redirect origin in form-action, got: \(csp)"
                )
                #expect(
                    res.headers.first(name: "Cross-Origin-Opener-Policy") == "same-origin-allow-popups"
                )
            }
        }
    }

    @Test func cSPFormActionIncludesIdPOriginWhenSSOConfigured() async throws {
        // Regression: CSP form-action 'self' alone blocks the SSO logout
        // redirect chain (POST /logout → 303 → end_session_endpoint), which
        // Chrome and recent Firefox enforce across redirects.  Loading an
        // OIDC config with an end_session_endpoint must extend form-action
        // with that IdP origin so the "Log out" button actually navigates.
        try await withApp(try await makeSecurityHeadersApp()) { app in
            app.oidcConfig = OIDCConfiguration(
                clientID: "id",
                clientSecret: "secret",
                redirectURI: "http://localhost:8080/auth/sso/callback",
                discovery: OIDCDiscovery(
                    issuer: "https://idp.example.com",
                    authorizationEndpoint: "https://idp.example.com/oauth/authorize",
                    tokenEndpoint: "https://idp.example.com/oauth/token",
                    jwksURI: "https://idp.example.com/oauth/jwks",
                    revocationEndpoint: nil,
                    endSessionEndpoint: "https://idp.example.com/oauth/logout"
                ),
                claimConfig: OIDCClaimConfig()
            )
            try await app.asyncTest(.GET, "/headers") { res in
                let csp = res.headers.first(name: "Content-Security-Policy") ?? ""
                #expect(
                    csp.contains("form-action 'self' https://idp.example.com"),
                    "expected end_session_endpoint origin in form-action, got: \(csp)"
                )
            }
        }
    }

    @Test func cSPOriginExtractionHandlesSchemeHostPort() {
        #expect(
            SecurityHeadersMiddleware.cspOrigin(of: "https://idp.example.com/oauth/logout") == "https://idp.example.com"
        )
        #expect(
            SecurityHeadersMiddleware.cspOrigin(of: "http://127.0.0.1:9001/logout?foo=bar") == "http://127.0.0.1:9001")
        #expect(SecurityHeadersMiddleware.cspOrigin(of: "not a url") == nil)
        #expect(SecurityHeadersMiddleware.cspOrigin(of: "mailto:nobody@example.com") == nil)
    }

    @Test func errorPageMiddlewareReturnsJSONForAPIRoutes() async throws {
        try await withApp(try await makeErrorPageApp()) { app in
            try await app.asyncTest(.GET, "/api/boom") { res in
                #expect(res.status == .badRequest)
                #expect(res.headers.contentType?.description == "application/json; charset=utf-8")
                #expect(res.body.string.contains(#""reason":"api exploded""#))
                // Status code is now included in the JSON envelope for symmetry
                // with the HTML page (where the user sees the big "400" tile).
                #expect(res.body.string.contains(#""status":400"#))
            }
        }
    }

    @Test func errorPageMiddlewareRendersHTMLForBrowserRoutes() async throws {
        try await withApp(try await makeErrorPageApp()) { app in
            try await app.asyncTest(.GET, "/boom") { res in
                #expect(res.status == .notFound)
                #expect(res.headers.contentType == .html)
                // Explicit reason from `Abort(.notFound, reason: "page missing")`
                // is rendered verbatim — the old template hard-coded a canned
                // 404 message that clobbered typed-error context.  The
                // middleware's friendlyReason() only fills in when the reason
                // is empty or matches the generic status reasonPhrase.
                #expect(
                    res.body.string.contains("page missing"),
                    "Explicit Abort reason should render verbatim: \(res.body.string.prefix(400))"
                )
            }
        }
    }

    @Test func errorPageMiddlewareRendersRecoverableMessageForCSRFFailures() async throws {
        // A CSRF rejection means the page's token no longer matches the live
        // session (a stale page after a session change). The bare "Invalid CSRF
        // token." 403 is a confusing dead-end, so browser users get an
        // actionable, recoverable message — and never the raw library reason.
        try await withApp(try await makeErrorPageApp()) { app in
            try await app.asyncTest(.GET, "/csrf-fail") { res in
                #expect(res.status == .forbidden)
                #expect(
                    res.body.string.lowercased().contains("session was refreshed"),
                    "CSRF 403 should render the recoverable message: \(res.body.string.prefix(400))"
                )
                #expect(
                    res.body.string.contains("Invalid CSRF token") == false,
                    "The raw CSRF library reason must not leak to browser users"
                )
            }
        }
    }

    @Test func errorPageMiddlewareSubstitutesFriendlyDefaultsForBareAborts() async throws {
        // The error page may HTML-escape the apostrophe in
        // "couldn't" / "don't" (as `&#39;`), so the assertions look for the
        // apostrophe-free portion of each canonical message.
        try await withApp(try await makeErrorPageApp()) { app in
            try await app.asyncTest(.GET, "/bare-404") { res in
                #expect(res.status == .notFound)
                #expect(
                    res.body.string.contains("find that page"),
                    "Bare 404 should get the friendly default; body did not contain expected substring."
                )
            }
            try await app.asyncTest(.GET, "/bare-403") { res in
                #expect(res.status == .forbidden)
                #expect(
                    res.body.string.contains("have permission to view this page"),
                    "Bare 403 should get the friendly default; body did not contain expected substring."
                )
            }
            try await app.asyncTest(.GET, "/bare-400") { res in
                #expect(res.status == .badRequest)
                #expect(
                    res.body.string.contains("understand that request"),
                    "Bare 400 should get the friendly default; body did not contain expected substring."
                )
            }
        }
    }

    @Test func errorPageMiddlewareJSONEnvelopeIncludesFriendlyDefaultForBareAbort() async throws {
        try await withApp(try await makeErrorPageApp()) { app in
            try await app.asyncTest(.GET, "/api/bare-500") { res in
                #expect(res.status == .internalServerError)
                #expect(res.body.string.contains(#""status":500"#))
                #expect(
                    res.body.string.contains("Something went wrong on our end"),
                    "Bare 500 JSON should get the friendly default: \(res.body.string)"
                )
            }
        }
    }

    /// Mutation batch 107: the middleware once dropped the `/worker/` prefix
    /// test, and the runner then got an HTML page that it cannot read.
    @Test func errorPageMiddlewareReturnsJSONForWorkerRoutes() async throws {
        try await withApp(try await makeErrorPageApp()) { app in
            try await app.asyncTest(.GET, "/worker/boom") { res in
                #expect(res.status == .conflict)
                #expect(res.headers.contentType?.description == "application/json; charset=utf-8")
                #expect(res.body.string == #"{"error":true,"status":409,"reason":"job already claimed"}"#)
            }
        }
    }

    /// Mutation batch 107: without either escape, a quote or a backslash in
    /// the reason makes the JSON body invalid.
    @Test func errorPageMiddlewareJSONEscapesQuotesAndBackslashes() async throws {
        try await withApp(try await makeErrorPageApp()) { app in
            try await app.asyncTest(.GET, "/api/quoted") { res in
                #expect(res.status == .badRequest)
                let body = try JSONDecoder().decode(JSONValue.self, from: Data(res.body.string.utf8))
                guard case .object(let fields) = body else {
                    Issue.record("the JSON error body was not an object: \(res.body.string)")
                    return
                }
                #expect(fields["reason"] == .string(#"bad "name" in C:\temp"#))
                #expect(fields["status"] == .int(400))
            }
        }
    }

    /// Mutation batch 107: the recoverable CSRF text is for browser users
    /// only. A machine client gets the original reason, and the page title
    /// says that the session was refreshed.
    @Test func errorPageMiddlewareKeepsTheCSRFReasonForMachinesAndTitlesThePage() async throws {
        try await withApp(try await makeErrorPageApp()) { app in
            try await app.asyncTest(.GET, "/api/csrf-fail") { res in
                #expect(res.status == .forbidden)
                #expect(res.body.string.contains(#""reason":"Invalid CSRF token.""#))
            }
            try await app.asyncTest(.GET, "/csrf-fail") { res in
                #expect(res.body.string.contains("Session refreshed"))
                #expect(!res.body.string.contains("No access"))
            }
        }
    }

    /// Mutation batch 107: only a 403 is a CSRF rejection. A 400 whose reason
    /// names CSRF keeps its reason and its title.
    @Test func errorPageMiddlewareTreatsOnlyA403AsACSRFRejection() async throws {
        try await withApp(try await makeErrorPageApp()) { app in
            try await app.asyncTest(.GET, "/csrf-bad-request") { res in
                #expect(res.status == .badRequest)
                #expect(res.body.string.contains("The csrf field is malformed."))
                #expect(res.body.string.contains("Request not understood"))
                #expect(!res.body.string.lowercased().contains("session was refreshed"))
            }
        }
    }

    /// Mutation batch 107: an error that is not an `AbortError` is a 500 with
    /// the fixed friendly reason. Its own text is internal detail and must not
    /// reach the client.
    @Test func errorPageMiddlewareMapsAnUnknownErrorToAFriendly500() async throws {
        try await withApp(try await makeErrorPageApp()) { app in
            try await app.asyncTest(.GET, "/api/crash") { res in
                #expect(res.status == .internalServerError)
                #expect(
                    res.body.string == #"{"error":true,"status":500,"reason":"Something went wrong on our end."}"#)
                #expect(!res.body.string.contains("internalDetail"))
            }
        }
    }

    /// Mutation batch 107: the error page shows a "Go back" link to a
    /// same-origin referer.
    @Test func errorPageMiddlewareLinksBackToASameOriginReferer() async throws {
        try await withApp(try await makeErrorPageApp()) { app in
            var headers = HTTPHeaders()
            headers.replaceOrAdd(name: .host, value: "chickadee.test")
            headers.add(name: .referer, value: "https://chickadee.test/instructor")
            try await app.asyncTest(.GET, "/boom", headers: headers) { res in
                #expect(res.status == .notFound)
                #expect(res.body.string.contains(#"href="/instructor""#))
                #expect(res.body.string.contains("Go back"))
            }
        }
    }

    /// Mutation batch 107: each status that `friendlyReason` names has its own
    /// default text. An empty reason gets it, and so does the reason phrase.
    @Test(arguments: [
        (HTTPStatus.unauthorized, "Please sign in to continue."),
        (.methodNotAllowed, "That action isn't allowed here."),
        (.conflict, "That action conflicts with the current state of the resource."),
        (.gone, "That page is no longer available."),
        (.payloadTooLarge, "The upload was too large."),
        (.unprocessableEntity, "We couldn't process that request."),
        (.tooManyRequests, "Too many requests — please slow down and try again in a moment."),
        (.internalServerError, "Something went wrong on our end."),
        (.badGateway, "The service is temporarily unavailable — please try again shortly."),
        (.serviceUnavailable, "The service is temporarily unavailable — please try again shortly."),
        (.gatewayTimeout, "The service is temporarily unavailable — please try again shortly."),
    ])
    func friendlyReasonGivesEachNamedStatusItsDefault(status: HTTPStatus, expected: String) {
        #expect(friendlyReason(status: status, reason: "") == expected)
        #expect(friendlyReason(status: status, reason: status.reasonPhrase) == expected)
    }

    /// Mutation batch 107: an explicit reason comes back trimmed. A status
    /// that `friendlyReason` does not name keeps its reason phrase, and gets
    /// the generic text only when the reason is empty.
    @Test func friendlyReasonTrimsAndFallsBackForAnUnnamedStatus() {
        #expect(friendlyReason(status: .notFound, reason: "  page missing \n") == "page missing")
        #expect(friendlyReason(status: .imATeapot, reason: HTTPStatus.imATeapot.reasonPhrase) == "I'm a teapot")
        #expect(friendlyReason(status: .imATeapot, reason: " ") == "Something went wrong.")
    }

    @Test func friendlyReasonPreservesExplicitContextualReason() {
        // Typed errors like `AppError.notFound(resource: "Assignment 'foo'")`
        // produce a contextual reason ("Assignment 'foo' not found").  The
        // middleware must NOT replace those with the generic default.
        #expect(friendlyReason(status: .notFound, reason: "Assignment 'foo' not found") == "Assignment 'foo' not found")
        #expect(
            friendlyReason(status: .forbidden, reason: "You do not have permission to edit assignments.")
                == "You do not have permission to edit assignments.")
        // But a reason that matches the HTTP reasonPhrase exactly (i.e., a
        // bare `Abort(.notFound)`) gets the friendly substitution.
        #expect(friendlyReason(status: .notFound, reason: "Not Found") == "We couldn't find that page.")
        // Empty reasons get the friendly substitution too.
        #expect(friendlyReason(status: .forbidden, reason: "") == "You don't have permission to view this page.")
        // Whitespace-only reasons are treated as empty.
        #expect(friendlyReason(status: .badRequest, reason: "   ") == "We couldn't understand that request.")
    }

    @Test func healthRouteReturnsOKWhenDatabaseIsReachable() async throws {
        try await withApp(try await makeHealthApp(withDatabase: true)) { app in
            await app.workerActivityStore.markActive(workerID: "worker-1", hostname: "test-host")

            try await app.asyncTest(.GET, "/health") { res in
                #expect(res.status == .ok)
                #expect(res.body.string.contains(#""status":"ok""#))
                #expect(res.body.string.contains(#""db":"ok""#))
                #expect(res.body.string.contains(#""recentActivity":true"#))
            }
        }
    }

    @Test func healthRouteReportsNoRecentRunnerActivityWhenIdle() async throws {
        try await withApp(try await makeHealthApp(withDatabase: true)) { app in
            try await app.asyncTest(.GET, "/health") { res in
                #expect(res.status == .ok)
                #expect(res.body.string.contains(#""status":"ok""#))
                #expect(res.body.string.contains(#""db":"ok""#))
                #expect(res.body.string.contains(#""recentActivity":false"#))
            }
        }
    }
}

/// An error that is not an `AbortError`, for the error page middleware tests.
private enum ErrorPageProbeError: Error {
    case internalDetail
}
