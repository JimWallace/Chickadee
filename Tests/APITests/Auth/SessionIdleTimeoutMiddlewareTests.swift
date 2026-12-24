// Tests/APITests/Auth/SessionIdleTimeoutMiddlewareTests.swift
//
// Unit tests for SessionIdleTimeoutMiddleware.  The middleware is exercised
// in isolation: a tiny test app that pre-authenticates a fake user with a
// configurable `lastSeenAt`, registers the middleware, and serves a
// page, an API endpoint and two session routes that an anonymous request
// uses.  This mirrors the COEPMiddlewareTests pattern.

import Fluent
import Foundation
import Testing
import VaporTesting

@testable import APIServer

@Suite(.serialized) struct SessionIdleTimeoutMiddlewareTests {

    /// Builds a minimal Vapor app that authenticates every request as the
    /// supplied user before the middleware-under-test runs.  Returns the
    /// app — caller is responsible for shutdown via `withApp`.
    private func makeApp(
        user: APIUser,
        idleTimeoutSeconds: TimeInterval,
        sessionCookieSecure: Bool = false
    ) async throws -> Application {
        try await makeTestingApplication { app in
            let base = AppSecurityConfiguration.default
            app.securityConfiguration = AppSecurityConfiguration(
                publicBaseURL: base.publicBaseURL, enforceHTTPS: base.enforceHTTPS,
                trustForwardedProto: base.trustForwardedProto, sessionCookieSecure: sessionCookieSecure,
                sessionIdleTimeoutSeconds: base.sessionIdleTimeoutSeconds,
                sessionIdleWarningSeconds: base.sessionIdleWarningSeconds)
            // The middleware-under-test reads `req.session.data` to clear OIDC
            // tokens and calls `req.session.unauthenticate`, both of which need
            // the session middleware to have initialised the session on the
            // request.
            app.sessions.use(.memory)
            app.middleware.use(app.sessions.middleware)
            // AuditLogger writes a row through `req.db` on every expiry, so a
            // database has to be in place.
            try await configureTestDatabase(app)
            app.middleware.use(PreAuthenticator(user: user))
            app.middleware.use(
                SessionIdleTimeoutMiddleware(idleTimeoutSeconds: idleTimeoutSeconds)
            )
            app.get("page") { _ in "ok" }
            // Session routes for a request that `PreAuthenticator` leaves
            // anonymous, so the gate does not run.
            app.get("seed") { req -> String in
                req.session.data["seed"] = "planted"
                return "seeded"
            }
            app.get("seen") { req in req.session.data["seed"] ?? "none" }
            app.get("api", "v1", "thing") { _ in "ok-api" }
        }
    }

    private func makeUser(lastSeenAt: Date?) -> APIUser {
        APIUser(
            id: UUID(),
            username: "jim",
            passwordHash: "x",
            role: "student",
            lastSeenAt: lastSeenAt
        )
    }

    // MARK: - Browser path

    @Test func activeBrowserRequestPassesThrough() async throws {
        let user = makeUser(lastSeenAt: Date().addingTimeInterval(-60))  // 1 min ago
        try await withApp(try await makeApp(user: user, idleTimeoutSeconds: 30 * 60)) { app in
            try await app.asyncTest(.GET, "/page") { res async in
                #expect(res.status == .ok)
                #expect(res.body.string == "ok")
            }
        }
    }

    @Test func idleBrowserRequestRedirectsToLoginWithTimeoutError() async throws {
        let user = makeUser(lastSeenAt: Date().addingTimeInterval(-31 * 60))  // 31 min ago
        try await withApp(try await makeApp(user: user, idleTimeoutSeconds: 30 * 60)) { app in
            try await app.asyncTest(.GET, "/page") { res async in
                #expect(res.status == .seeOther)
                #expect(res.headers.first(name: .location) == "/login?error=timeout")
            }
        }
    }

    // MARK: - API path

    @Test func idleAPIRequestReturns401() async throws {
        let user = makeUser(lastSeenAt: Date().addingTimeInterval(-31 * 60))
        try await withApp(try await makeApp(user: user, idleTimeoutSeconds: 30 * 60)) { app in
            try await app.asyncTest(.GET, "/api/v1/thing") { res async in
                #expect(res.status == .unauthorized)
            }
        }
    }

    @Test func activeAPIRequestPassesThrough() async throws {
        let user = makeUser(lastSeenAt: Date())
        try await withApp(try await makeApp(user: user, idleTimeoutSeconds: 30 * 60)) { app in
            try await app.asyncTest(.GET, "/api/v1/thing") { res async in
                #expect(res.status == .ok)
                #expect(res.body.string == "ok-api")
            }
        }
    }

    // MARK: - Disabled / missing-signal short circuits

    @Test func zeroTimeoutDisablesGate() async throws {
        // Even an ancient lastSeenAt should pass through when disabled.
        let user = makeUser(lastSeenAt: Date.distantPast)
        try await withApp(try await makeApp(user: user, idleTimeoutSeconds: 0)) { app in
            try await app.asyncTest(.GET, "/page") { res async in
                #expect(res.status == .ok)
            }
        }
    }

    @Test func userWithoutLastSeenAtPassesThrough() async throws {
        // Legacy rows / first-ever request after migration — the activity
        // middleware downstream will populate the column on this request,
        // so the gate must not lock the user out before they get a signal.
        let user = makeUser(lastSeenAt: nil)
        try await withApp(try await makeApp(user: user, idleTimeoutSeconds: 30 * 60)) { app in
            try await app.asyncTest(.GET, "/page") { res async in
                #expect(res.status == .ok)
            }
        }
    }

    @Test func negativeTimeoutDisablesGate() async throws {
        let user = makeUser(lastSeenAt: Date.distantPast)
        try await withApp(try await makeApp(user: user, idleTimeoutSeconds: -60)) { app in
            try await app.asyncTest(.GET, "/page") { res async in
                #expect(res.status == .ok)
                #expect(res.body.string == "ok")
            }
        }
    }

    // MARK: - What an expiry does

    /// The one `auth.session_idle_timeout` row.
    private func idleTimeoutAudit(on app: Application) async throws -> APIAuditLogEntry {
        let rows = try await APIAuditLogEntry.query(on: app.db)
            .filter(\.$action == AuditAction.sessionIdleTimeout.rawValue)
            .all()
        #expect(rows.count == 1)
        return try #require(rows.first)
    }

    /// An idle browser request destroys the stored session, sets the
    /// re-authentication marker and writes one audit row that names the user
    /// and both durations.
    @Test func idleBrowserRequestEndsTheSessionSetsTheMarkerAndIsAudited() async throws {
        let user = makeUser(lastSeenAt: Date().addingTimeInterval(-31 * 60))
        try await withApp(try await makeApp(user: user, idleTimeoutSeconds: 30 * 60)) { app in
            try await user.save(on: app.db)
            let cookie = try await sessionCookie(on: app)
            try await app.asyncTest(
                .GET, "/page", beforeRequest: { req in req.headers.add(name: .cookie, value: cookie) },
                afterResponse: { res async throws in
                    #expect(res.status == .seeOther)
                    let marker = try #require(res.headers.setCookie?[reauthMarkerCookieName])
                    #expect(marker.string == "1")
                    #expect(marker.path == "/")
                    #expect(marker.isHTTPOnly)
                    #expect(!marker.isSecure)
                })
            #expect(try await seenSessionValue(cookie: cookie, on: app) == "none")

            let audit = try await idleTimeoutAudit(on: app)
            let userID = try #require(user.id)
            #expect(audit.targetType == AuditTargetType.auth.rawValue)
            #expect(audit.targetID == userID.uuidString)
            #expect(audit.actorUserID == userID)
            #expect(audit.actorUsername == "jim")
            let metadata = audit.metadataDictionary
            #expect(metadata["username"] == "jim")
            #expect(metadata["timeout_seconds"] == "1800")
            let idleSeconds = try #require(metadata["idle_seconds"].flatMap { Int($0) })
            #expect((31 * 60)..<(33 * 60) ~= idleSeconds)
        }
    }

    /// The marker is `Secure` when the session cookie is.
    @Test func theMarkerFollowsTheSecureSessionCookieSetting() async throws {
        let user = makeUser(lastSeenAt: Date().addingTimeInterval(-31 * 60))
        let app = try await makeApp(user: user, idleTimeoutSeconds: 30 * 60, sessionCookieSecure: true)
        try await withApp(app) { app in
            try await app.asyncTest(.GET, "/page") { res async throws in
                #expect(res.status == .seeOther)
                let marker = try #require(res.headers.setCookie?[reauthMarkerCookieName])
                #expect(marker.isSecure)
            }
        }
    }

    /// An idle API request is refused with 401, sets no marker, and is
    /// audited like a browser request.
    @Test func idleAPIRequestIsAuditedAndSetsNoMarker() async throws {
        let user = makeUser(lastSeenAt: Date().addingTimeInterval(-31 * 60))
        try await withApp(try await makeApp(user: user, idleTimeoutSeconds: 30 * 60)) { app in
            try await user.save(on: app.db)
            try await app.asyncTest(.GET, "/api/v1/thing") { res async in
                #expect(res.status == .unauthorized)
                #expect(res.headers.setCookie?[reauthMarkerCookieName] == nil)
            }
            let audit = try await idleTimeoutAudit(on: app)
            #expect(audit.metadataDictionary["timeout_seconds"] == "1800")
        }
    }

    /// The session cookie of an anonymous request that stored a value.
    private func sessionCookie(on app: Application) async throws -> String {
        var cookie = ""
        try await app.asyncTest(
            .GET, "/seed",
            beforeRequest: { req in req.headers.add(name: PreAuthenticator.anonymousHeader, value: "1") },
            afterResponse: { res async throws in
                let setCookie = try #require(res.headers.first(name: .setCookie))
                cookie = String(setCookie.prefix { $0 != ";" })
            })
        #expect(try await seenSessionValue(cookie: cookie, on: app) == "planted")
        return cookie
    }

    /// What the stored session for `cookie` holds, read anonymously.
    private func seenSessionValue(cookie: String, on app: Application) async throws -> String {
        var body = ""
        try await app.asyncTest(
            .GET, "/seen",
            beforeRequest: { req in
                req.headers.add(name: .cookie, value: cookie)
                req.headers.add(name: PreAuthenticator.anonymousHeader, value: "1")
            },
            afterResponse: { res async in body = res.body.string })
        return body
    }
}

// MARK: - Helpers

/// Minimal middleware that stuffs a pre-built `APIUser` into `req.auth` so
/// tests can exercise downstream middleware without booting the full
/// session/auth chain.  Production has no analogue — this is test-only.
private struct PreAuthenticator: AsyncMiddleware {
    let user: APIUser

    /// A request with this header stays anonymous.
    static let anonymousHeader = "x-test-anonymous"

    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        if request.headers.first(name: Self.anonymousHeader) == nil {
            request.auth.login(user)
        }
        return try await next.respond(to: request)
    }
}
