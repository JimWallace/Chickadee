// APIServer/Routes/Web/AuthRoutes.swift
//
// Authentication routes — all public (no session required).
//
// Error handling uses Post/Redirect/Get: on validation failure,
// POST handlers redirect back to the form with an ?error= query param.
// This prevents form resubmission on refresh and avoids rendering a page
// inside the POST handler (which simplifies testing).
//
//   GET  /login      → LoginPage (local form and/or SSO button by AUTH_MODE)
//   POST /login      → verify local credentials, set session, redirect to / (local/dual only)
//   GET  /register   → RegisterPage (local/dual only)
//   POST /register   → create account (first user becomes admin), redirect to / (local/dual only)
//   POST /logout     → clear session, redirect to /login

import Core
import Elementary
import Fluent
import Foundation
import NIOCore
import Vapor

struct AuthRoutes: RouteCollection {
    let csrf: CSRFMiddleware

    func boot(routes: any RoutesBuilder) throws {
        // Login and register are CSRF-protected (defends against login-CSRF).
        // Tight per-endpoint body limits on the public auth POSTs: login and
        // register only carry two short form fields, so 8 KB is generous and
        // closes the OOM vector that the 10 MB global default leaves open.
        let protected = routes.grouped(csrf)
        protected.get("login", use: loginForm)
        protected.on(.POST, "login", body: .collect(maxSize: "8kb"), use: login)
        protected.get("register", use: registerForm)
        protected.on(.POST, "register", body: .collect(maxSize: "8kb"), use: register)

        // Logout is intentionally NOT CSRF-protected. A timed-out browser tab
        // POSTs /logout?reason=timeout carrying the CSRF token minted when the
        // page first loaded; by then the server-side session (and its CSRF
        // secret) may be gone — reaped, expired, or already torn down by the
        // idle-timeout middleware on another request — so the stale token fails
        // validation and the user hits a 403 "Invalid CSRF token" instead of a
        // clean logout. Logout CSRF is low risk (worst case: an unwanted
        // sign-out) and the handler is fully idempotent, so it runs unconditionally.
        routes.post("logout", use: logout)
    }

    // MARK: - GET /login

    @Sendable
    func loginForm(req: Request) async throws -> Response {
        // If already logged in, skip the form.
        if req.auth.has(APIUser.self) {
            return req.redirect(to: "/")
        }
        let error = req.query[String.self, at: "error"]
        let loggedOut = req.query[String.self, at: "loggedout"] != nil
        let authMode = req.application.authMode

        // Always render the login page — including in SSO-only mode, where it
        // shows the "Login with UWaterloo" button. We deliberately do NOT
        // auto-redirect into `/auth/sso/start`: auto-initiating SSO made logout
        // look broken (IRA-PIA finding). Because the IdP keeps its own SSO
        // session alive, landing on the app would silently re-authenticate
        // instead of showing a logged-out page. Requiring an explicit click
        // means logout visibly takes effect; the button still runs the full
        // SSO flow (with `prompt=login` after a logout).

        return try await HTMLResponse {
            LoginPage(
                page: PageRequestContext(request: req),
                error: error,
                loggedOut: loggedOut,
                showLocalLogin: authMode != .sso,
                showRegisterLink: authMode != .sso,
                showSSOLogin: authMode != .local
            )
        }.encodeResponse(for: req)
    }

    // MARK: - POST /login

    @Sendable
    func login(req: Request) async throws -> Response {
        if req.application.authMode == .sso {
            throw AppError.notFound(resource: "Password sign-in")
        }

        let body = try await req.decodeContent(LoginBody.self)
        let rateConfig = req.application.loginRateLimitConfiguration
        let usernameKey = body.username.lowercased()
        let now = Date()

        if rateConfig.enabled {
            let locked = try await LoginAttemptService.isLocked(
                username: usernameKey,
                now: now,
                windowSeconds: rateConfig.lockoutWindowSeconds,
                threshold: rateConfig.lockoutThreshold,
                on: req.db
            )
            if locked {
                // Username goes in metadata, not the message: the admin MCP
                // query_logs ring buffer redacts PII metadata keys at capture
                // but stores message text verbatim (compliance audit F-1).
                req.logger.warning(
                    "Login locked after too many failures",
                    metadata: ["username": .string(usernameKey)])
                await AuditLogger.record(
                    action: .loginLocked,
                    targetType: .auth,
                    metadata: ["username": usernameKey],
                    actorUsernameOverride: usernameKey,
                    on: req
                )
                return req.redirect(to: "/login?error=locked")
            }
        }

        guard
            let user = try await LocalAuthProvider().authenticate(
                username: body.username,
                password: body.password,
                on: req
            )
        else {
            if rateConfig.enabled {
                try await LoginAttemptService.recordFailure(
                    username: usernameKey,
                    now: now,
                    windowSeconds: rateConfig.lockoutWindowSeconds,
                    on: req.db
                )
            }
            await AuditLogger.record(
                action: .loginFailure,
                targetType: .auth,
                metadata: ["username": usernameKey],
                actorUsernameOverride: usernameKey,
                on: req
            )
            return req.redirect(to: "/login?error=invalid")
        }

        if rateConfig.enabled {
            try await LoginAttemptService.clearFailures(username: usernameKey, on: req.db)
        }
        user.lastLoginAt = now
        user.lastSeenAt = now
        try await user.save(on: req.db)

        req.auth.login(user)
        req.session.rotateID()  // session-fixation defense: fresh id on login
        req.session.authenticate(user)
        await AuditLogger.record(
            action: .loginSuccess,
            targetType: .auth,
            targetID: user.id?.uuidString,
            metadata: ["username": user.username, "method": "local"],
            actorOverride: user,
            on: req
        )
        // Resolve any pending pre-enrollments for this username (the
        // bulk-enroll path may have queued course enrollments before
        // this user existed).  Errors are swallowed inside the
        // resolver — they cannot block this login.
        let claimedCourseIDs = await resolvePendingPreEnrollments(for: user, db: req.db, logger: req.logger)
        // A newly enrolled student gets their LEARN lab group now, in the
        // background, rather than at the next 10-minute sweep.
        await startLearnGroupSyncAfterClaim(courseIDs: claimedCourseIDs, application: req.application)
        return try await postLoginRedirect(for: user, req: req)
    }

    // MARK: - GET /register

    @Sendable
    func registerForm(req: Request) async throws -> Response {
        if req.application.authMode == .sso {
            throw AppError.notFound(resource: "Account registration")
        }
        if req.auth.has(APIUser.self) {
            return req.redirect(to: "/")
        }
        let error = req.query[String.self, at: "error"]
        return try await HTMLResponse {
            RegisterPage(page: PageRequestContext(request: req), error: error)
        }.encodeResponse(for: req)
    }

    // MARK: - POST /register

    @Sendable
    func register(req: Request) async throws -> Response {
        if req.application.authMode == .sso {
            throw AppError.notFound(resource: "Account registration")
        }
        let body = try await req.decodeContent(RegisterBody.self)

        // Basic length validation.
        guard body.username.count >= 3 else {
            return req.redirect(to: "/register?error=username_short")
        }
        guard body.password.count >= 8 else {
            return req.redirect(to: "/register?error=password_short")
        }

        // Username uniqueness check.
        let existing = try await APIUser.query(on: req.db)
            .filter(\.$username == body.username)
            .count()
        guard existing == 0 else {
            return req.redirect(to: "/register?error=taken")
        }

        // First-user bootstrap: if the table is empty, the registrant becomes admin.
        // Note: two truly-simultaneous first registrations could both see count == 0.
        // This is acceptable for a single-server classroom deployment.
        let totalUsers = try await APIUser.query(on: req.db).count()
        let role = totalUsers == 0 ? UserRole.admin.rawValue : UserRole.user.rawValue

        let hash = try await req.password.async.hash(body.password)
        let user = APIUser(username: body.username, passwordHash: hash, role: role)
        try await user.save(on: req.db)

        req.auth.login(user)
        req.session.rotateID()  // session-fixation defense: fresh id on login
        req.session.authenticate(user)
        await AuditLogger.record(
            action: .userRegistered,
            targetType: .user,
            targetID: user.id?.uuidString,
            metadata: ["username": user.username, "role": role],
            actorOverride: user,
            on: req
        )
        return try await postLoginRedirect(for: user, req: req)
    }

    // MARK: - POST /logout

    @Sendable
    func logout(req: Request) async throws -> Response {
        // The inactivity watchdog (idle-logout.js) posts `?reason=timeout` so the
        // login page can explain why the user was signed out. A manual click on
        // the nav button carries no reason and gets the neutral "signed out"
        // confirmation. Either way the user lands back on /login (never silently
        // re-authenticated) so it's obvious the session ended.
        let isTimeout = req.query[String.self, at: "reason"] == "timeout"
        let returnPath = isTimeout ? "/login?error=timeout" : "/login?loggedout=1"

        // Audit the sign-out before the session is torn down (the actor is still
        // resolvable from the live session here).
        if let user = req.auth.get(APIUser.self) {
            await AuditLogger.record(
                action: .logout,
                targetType: .auth,
                targetID: user.id?.uuidString,
                metadata: ["username": user.username, "reason": isTimeout ? "timeout" : "manual"],
                actorOverride: user,
                on: req
            )
        }

        // Capture any SSO tokens stashed at login before tearing the session
        // down — they're needed below to revoke at the IdP and to build the
        // end-session redirect.
        let accessToken = req.session.data["oidc_access_token"]
        let refreshToken = req.session.data["oidc_refresh_token"]
        let idToken = req.session.data["oidc_id_token"]

        // Destroy the server-side session, not just the auth marker.
        // `destroy()` deletes the persisted Fluent session row and expires the
        // cookie (Set-Cookie with a past date); `unauthenticate()` alone left
        // a (markerless) row in place and re-issued a live session cookie, so
        // the cookie only really went away when the browser was closed.
        req.auth.logout(APIUser.self)
        req.session.destroy()

        // Mark the next sign-in for forced IdP re-authentication. Duo keeps its
        // own SSO session alive, so without this an explicit logout is silently
        // undone the moment the user hits any protected page (it re-auths with
        // no prompt). `/auth/sso/start` consumes this marker and adds
        // `prompt=login`. Set on whichever redirect we return below.
        let reauthCookie = chickadeeReauthMarkerCookie(
            isSecure: req.application.securityConfiguration.sessionCookieSecure
        )

        let oidcConfig = req.application.oidcConfig

        // Revoke any issued OAuth tokens at the IdP. Runs concurrently, and each
        // call carries a request timeout so a slow or hung IdP cannot keep the
        // task alive (#1925); the user-facing redirect still happens at once.
        // The task belongs to `backgroundWork`, which awaits it at shutdown, so
        // it never uses `app.client` after the application has gone (#1923).
        if let endpoint = oidcConfig?.discovery.revocationEndpoint,
            let config = oidcConfig
        {
            let app = req.application
            let logger = req.logger
            let tokensToRevoke: [(token: String, hint: String)] = [
                accessToken.map { ($0, "access_token") },
                refreshToken.map { ($0, "refresh_token") },
            ].compactMap(\.self)

            if !tokensToRevoke.isEmpty {
                await app.backgroundWork.start {
                    await revokeTokensInParallel(
                        tokens: tokensToRevoke,
                        endpoint: endpoint,
                        config: config,
                        app: app,
                        logger: logger
                    )
                }
            }
        }

        // Redirect to the IdP's end-session endpoint when available.
        // This terminates the IdP SSO session so the user can't silently re-authenticate.
        if let endpoint = oidcConfig?.discovery.endSessionEndpoint {
            var components = URLComponents(string: endpoint)
            var items: [URLQueryItem] = []
            if let hint = idToken {
                items.append(URLQueryItem(name: "id_token_hint", value: hint))
            }
            // post_logout_redirect_uri must be an absolute URL; only set it when we know the base.
            if let base = req.application.securityConfiguration.publicBaseURL?.absoluteString
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            {
                items.append(URLQueryItem(name: "post_logout_redirect_uri", value: base + returnPath))
            }
            if !items.isEmpty {
                components?.queryItems = items
            }
            if let url = components?.url?.absoluteString {
                let response = req.redirect(to: url)
                response.cookies[reauthMarkerCookieName] = reauthCookie
                return response
            }
        }

        let response = req.redirect(to: returnPath)
        response.cookies[reauthMarkerCookieName] = reauthCookie
        return response
    }
}

// MARK: - Token revocation helpers

/// How long one revocation call may take. A request timeout ends the call
/// itself; the deadline this replaced could not stop the calls it raced
/// (#1925).
private let tokenRevocationTimeout: TimeAmount = .seconds(5)

/// Revokes all supplied tokens concurrently, each call limited by
/// `tokenRevocationTimeout`. Per-token failures are logged; the function
/// always returns normally so callers can fire-and-forget without a leak.
private func revokeTokensInParallel(
    tokens: [(token: String, hint: String)],
    endpoint: String,
    config: OIDCConfiguration,
    app: Application,
    logger: Logger
) async {
    await withTaskGroup(of: Void.self) { revocations in
        for entry in tokens {
            revocations.addTask {
                do {
                    try await revokeToken(
                        token: entry.token,
                        tokenTypeHint: entry.hint,
                        endpoint: endpoint,
                        config: config,
                        app: app,
                        logger: logger
                    )
                } catch {
                    logger.warning("Token revocation failed (non-fatal): \(error)")
                }
            }
        }
    }
}

/// Calls the IdP's RFC 7009 revocation endpoint for the given token.
/// Failures are non-fatal — the caller is responsible for logging them.
private func revokeToken(
    token: String,
    tokenTypeHint: String,
    endpoint: String,
    config: OIDCConfiguration,
    app: Application,
    logger: Logger
) async throws {
    let response = try await app.client.post(URI(string: endpoint)) { tokenReq in
        tokenReq.timeout = tokenRevocationTimeout
        tokenReq.headers.contentType = .urlEncodedForm
        tokenReq.headers.basicAuthorization = BasicAuthorization(
            username: config.clientID,
            password: config.clientSecret
        )
        try tokenReq.content.encode(
            ["token": token, "token_type_hint": tokenTypeHint] as [String: String],
            as: .urlEncodedForm
        )
    }
    if response.status != .ok && response.status != .noContent {
        logger.warning("Token revocation returned HTTP \(response.status.code)")
    }
}

// MARK: - Post-login redirect helper

/// Called after any successful login (local or SSO).
/// - Auto-enrolls the user in every course with enrollmentMode == .auto.
/// - If the user still has no enrollments and open-enrollment courses exist, redirect to /enroll.
/// - Otherwise redirect to /.
func postLoginRedirect(for user: APIUser, req: Request) async throws -> Response {
    // Honor a pending OAuth authorize request the user was bounced to /login
    // from (MCP browser flow).  Only same-origin paths are accepted
    // (`isSafeLocalPath`: no `//host`, no backslash), so this can't be abused
    // as an open redirect.
    if let returnTo = req.session.data[MCPOAuthRoutes.returnToSessionKey] {
        req.session.data[MCPOAuthRoutes.returnToSessionKey] = nil
        if isSafeLocalPath(returnTo) {
            return req.redirect(to: returnTo)
        }
    }
    guard let userID = user.id else { return req.redirect(to: "/") }

    let allCourses = try await APICourse.query(on: req.db)
        .filter(\.$isArchived == false)
        .all()

    // Auto-enroll in every .auto course the user is not already in. One read
    // of the user's enrolled courses serves every auto course and the count
    // below, rather than one check per auto course on every login.
    let enrolledCourseIDs = Set(
        try await APICourseEnrollment.query(on: req.db)
            .filter(\.$userID == userID)
            .all(\.$course.$id))
    var createdCount = 0
    for course in allCourses where course.enrollmentMode == .auto {
        guard let courseID = course.id, !enrolledCourseIDs.contains(courseID) else { continue }
        do {
            try await saveSeededEnrollment(for: user, courseID: courseID, on: req.db)
        } catch  where isInsertConflict(error) {
            // A concurrent login (a second tab, an SSO retry) enrolled the
            // user after the read above. The row exists, which is the goal.
        }
        createdCount += 1
    }

    let enrollmentCount = enrolledCourseIDs.count + createdCount

    if enrollmentCount == 0 {
        let hasOpenCourses = allCourses.contains { $0.enrollmentMode == .open }
        if hasOpenCourses {
            return req.redirect(to: "/enroll")
        }
    }

    return req.redirect(to: "/")
}

// MARK: - Request body types

private struct LoginBody: Content {
    var username: String
    var password: String
}

private struct RegisterBody: Content {
    var username: String
    var password: String
}
