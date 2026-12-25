import Fluent
import Foundation
import JWT
import Testing
import VaporTesting

@testable import APIServer

// `.serialized` because every test mutates process env vars under a single
// helper; without serialization the env mutations would race.  EnvTestLock
// (cross-suite) plus this within-suite serialization keeps the env
// snapshots intact.  TODO(migration): drop after Phase 4 if we move OIDC
// config off env vars.
@Suite(.serialized, .timeLimit(.minutes(2))) struct OIDCTests {

    private struct NoOpJWTAlgorithm: JWTAlgorithm {
        let name = "noop"

        func sign(_ plaintext: some DataProtocol) throws -> [UInt8] {
            Array(plaintext)
        }

        func verify(_ signature: some DataProtocol, signs plaintext: some DataProtocol) throws -> Bool {
            true
        }
    }

    /// Runs `operation` with `values` applied to the environment configuration
    /// reads from.
    ///
    /// This used to build `EnvironmentOverride` values that called `setenv` and
    /// restored on exit, serialized by `withAsyncEnvLock` against the other
    /// env-mutating suites. Nothing writes the process environment now — see
    /// `withTestEnvironment` — so the lock is gone with the writes, and so is
    /// the restore bookkeeping: the binding simply ends.
    private func withEnvironment(
        _ values: [String: String?],
        perform operation: @Sendable () async throws -> Void
    ) async throws {
        try await withTestEnvironment(values) {
            try await operation()
        }
    }

    private func makeOIDCApp(publicBaseURL: String? = nil) async throws -> Application {
        let app = try await Application.make(Environment(name: "testing", arguments: ["test"]))
        app.securityConfiguration = AppSecurityConfiguration(
            publicBaseURL: publicBaseURL.flatMap(URL.init(string:)),
            enforceHTTPS: false,
            trustForwardedProto: true,
            sessionCookieSecure: false,
            sessionIdleTimeoutSeconds: 0,
            sessionIdleWarningSeconds: 0
        )
        return app
    }

    private func makeMockOIDCProvider(
        discoveryPath: String,
        discoveryStatus: HTTPResponseStatus = .ok,
        jwksStatus: HTTPResponseStatus = .ok,
        jwksBody: String = #"{"keys":[]}"#
    ) async throws -> (app: Application, port: Int) {
        var port = 0
        let app = try await makeTestingApplication(
            environment: Environment(name: "testing", arguments: ["test"])
        ) { app in
            app.http.server.configuration.hostname = "127.0.0.1"
            app.http.server.configuration.port = 0

            app.get(.catchall) { req -> Response in
                switch req.url.path {
                case discoveryPath:
                    guard let port = req.application.http.server.shared.localAddress?.port else {
                        throw Abort(.internalServerError, reason: "mock OIDC provider did not bind a port")
                    }
                    let issuerBase = "http://127.0.0.1:\(port)"
                    let issuer = issuerBase + "/issuer"
                    let authorizationEndpoint = issuerBase + "/authorize"
                    let tokenEndpoint = issuerBase + "/token"
                    let jwksURI = issuerBase + "/keys"
                    let discovery = OIDCDiscovery(
                        issuer: issuer,
                        authorizationEndpoint: authorizationEndpoint,
                        tokenEndpoint: tokenEndpoint,
                        jwksURI: jwksURI,
                        revocationEndpoint: nil,
                        endSessionEndpoint: nil
                    )
                    let response = try Response(
                        status: discoveryStatus,
                        body: .init(data: JSONEncoder().encode(discovery))
                    )
                    response.headers.contentType = .json
                    return response
                case "/keys":
                    let response = Response(status: jwksStatus, body: .init(string: jwksBody))
                    response.headers.contentType = .json
                    return response
                default:
                    return Response(status: .notFound)
                }
            }

            app.environment.arguments = ["serve"]
            try await app.asyncBoot()
            try await app.startup()
            guard let bound = app.http.server.shared.localAddress?.port else {
                throw Abort(.internalServerError, reason: "mock OIDC provider did not expose a bound port")
            }
            port = bound
        }
        return (app, port)
    }

    @Test func oidcLoadBuildsRedirectURIAndFetchesDiscoveryFromConfiguredBaseURL() async throws {
        let provider = try await makeMockOIDCProvider(
            discoveryPath: "/oidc/test-client/.well-known/openid-configuration"
        )
        try await withApp(provider.app) { _ in
            try await withEnvironment([
                "OIDC_CLIENT_ID": "test-client",
                "OIDC_CLIENT_SECRET": "super-secret",
                "OIDC_AUTH_SERVER": "http://127.0.0.1:\(provider.port)/oidc/test-client/",
                "OIDC_CALLBACK": "oidc/callback",
                // Mock IdP runs on http://127.0.0.1; allow loopback for test fixtures
                // (issue #563 hardens the validator against production misconfig).
                "OIDC_ALLOW_INSECURE": "true",
            ]) {
                try await withApp(try await makeOIDCApp(publicBaseURL: "https://courses.example.edu/")) { app in
                    let config = try await OIDCConfiguration.load(from: app)

                    #expect(config.clientID == "test-client")
                    #expect(config.clientSecret == "super-secret")
                    #expect(config.redirectURI == "https://courses.example.edu/oidc/callback")
                    #expect(config.discovery.issuer == "http://127.0.0.1:\(provider.port)/issuer")
                }
            }
        }
    }

    @Test func oidcLoadAcceptsFullyQualifiedDiscoveryURLAndDefaultCallback() async throws {
        let provider = try await makeMockOIDCProvider(
            discoveryPath: "/custom/.well-known/openid-configuration"
        )
        try await withApp(provider.app) { _ in
            try await withEnvironment([
                "OIDC_CLIENT_ID": "test-client",
                "OIDC_CLIENT_SECRET": "super-secret",
                "OIDC_AUTH_SERVER": "http://127.0.0.1:\(provider.port)/custom/.well-known/openid-configuration",
                "OIDC_CALLBACK": "",
                "OIDC_ALLOW_INSECURE": "true",
            ]) {
                try await withApp(try await makeOIDCApp()) { app in
                    let config = try await OIDCConfiguration.load(from: app)
                    #expect(config.redirectURI == "http://localhost:8080/auth/sso/callback")
                }
            }
        }
    }

    @Test func oidcLoadFailsWhenClientIDIsMissing() async throws {
        try await withEnvironment([
            "OIDC_CLIENT_ID": "   ",
            "OIDC_CLIENT_SECRET": "super-secret",
            "OIDC_AUTH_SERVER": "",
            "OIDC_CALLBACK": "",
        ]) {
            try await withApp(try await makeOIDCApp()) { app in
                await expectOIDCLoadError(
                    from: app, abortStatus: .internalServerError, messageContains: "OIDC_CLIENT_ID")
            }
        }
    }

    @Test func oidcLoadFailsWhenClientSecretIsMissing() async throws {
        try await withEnvironment([
            "OIDC_CLIENT_ID": "test-client",
            "OIDC_CLIENT_SECRET": "   ",
            "OIDC_AUTH_SERVER": "",
            "OIDC_CALLBACK": "",
        ]) {
            try await withApp(try await makeOIDCApp()) { app in
                await expectOIDCLoadError(
                    from: app, abortStatus: .internalServerError, messageContains: "OIDC_CLIENT_SECRET")
            }
        }
    }

    @Test func oidcLoadFailsWhenDiscoveryFetchReturnsNonOKStatus() async throws {
        let provider = try await makeMockOIDCProvider(
            discoveryPath: "/oidc/test-client/.well-known/openid-configuration",
            discoveryStatus: .badGateway
        )
        try await withApp(provider.app) { _ in
            try await withEnvironment([
                "OIDC_CLIENT_ID": "test-client",
                "OIDC_CLIENT_SECRET": "super-secret",
                "OIDC_AUTH_SERVER": "http://127.0.0.1:\(provider.port)/oidc/test-client",
                "OIDC_ALLOW_INSECURE": "true",
            ]) {
                try await withApp(try await makeOIDCApp()) { app in
                    await expectOIDCLoadError(
                        from: app, abortStatus: .internalServerError, messageContains: "OIDC discovery failed")
                }
            }
        }
    }

    @Test func oidcLoadFailsWhenJWKSFetchReturnsNonOKStatus() async throws {
        let provider = try await makeMockOIDCProvider(
            discoveryPath: "/oidc/test-client/.well-known/openid-configuration",
            jwksStatus: .serviceUnavailable
        )
        try await withApp(provider.app) { _ in
            try await withEnvironment([
                "OIDC_CLIENT_ID": "test-client",
                "OIDC_CLIENT_SECRET": "super-secret",
                "OIDC_AUTH_SERVER": "http://127.0.0.1:\(provider.port)/oidc/test-client",
                "OIDC_ALLOW_INSECURE": "true",
            ]) {
                try await withApp(try await makeOIDCApp()) { app in
                    await expectOIDCLoadError(
                        from: app, abortStatus: .internalServerError, messageContains: "OIDC JWKS fetch failed")
                }
            }
        }
    }

    @Test func oidcLoadFailsWhenJWKSIsMalformed() async throws {
        let provider = try await makeMockOIDCProvider(
            discoveryPath: "/oidc/test-client/.well-known/openid-configuration",
            jwksBody: "not-json"
        )
        try await withApp(provider.app) { _ in
            try await withEnvironment([
                "OIDC_CLIENT_ID": "test-client",
                "OIDC_CLIENT_SECRET": "super-secret",
                "OIDC_AUTH_SERVER": "http://127.0.0.1:\(provider.port)/oidc/test-client",
            ]) {
                try await withApp(try await makeOIDCApp()) { app in
                    await #expect(throws: (any Error).self) {
                        try await OIDCConfiguration.load(from: app)
                    }
                }
            }
        }
    }

    @Test func oidcIDTokenClaimsVerifyAcceptsNonExpiredTokens() async throws {
        let claims = OIDCIDTokenClaims(
            sub: .init(value: "subject"),
            iss: .init(value: "https://issuer.example"),
            aud: .init(value: ["client-id"]),
            exp: .init(value: Date().addingTimeInterval(300)),
            iat: .init(value: Date()),
            name: "Jane Doe",
            preferredName: "Jane",
            givenName: "Jane",
            familyName: "Doe",
            preferredUsername: "jdoe",
            email: "jdoe@example.com"
        )

        try await claims.verify(using: NoOpJWTAlgorithm())
    }

    @Test func oidcIDTokenClaimsVerifyRejectsExpiredTokens() async throws {
        let claims = OIDCIDTokenClaims(
            sub: .init(value: "subject"),
            iss: .init(value: "https://issuer.example"),
            aud: .init(value: ["client-id"]),
            exp: .init(value: Date().addingTimeInterval(-300)),
            iat: .init(value: Date().addingTimeInterval(-600))
        )

        await #expect(throws: (any Error).self) {
            try await claims.verify(using: NoOpJWTAlgorithm())
        }
    }

    // MARK: - ID token claims: lookup, coding and validation

    /// An ID token payload with a different value in every claim, so that a
    /// lookup that reads the wrong field cannot pass.
    private static let fullPayloadJSON = """
        {
          "sub": "subject-1", "iss": "https://issuer.example", "aud": "client-id",
          "exp": 4102444800, "iat": 1700000000,
          "name": "Jane Q. Doe", "preferred_name": "JQ", "given_name": "Jane",
          "family_name": "Doe", "preferred_username": "jqdoe",
          "email": "jqdoe@example.com", "nonce": "nonce-1", "azp": "client-id",
          "winaccountname": "jdoe42", "student_number": 20000001, "groups": ["a", "b"]
        }
        """

    /// Batch 87 hand mutants: one `value(for:)` arm that returns nil, one
    /// profile claim that is not decoded, extras that keep a declared claim
    /// or keep nothing. The SSO username, user ID and email come from
    /// `value(for:)` with a configured claim name (`OIDCClaimConfig`), so each
    /// arm decides which account a login reaches.
    @Test func valueForReadsEachDeclaredClaimAndOnlyUndeclaredStringClaimsAsExtras() throws {
        let claims = try JSONDecoder().decode(
            OIDCIDTokenClaims.self, from: Data(Self.fullPayloadJSON.utf8))

        let expected: [String: String] = [
            "sub": "subject-1",
            "email": "jqdoe@example.com",
            "name": "Jane Q. Doe",
            "preferred_name": "JQ",
            "given_name": "Jane",
            "family_name": "Doe",
            "preferred_username": "jqdoe",
            "winaccountname": "jdoe42",
        ]
        for (claimName, value) in expected {
            #expect(claims.value(for: claimName) == value, "claim \(claimName)")
        }
        #expect(claims.nonce == "nonce-1")
        #expect(claims.azp == "client-id")
        // Only undeclared string claims are extras: a declared claim such as
        // `iss` or `nonce` is not, and a number or an array is dropped.
        #expect(claims.extraClaims == ["winaccountname": "jdoe42"])
        #expect(claims.value(for: "iss") == nil)
        #expect(claims.value(for: "student_number") == nil)
        #expect(claims.value(for: "missing") == nil)
    }

    /// Batch 87 hand mutants: `encode(to:)` drops one optional claim or the
    /// extras. The test identity providers sign the claims with this encoder,
    /// so a dropped claim would make every SSO test token lose it.
    @Test func encodingKeepsEveryClaimThroughARoundTrip() throws {
        let original = try JSONDecoder().decode(
            OIDCIDTokenClaims.self, from: Data(Self.fullPayloadJSON.utf8))
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(OIDCIDTokenClaims.self, from: data)

        #expect(decoded.sub.value == "subject-1")
        #expect(decoded.iss.value == "https://issuer.example")
        #expect(decoded.aud.value == ["client-id"])
        #expect(decoded.name == "Jane Q. Doe")
        #expect(decoded.preferredName == "JQ")
        #expect(decoded.givenName == "Jane")
        #expect(decoded.familyName == "Doe")
        #expect(decoded.preferredUsername == "jqdoe")
        #expect(decoded.email == "jqdoe@example.com")
        #expect(decoded.nonce == "nonce-1")
        #expect(decoded.azp == "client-id")
        #expect(decoded.extraClaims == ["winaccountname": "jdoe42"])

        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["preferred_name"] as? String == "JQ")
        #expect(object["given_name"] as? String == "Jane")
        #expect(object["family_name"] as? String == "Doe")
        #expect(object["preferred_username"] as? String == "jqdoe")
    }

    private static let validationNow = Date(timeIntervalSince1970: 1_800_000_000)

    private static func claimsForValidation(
        issuedAt: Date = validationNow, nonce: String? = "nonce-1"
    ) -> OIDCIDTokenClaims {
        OIDCIDTokenClaims(
            sub: .init(value: "subject"),
            iss: .init(value: "https://issuer.example"),
            aud: .init(value: ["client-id"]),
            exp: .init(value: validationNow.addingTimeInterval(600)),
            iat: .init(value: issuedAt),
            nonce: nonce
        )
    }

    /// Batch 87 hand mutants: `iat <= now + skew` becomes `<`, and the skew
    /// becomes 600 s. The callback tests use 60 s and 1800 s, far from the
    /// limit, so neither mutant changed their result.
    @Test func validateAcceptsAnIssueTimeAtTheSkewLimitAndRefusesOneSecondLater() throws {
        let skew = OIDCIDTokenClaims.allowedIssuedAtSkew
        #expect(skew == 300)
        let atLimit = Self.claimsForValidation(issuedAt: Self.validationNow.addingTimeInterval(skew))
        try atLimit.validate(
            issuer: "https://issuer.example", clientID: "client-id",
            expectedNonce: "nonce-1", now: Self.validationNow)

        let pastLimit = Self.claimsForValidation(
            issuedAt: Self.validationNow.addingTimeInterval(skew + 1))
        #expect(throws: OIDCIDTokenRefusal.issuedInFuture) {
            try pastLimit.validate(
                issuer: "https://issuer.example", clientID: "client-id",
                expectedNonce: "nonce-1", now: Self.validationNow)
        }
    }

    /// Batch 87 hand mutant: the `!expectedNonce.isEmpty` guard is removed.
    /// A session that lost its nonce reads as "", and a token with an empty
    /// nonce would then match it, so the login would not be bound to this
    /// browser.
    @Test func validateRefusesAnEmptyExpectedNonceEvenWhenTheTokenNonceIsEmpty() {
        let claims = Self.claimsForValidation(nonce: "")
        #expect(throws: OIDCIDTokenRefusal.nonceMismatch) {
            try claims.validate(
                issuer: "https://issuer.example", clientID: "client-id",
                expectedNonce: "", now: Self.validationNow)
        }
    }

    // MARK: - Async throw helpers

    /// Runs `OIDCConfiguration.load(from:)` and asserts it throws an `AbortError`
    /// with the given status whose message contains `messageContains`.
    private func expectOIDCLoadError(
        from app: Application,
        abortStatus: HTTPResponseStatus,
        messageContains: String
    ) async {
        do {
            _ = try await OIDCConfiguration.load(from: app)
            Issue.record("Expected OIDCConfiguration.load to throw")
        } catch {
            #expect((error as? any AbortError)?.status == abortStatus)
            #expect("\(error)".contains(messageContains))
        }
    }
}
