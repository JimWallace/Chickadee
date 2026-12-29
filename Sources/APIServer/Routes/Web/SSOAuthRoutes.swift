// APIServer/Routes/Web/SSOAuthRoutes.swift
//
// SSO authentication routes — registered only when AUTH_MODE is `sso` or `dual`.
//
// Implements the OAuth 2.0 Authorization Code Flow with PKCE against UWaterloo's
// DUO OIDC provider. After a successful callback, the user is upserted in the
// local database and a Vapor session is established (same mechanism as local login).
//
//   GET /auth/sso/start     → generate PKCE, state and nonce, redirect to IdP authorization URL
//   GET /auth/sso/callback  → validate state, exchange code, verify ID token and nonce, upsert user

import Crypto
import Fluent
import Foundation
import JWT
import Vapor

/// SSO-derived user attributes for one login, resolved from the ID token claims
/// once and applied to whichever user row the upsert lands on (existing match,
/// adopted stub, or freshly created). Grouping them keeps the upsert helpers
/// within SwiftLint's parameter-count limit and the field-application logic in
/// one place.
private struct SSOUserAttributes {
    let username: String
    let subject: String
    let preferredName: String?
    let userIdentifier: String
    let studentID: String?
    let email: String?
    let displayName: String?
    let mappedRole: String?

    /// Applies the login's profile fields to a user row — non-destructive for
    /// fields the IdP didn't send (`?? user.x`) — and stamps the login times.
    /// Does not touch `externalSubject`; callers set that explicitly when they
    /// claim a subject-less stub.
    func apply(to user: APIUser) {
        user.username = username
        user.preferredName = preferredName ?? user.preferredName
        user.userIdentifier = userIdentifier
        user.studentID = studentID ?? user.studentID
        user.email = email ?? user.email
        user.displayName = displayName ?? user.displayName
        if let mappedRole { user.role = mappedRole }
        let now = Date()
        user.lastLoginAt = now
        user.lastSeenAt = now
    }
}

struct SSOAuthRoutes: RouteCollection {
    /// Override callback path read from `AppConfig.oidc.callbackPath`. When
    /// non-empty and not equal to `/auth/sso/callback`, the same handler is
    /// registered at this path too so an IdP configured with a custom redirect
    /// URI still reaches the callback handler.
    let configuredCallbackPath: String

    func boot(routes: any RoutesBuilder) throws {
        routes.get("auth", "sso", "start", use: ssoStart)
        routes.get("auth", "sso", "callback", use: ssoCallback)
        registerConfiguredCallbackRoute(on: routes)
    }

    // MARK: - GET /auth/sso/start

    @Sendable
    func ssoStart(req: Request) async throws -> Response {
        guard let config = await req.application.resolvedOIDCConfiguration() else {
            req.logger.error("SSO start called but OIDC discovery has not succeeded")
            return req.redirect(to: "/login?error=sso_not_configured")
        }

        // PKCE: random code_verifier, then SHA-256 → base64url code_challenge
        let codeVerifier = randomURLSafeToken()
        let codeChallenge = Data(SHA256.hash(data: Data(codeVerifier.utf8))).base64URLEncodedString()

        // State token for CSRF protection
        let state = randomURLSafeToken()

        // Nonce: the IdP copies it into the ID token, which binds the token to
        // this browser's login and stops a token from another login being
        // replayed into this one (OIDC Core 3.1.2.1).
        let nonce = randomURLSafeToken()

        // Persist in session so callback can validate
        req.session.data["oidc_state"] = state
        req.session.data["oidc_verifier"] = codeVerifier
        req.session.data["oidc_nonce"] = nonce

        // If a logout/idle-timeout set the re-auth marker, force the IdP to
        // re-authenticate (`prompt=login`) instead of silently honouring its
        // own still-live SSO session — otherwise an explicit logout is undone
        // the moment the user hits a protected page. Consumed once (cleared
        // below) so normal day-to-day sign-ins stay one-click.
        let forceReauth = req.cookies[reauthMarkerCookieName] != nil

        // Build the IdP authorization URL
        var components = URLComponents(string: config.discovery.authorizationEndpoint)
        var queryItems = [
            URLQueryItem(name: "client_id", value: config.clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "openid profile email groups"),
            URLQueryItem(name: "redirect_uri", value: config.redirectURI),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "nonce", value: nonce),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        if forceReauth {
            // `prompt=login` asks the IdP to re-authenticate; `max_age=0` says
            // the acceptable authentication age is zero, i.e. re-auth now.
            // We send both because some IdPs honour one but not the other
            // (and a federating IdP like Duo→ADFS may only translate one of
            // them into an upstream re-auth / SAML ForceAuthn).
            queryItems.append(URLQueryItem(name: "prompt", value: "login"))
            queryItems.append(URLQueryItem(name: "max_age", value: "0"))
        }
        components?.queryItems = queryItems

        guard let authURL = components?.url?.absoluteString else {
            req.logger.error("Failed to build authorization URL from: \(config.discovery.authorizationEndpoint)")
            return req.redirect(to: "/login?error=sso_failed")
        }

        let response = req.redirect(to: authURL)
        if forceReauth {
            // Clear the marker so it only forces re-auth for this first sign-in.
            response.cookies[reauthMarkerCookieName] = .expired
        }
        return response
    }

    // MARK: - GET /auth/sso/callback

    @Sendable
    func ssoCallback(req: Request) async throws -> Response {
        guard let config = await req.application.resolvedOIDCConfiguration() else {
            req.logger.error("SSO callback called but OIDC discovery has not succeeded")
            return req.redirect(to: "/login?error=sso_not_configured")
        }

        // Handle IdP-side errors (e.g., user denied consent)
        if let idpError = req.query[String.self, at: "error"] {
            let description = req.query[String.self, at: "error_description"] ?? idpError
            req.logger.warning("IdP returned error in SSO callback: \(description)")
            return req.redirect(to: "/login?error=sso_denied")
        }

        // CSRF: validate state matches what we stored in the session
        let returnedState = req.query[String.self, at: "state"] ?? ""
        let storedState = req.session.data["oidc_state"] ?? ""
        let codeVerifier = req.session.data["oidc_verifier"] ?? ""
        let expectedNonce = req.session.data["oidc_nonce"] ?? ""

        // Always clear session values — whether we succeed or fail below
        req.session.data["oidc_state"] = nil
        req.session.data["oidc_verifier"] = nil
        req.session.data["oidc_nonce"] = nil

        guard !returnedState.isEmpty, returnedState == storedState else {
            req.logger.warning("SSO callback: state mismatch (possible CSRF or stale session)")
            return req.redirect(to: "/login?error=sso_failed")
        }

        guard let code = req.query[String.self, at: "code"] else {
            req.logger.warning("SSO callback: missing authorization code")
            return req.redirect(to: "/login?error=sso_failed")
        }

        // Exchange authorization code for tokens.
        let tokenResponse: OIDCTokenResponse
        do {
            guard
                let exchanged = try await exchangeToken(
                    code: code,
                    codeVerifier: codeVerifier,
                    config: config,
                    on: req
                )
            else {
                return req.redirect(to: "/login?error=sso_failed")
            }
            tokenResponse = exchanged
        } catch {
            req.logger.error("Token exchange failed: \(error)")
            return req.redirect(to: "/login?error=sso_failed")
        }

        // Verify ID token signature + expiry, then decode claims
        let claims: OIDCIDTokenClaims
        do {
            claims = try await req.application.jwt.keys.verify(
                tokenResponse.idToken,
                as: OIDCIDTokenClaims.self
            )
        } catch {
            req.logger.error("ID token verification failed: \(error)")
            return req.redirect(to: "/login?error=sso_failed")
        }

        // The ID token rules JWTKit does not check: issuer, audience, azp, iat
        // and nonce (OIDC Core 3.1.3.7).
        do throws(OIDCIDTokenRefusal) {
            try claims.validate(
                issuer: config.discovery.issuer,
                clientID: config.clientID,
                expectedNonce: expectedNonce
            )
        } catch {
            req.logger.error("ID token refused: \(error) (iss=\(claims.iss.value))")
            return req.redirect(to: "/login?error=sso_failed")
        }

        // Upsert user in the local database
        let user: APIUser
        do {
            user = try await upsertUser(claims: claims, on: req)
        } catch {
            req.logger.error("Failed to upsert SSO user (sub=\(claims.sub.value)): \(error)")
            return req.redirect(to: "/login?error=sso_failed")
        }

        // Resolve any pending pre-enrollments for this username (instructor
        // can populate a roster before students log in via POST /courses/:id
        // /enroll-csv).  Failures are swallowed inside the resolver and
        // logged — they cannot block this login flow.
        let claimedCourseIDs = await resolvePendingPreEnrollments(for: user, db: req.db, logger: req.logger)
        // A newly enrolled student gets their LEARN lab group now, in the
        // background, rather than at the next 10-minute sweep.
        await startLearnGroupSyncAfterClaim(courseIDs: claimedCourseIDs, application: req.application)

        // Persist tokens in the session for use at logout time.
        // - access token: revoked via revocation_endpoint on logout
        // - refresh token: revoked too when the provider issued one
        // - id token:     passed as id_token_hint to end_session_endpoint
        req.session.data["oidc_access_token"] = tokenResponse.accessToken
        req.session.data["oidc_refresh_token"] = tokenResponse.refreshToken
        req.session.data["oidc_id_token"] = tokenResponse.idToken

        // Establish session — identical to local login. rotateID() runs after
        // the tokens are stashed (so they carry to the new session) but before
        // authenticate(), giving the logged-in session a fresh id the pre-login
        // cookie never had (session-fixation defense).
        req.auth.login(user)
        req.session.rotateID()
        req.session.authenticate(user)
        await AuditLogger.record(
            action: .loginSuccess,
            targetType: .auth,
            targetID: user.id?.uuidString,
            metadata: ["username": user.username, "method": "sso"],
            actorOverride: user,
            on: req
        )
        return try await postLoginRedirect(for: user, req: req)
    }

    // MARK: - User upsert

    /// Look up a user by (auth_provider, external_subject); create if not found.
    /// Updates mutable profile fields on every login.
    private func upsertUser(claims: OIDCIDTokenClaims, on req: Request) async throws -> APIUser {
        let subject = claims.sub.value
        let claimConfig = req.application.oidcConfig?.claimConfig ?? OIDCClaimConfig()

        // Username: use the configured claim, fall back to sub.
        let username = claims.value(for: claimConfig.usernameClaim)?.nilIfBlank() ?? subject

        let preferredName = claims.preferredName?.nilIfBlank()

        // Prefer full name from 'name' claim; fall back to given + family.
        let displayName: String? = {
            if let n = claims.name?.nilIfBlank() { return n }
            let parts = [claims.givenName, claims.familyName].compactMap { $0?.nilIfBlank() }
            return parts.isEmpty ? nil : parts.joined(separator: " ")
        }()

        // userIdentifier: prefer explicit provider user_id, then configured username claim, then sub.
        let userIdentifier =
            claims.value(for: "user_id")?.nilIfBlank()
            ?? claims.value(for: claimConfig.usernameClaim)?.nilIfBlank()
            ?? subject

        let studentID = claims.extraClaims["student_id"]?.nilIfBlank()
        let email = claims.value(for: claimConfig.emailClaim)?.nilIfBlank()
        // Sanitise so first-login SSO mapping can never assign the `mcp` role
        // (or any non-auto-assignable role) — MCP service accounts are
        // admin-created only.
        let mappedRole = APIUser.sanitizedAutoAssignedRole(
            mappedSSORole(
                username: username,
                userIdentifier: userIdentifier,
                email: email,
                adminAllowlist: req.application.ssoAdminUsers
            )
        )

        let attrs = SSOUserAttributes(
            username: username, subject: subject, preferredName: preferredName,
            userIdentifier: userIdentifier, studentID: studentID, email: email,
            displayName: displayName, mappedRole: mappedRole)

        if let existing = try await APIUser.query(on: req.db)
            .filter(\.$authProvider == "duo-oidc")
            .filter(\.$externalSubject == subject)
            .first()
        {
            let previousRole = existing.role
            attrs.apply(to: existing)
            try await existing.save(on: req.db)
            // An allowlist-driven privilege change on login is security-relevant
            // — record it (only when the role actually moved).
            if let mappedRole, mappedRole != previousRole {
                await AuditLogger.record(
                    action: .userRoleChanged,
                    targetType: .user,
                    targetID: existing.id?.uuidString,
                    metadata: [
                        "subject_username": existing.username,
                        "previous_role": previousRole,
                        "new_role": mappedRole,
                        "source": "sso_allowlist",
                    ],
                    actorUsernameOverride: "sso",
                    on: req
                )
            }
            return existing
        }

        // Adopt a manually-registered stub (duo-oidc, matching username, no
        // externalSubject) on first real login, claiming it rather than creating
        // a duplicate — so any grade override already attached stays bound.
        if let stub = try await adoptManuallyRegisteredStub(attrs: attrs, on: req) {
            return stub
        }

        let now = Date()
        let newUser = APIUser(
            username: username,
            passwordHash: "",  // SSO users have no local password
            role: mappedRole ?? UserRole.user.rawValue,
            authProvider: "duo-oidc",
            externalSubject: subject,
            email: email,
            preferredName: preferredName,
            userIdentifier: userIdentifier,
            studentID: studentID,
            displayName: displayName,
            lastLoginAt: now,
            lastSeenAt: now
        )
        try await newUser.save(on: req.db)
        await AuditLogger.record(
            action: .userProvisioned,
            targetType: .user,
            targetID: newUser.id?.uuidString,
            metadata: [
                "username": newUser.username,
                "role": newUser.role,
                "provider": "duo-oidc",
            ],
            actorUsernameOverride: "sso",
            on: req
        )
        return newUser
    }

    /// Adopts a manually-registered stub on first real SSO login: a `duo-oidc`
    /// user with this exact username but no externalSubject yet, created via the
    /// instructor "Register pending student" escape valve without an SSO subject
    /// on hand. Claiming it (instead of creating a second account) keeps any
    /// grade override already attached to the stub bound to the same user. Only
    /// ever matches a subject-less stub, so a normal SSO account — which always
    /// carries its subject — can't be hijacked. Returns nil when no such stub
    /// exists, leaving the caller to create a fresh user.
    private func adoptManuallyRegisteredStub(
        attrs: SSOUserAttributes, on req: Request
    ) async throws -> APIUser? {
        guard
            let stub = try await APIUser.query(on: req.db)
                .filter(\.$authProvider == "duo-oidc")
                .filter(\.$externalSubject == nil)
                .filter(\.$username == attrs.username)
                .first()
        else {
            return nil
        }
        attrs.apply(to: stub)
        stub.externalSubject = attrs.subject
        try await stub.save(on: req.db)
        await AuditLogger.record(
            action: .userProvisioned,
            targetType: .user,
            targetID: stub.id?.uuidString,
            metadata: [
                "username": stub.username,
                "source": "sso_stub_adoption",
            ],
            actorUsernameOverride: "sso",
            on: req
        )
        return stub
    }

    /// Tries a small set of OAuth token request shapes for provider compatibility.
    /// Returns nil only when all attempts fail.
    private func exchangeToken(
        code: String,
        codeVerifier: String,
        config: OIDCConfiguration,
        on req: Request
    ) async throws -> OIDCTokenResponse? {
        let endpoint = URI(string: config.discovery.tokenEndpoint)
        var lastStatus: HTTPResponseStatus = .internalServerError
        var lastBody = "(empty)"

        // 1) client_secret_basic + PKCE code_verifier
        do {
            let response = try await req.client.post(endpoint) { tokenReq in
                tokenReq.headers.contentType = .urlEncodedForm
                tokenReq.headers.basicAuthorization = BasicAuthorization(
                    username: config.clientID,
                    password: config.clientSecret
                )
                try tokenReq.content.encode(
                    [
                        "grant_type": "authorization_code",
                        "code": code,
                        "redirect_uri": config.redirectURI,
                        "code_verifier": codeVerifier,
                    ] as [String: String], as: .urlEncodedForm)
            }
            if response.status == .ok {
                return try await response.decodeContent(OIDCTokenResponse.self)
            }
            lastStatus = response.status
            lastBody = response.bodyText ?? "(empty)"
        }

        // 2) client_secret_post + PKCE code_verifier
        do {
            let response = try await req.client.post(endpoint) { tokenReq in
                tokenReq.headers.contentType = .urlEncodedForm
                try tokenReq.content.encode(
                    [
                        "grant_type": "authorization_code",
                        "code": code,
                        "redirect_uri": config.redirectURI,
                        "client_id": config.clientID,
                        "client_secret": config.clientSecret,
                        "code_verifier": codeVerifier,
                    ] as [String: String], as: .urlEncodedForm)
            }
            if response.status == .ok {
                return try await response.decodeContent(OIDCTokenResponse.self)
            }
            lastStatus = response.status
            lastBody = response.bodyText ?? "(empty)"
        }

        // 3) client_secret_post without PKCE verifier (provider-specific fallback)
        do {
            let response = try await req.client.post(endpoint) { tokenReq in
                tokenReq.headers.contentType = .urlEncodedForm
                try tokenReq.content.encode(
                    [
                        "grant_type": "authorization_code",
                        "code": code,
                        "redirect_uri": config.redirectURI,
                        "client_id": config.clientID,
                        "client_secret": config.clientSecret,
                    ] as [String: String], as: .urlEncodedForm)
            }
            if response.status == .ok {
                return try await response.decodeContent(OIDCTokenResponse.self)
            }
            lastStatus = response.status
            lastBody = response.bodyText ?? "(empty)"
        }

        req.logger.error("Token exchange returned HTTP \(lastStatus.code): \(lastBody)")
        return nil
    }
}

extension SSOAuthRoutes {
    func mappedSSORole(
        username: String,
        userIdentifier: String,
        email: String?,
        adminAllowlist: Set<String>
    ) -> String? {
        guard !adminAllowlist.isEmpty else {
            return nil
        }

        let candidates = Set(
            [
                username.normalizedIdentityKey(),
                userIdentifier.normalizedIdentityKey(),
                email?.normalizedIdentityKey(),
            ]
            .compactMap(\.self)
        )

        // Only admins are SSO-assignable. Instructor authority is per-course
        // (multi-course-roles Phase 5): SSO_INSTRUCTOR_USERS is retired and an
        // admin assigns each course's instructor from the roster.
        if !adminAllowlist.isDisjoint(with: candidates) {
            return UserRole.admin.rawValue
        }
        return nil
    }

    func registerConfiguredCallbackRoute(on routes: any RoutesBuilder) {
        let components =
            configuredCallbackPath
            .split(separator: "/")
            .map(String.init)
            .filter { !$0.isEmpty }

        guard !components.isEmpty else { return }
        guard components != ["auth", "sso", "callback"] else { return }

        let grouped = routes.grouped(components.map { .constant($0) })
        grouped.get(use: ssoCallback)
    }
}

// MARK: - Helpers

private extension String {
    /// Returns nil when the string is blank/whitespace-only, trimmed self otherwise.
    func nilIfBlank() -> String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func normalizedIdentityKey() -> String? {
        nilIfBlank()?.lowercased()
    }
}
