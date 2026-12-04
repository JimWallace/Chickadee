// APIServer/LTI/LTIDeepLinkRoutes.swift
//
// Deep Linking 2.0 (docs/lti-1-3.md "Deep Linking"): course staff choose
// Chickadee assignments from inside the LMS.
//
//   POST /lti/launch    → a verified deep-linking launch renders
//                         LTIDeepLinkPage, the bound course's assignments
//                         (`startPicker`)
//   POST /lti/deep-link → sign an LtiDeepLinkingResponse with the tool key and
//                         hand it to the platform's return URL
//
// The LMS shows the picker in a frame on its own page, where a browser does
// not send Chickadee's session cookie. So nothing here reads the session: the
// launch stores the request as an `APILTIDeepLinkRequest` under a random
// ticket, the picker form carries the ticket, and the choice consumes it
// once. The ticket also stands in for the CSRF token, which lives in the
// session too: it is unguessable, names one request, and dies when used. The
// route is therefore public and outside the CSRF group, like the launch.
//
// A launch from an LMS course that is not linked yet shows an instructor
// "Link this LMS course" first (`startBind`, LTIDeepLinkBindPage). The
// request travels to `POST /lti/deep-link/bind` in a short-lived token the
// tool key signed (`LTIDeepLinkBindToken`); that route applies the same rules
// as `/lti/bind`, links the course, and continues to the picker.
//
// Every response may be framed by the platform's origins; every other page
// keeps `frame-ancestors 'self'`. Each returned link launches `/lti/launch`
// with the assignment's public ID as a custom parameter.

import Core
import Elementary
import Fluent
import Vapor

struct LTIDeepLinkRoutes: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        routes.post("lti", "deep-link", use: returnSelection)
        routes.post("lti", "deep-link", "bind", use: bindSelection)
    }

    struct Pending {
        let ticket: String
        let row: APILTIDeepLinkRequest
        let course: APICourse
        let platform: APILTIPlatform
        let user: APIUser
    }

    /// The form the picker posts.
    struct SelectionBody: Content {
        var ticket: String?
        var assignments: [String]?
    }

    // MARK: - Start (from the launch)

    /// Stores the verified request under a new ticket and renders the picker.
    static func startPicker(
        _ request: LTIPendingDeepLink, course: APICourse, platform: APILTIPlatform, user: APIUser, req: Request
    ) async throws -> Response {
        let courseID = try course.requireID()
        let userID = try user.requireID()
        // The launch never changes an existing enrollment, so the LMS role
        // alone does not prove this account is staff in the course.
        try await requireCourseRole(caller: user, courseID: courseID, atLeast: .ta, db: req.db)
        let ticket = LTILaunchSecrets.randomToken()
        try await APILTIDeepLinkRequest(
            ticketHash: LTILaunchSecrets.hash(ticket), platformID: try platform.requireID(), courseID: courseID,
            userID: userID, request: request, expiresAt: Date().addingTimeInterval(APILTIDeepLinkRequest.lifetime)
        ).save(on: req.db)
        allowFraming(platform: platform, returnURL: request.returnURL, on: req)
        return try await renderPicker(
            ticket: ticket, course: course, user: user, acceptMultiple: request.acceptMultiple, error: nil, req: req)
    }

    // MARK: - Link the LMS course first

    /// Renders the course choice for an instructor's deep-linking launch from
    /// an LMS course that is not linked yet.
    static func startBind(
        _ request: LTIPendingDeepLink, platform: APILTIPlatform, contextID: String, contextTitle: String,
        user: APIUser, req: Request
    ) async throws -> Response {
        let token = LTIDeepLinkBindToken(
            userID: try user.requireID(), platformID: try platform.requireID(), contextID: contextID,
            contextTitle: contextTitle, request: request)
        allowFraming(platform: platform, returnURL: request.returnURL, on: req)
        return try await renderBind(
            token: try await req.application.ltiToolKeyAuthority().sign(token), contextTitle: contextTitle,
            user: user, error: nil, req: req)
    }

    // MARK: - POST /lti/deep-link/bind

    /// Links the LMS course to the chosen Chickadee course, then shows the
    /// picker. The rules are those of `/lti/bind`: a course the instructor
    /// teaches that is not linked yet, and an LMS course not linked to another.
    @Sendable
    func bindSelection(req: Request) async throws -> Response {
        struct Body: Content {
            var token: String?
            var courseID: String?
        }
        let body = try? await req.decodeContent(Body.self)
        // Before the key: verifying a token loads the tool key, and loading
        // it creates one on a deployment that has none.
        guard try await LTIRoutes.hasEnabledPlatform(on: req.db) else { throw Self.requestGone }
        guard let raw = body?.token,
            let token = try? await req.application.ltiToolKeyAuthority().verify(raw, as: LTIDeepLinkBindToken.self),
            let userID = token.userID,
            let user = try await APIUser.find(userID, on: req.db),
            let platform = try await APILTIPlatform.find(token.platformID, on: req.db), platform.enabled
        else { throw Self.requestGone }
        let request = token.request
        Self.allowFraming(platform: platform, returnURL: request.returnURL, on: req)

        // A second post of the same choice (a double click) finds the course
        // already linked and goes on to its picker, which checks the role.
        if let bound = try await APICourse.query(on: req.db)
            .filter(\.$ltiPlatformID == token.platformID)
            .filter(\.$ltiContextID == token.contextID)
            .first()
        {
            return try await Self.startPicker(request, course: bound, platform: platform, user: user, req: req)
        }
        guard let courseID = body?.courseID.flatMap(UUID.init(uuidString:)),
            let course = try await LTIBindRoutes.bindableCourses(for: user, on: req.db)
                .first(where: { $0.id == courseID })
        else {
            return try await Self.renderBind(
                token: raw, contextTitle: token.contextTitle, user: user,
                error: "Choose a course you teach that is not linked yet.", req: req)
        }
        try await LTICourseBinding.bind(course, platformID: token.platformID, contextID: token.contextID, on: req.db)
        await AuditLogger.record(
            action: .ltiCourseBound, targetType: .course, targetID: courseID.uuidString,
            metadata: ["course": course.code, "context_id": token.contextID], actorOverride: user,
            courseID: courseID, on: req)
        return try await Self.startPicker(request, course: course, platform: platform, user: user, req: req)
    }

    private static func renderBind(
        token: String, contextTitle: String, user: APIUser, error: String?, req: Request
    ) async throws -> Response {
        let courses = LTIBindRoutes.options(try await LTIBindRoutes.bindableCourses(for: user, on: req.db))
        return try await HTMLResponse {
            LTIDeepLinkBindPage(
                page: framedPage(req), token: token, contextTitle: contextTitle, courses: courses, error: error)
        }.encodeResponse(for: req)
    }

    // MARK: - POST /lti/deep-link

    @Sendable
    func returnSelection(req: Request) async throws -> Response {
        let body = try? await req.decodeContent(SelectionBody.self)
        let pending = try await Self.pending(ticket: body?.ticket, req: req)
        let request = pending.row.request
        let chosen = Set(body?.assignments ?? [])
        let courseID = try pending.course.requireID()
        let assignments = try await APIAssignment.query(on: req.db)
            .filter(\.$courseID == courseID)
            .filter(\.$publicID ~~ Array(chosen))
            .sort(\.$title)
            .all()
        guard !assignments.isEmpty, assignments.count == chosen.count else {
            return try await Self.renderPicker(
                ticket: pending.ticket, course: pending.course, user: pending.user,
                acceptMultiple: request.acceptMultiple,
                error: "Choose at least one assignment.", req: req)
        }
        guard request.acceptMultiple || assignments.count == 1 else {
            return try await Self.renderPicker(
                ticket: pending.ticket, course: pending.course, user: pending.user,
                acceptMultiple: request.acceptMultiple,
                error: "This LMS accepts one assignment at a time.", req: req)
        }

        // Burn first, then sign: two concurrent posts of one ticket cannot
        // both get a response.
        guard
            try await SingleUseRecord.burn(
                on: req.db, table: APILTIDeepLinkRequest.schema, hashColumn: "ticket_hash",
                hash: pending.row.ticketHash)
        else { throw Self.requestGone }

        let launchURL = LTIRoutes.endpoints(for: req).launchURL
        let response = LTIDeepLinkingResponse(
            clientID: pending.platform.clientID,
            platformIssuer: pending.platform.issuer,
            deploymentID: request.deploymentID,
            data: request.data,
            contentItems: assignments.map { assignment in
                LTIDeepLinkingResponse.ContentItem(
                    type: LTIDeepLinkingSettings.resourceLinkType, title: assignment.title, url: launchURL,
                    custom: [LTIPendingDeepLink.assignmentParameter: assignment.publicID])
            })
        let jwt = try await req.application.ltiToolKeyAuthority().sign(response)
        await AuditLogger.record(
            action: .ltiContentLinked, targetType: .course, targetID: courseID.uuidString,
            metadata: ["assignments": assignments.map(\.publicID).joined(separator: ",")],
            actorOverride: pending.user, courseID: courseID, on: req)

        // The form posts to the platform, another origin: allow exactly it.
        SecurityHeadersMiddleware.allowFormAction(
            SecurityHeadersMiddleware.cspOrigin(of: request.returnURL), on: req)
        return try await HTMLResponse {
            LTIDeepLinkReturnPage(page: Self.framedPage(req), returnURL: request.returnURL, jwt: jwt)
        }.encodeResponse(for: req)
    }

    // MARK: - Helpers

    static let requestGone = AppError.notFoundReason(
        reason: "This LMS request has expired or was already answered. Open the LMS content picker again.")

    private static func renderPicker(
        ticket: String, course: APICourse, user: APIUser, acceptMultiple: Bool, error: String?, req: Request
    ) async throws -> Response {
        let courseID = try course.requireID()
        // A TA may pick, but creating an assignment is an instructor action.
        let canCreateAssignment =
            try await evaluateCourseWrite(user: user, courseID: courseID, atLeast: .instructor, db: req.db).denial
            == nil
        let assignments = try await APIAssignment.query(on: req.db)
            .filter(\.$courseID == courseID)
            .sort(\.$title)
            .all()
        let options = assignments.map { LTIDeepLinkOption(publicID: $0.publicID, title: $0.title) }
        return try await HTMLResponse {
            LTIDeepLinkPage(
                page: framedPage(req), ticket: ticket, courseCode: course.code, acceptMultiple: acceptMultiple,
                assignments: options, error: error, canCreateAssignment: canCreateAssignment)
        }.encodeResponse(for: req)
    }

    /// The page values for a page in the LMS frame: no signed-in user and no
    /// CSRF token. The frame carries no session cookie, and the forms carry the
    /// ticket or the bind token instead. Minting a CSRF token would write a
    /// secret to a new session and send a session cookie into the frame, which
    /// a deep-linking launch must not do. The old Leaf pages did, through a
    /// template tag the test app never registered, so the test that forbids
    /// the cookie could not see it.
    private static func framedPage(_ req: Request) -> PageRequestContext {
        let security = req.application.securityConfiguration
        return PageRequestContext(
            currentUser: nil, csrfToken: "", appVersion: ChickadeeVersion.current,
            sessionIdleTimeoutSeconds: max(0, Int(security.sessionIdleTimeoutSeconds)),
            sessionIdleWarningSeconds: max(0, Int(security.sessionIdleWarningSeconds)),
            iconSprite: req.application.iconSprite)
    }

    /// Lets the platform show these pages in its frame: its issuer origin and
    /// the origin of the return URL it signed.
    private static func allowFraming(platform: APILTIPlatform, returnURL: String, on req: Request) {
        SecurityHeadersMiddleware.allowFrameAncestors(
            [
                SecurityHeadersMiddleware.cspOrigin(of: platform.issuer),
                SecurityHeadersMiddleware.cspOrigin(of: returnURL),
            ],
            on: req)
    }

    /// The request the ticket names, after checking it is unanswered and
    /// unexpired, its platform is enabled, and its user is still staff in its
    /// course. Every failure is the same 404, so a guessed ticket learns
    /// nothing.
    static func pending(ticket: String?, req: Request) async throws -> Pending {
        guard let ticket, !ticket.isEmpty,
            let row = try await APILTIDeepLinkRequest.query(on: req.db)
                .filter(\.$ticketHash == LTILaunchSecrets.hash(ticket))
                .first(),
            !row.consumed, row.expiresAt > Date(),
            let course = try await APICourse.find(row.courseID, on: req.db),
            let platform = try await APILTIPlatform.find(row.platformID, on: req.db), platform.enabled,
            let user = try await APIUser.find(row.userID, on: req.db)
        else { throw requestGone }
        allowFraming(platform: platform, returnURL: row.returnURL, on: req)
        try await requireCourseRole(caller: user, courseID: row.courseID, atLeast: .ta, db: req.db)
        return Pending(ticket: ticket, row: row, course: course, platform: platform, user: user)
    }
}

/// One assignment in the deep-linking picker.
struct LTIDeepLinkOption {
    let publicID: String
    let title: String
}
