// APIServer/Routes/Web/WebRoutes+Notebook.swift
//
// Notebook-related route handlers for WebRoutes (notebook page, raw source,
// student self-service reset).  The filesystem service these handlers call —
// working-copy path planning, participation gate, seeding + substitution,
// history selection, latest-submission fallback, support-file symlinks —
// lives in Services/NotebookWorkingCopyStore.swift.

import Core
import Elementary
import Fluent
import Foundation
import SystemPackage
import Vapor

extension WebRoutes {

    // MARK: - GET /testsetups/:id/notebook

    @Sendable
    func notebookPage(req: Request) async throws -> Response {
        struct NotebookQuery: Content {
            var title: String?
            var submissionID: String?
            var file: String?
            var view: String?
            /// `?embedded=1` from the workbench shell.  Decoded as `Bool` —
            /// Vapor's form decoder already accepts `1` / `true` — so there is
            /// no truthiness helper to keep in sync.
            var embedded: Bool?
            /// `?edit=1` from the instructor area: the editing view.
            var edit: Bool?
        }
        let user = try req.auth.require(APIUser.self)
        guard let userID = user.id else { throw AppError.unauthenticated }
        guard
            let setupID = req.parameters.get("testSetupID"),
            let setup = try await APITestSetup.find(setupID, on: req.db)
        else {
            throw AppError.notFound(resource: "Assignment")
        }
        try await req.cachedRequireCourseEnrollment(caller: user, courseID: setup.courseID)

        let query = try req.query.decode(NotebookQuery.self)
        let fileKind = notebookFileKind(from: query.file)
        // Staff-ness is per-course (#417 Slice G — was the global
        // `user.isInstructor`). It gates two things here: who may see the
        // reference solution before its reveal, and who keeps an editable
        // editor on a closed assignment.
        let isStaff = try await req.cachedIsCourseStaff(user, inCourse: setup.courseID)
        // This page is the student view, the same for everyone: staff
        // test-submit here as a student does. Staff edit the notebooks only
        // in the editing view (`?edit=1`, linked from the instructor area)
        // and in the workbench pane. `?view=` is the editing view's own
        // template switch, so it names the editing view too.
        let isAuthor = isStaff && (query.edit == true || query.view != nil)
        let assignment = try await assignmentByTestSetupID(setupID, on: req.db)
        // A setup with no assignment row may hold a lecture notebook
        // (docs/lecture-notebooks.md). Read only then, so an assignment's page
        // load pays nothing for it. A student reaches a lecture only once it
        // is published, and a lecture has no solution.
        let lecture =
            assignment == nil ? try await LectureNotebookService.item(forSetupID: setupID, on: req.db) : nil
        if let lecture {
            if !isStaff, !LectureNotebookService.isVisibleToStudents(lecture) {
                throw AppError.notFound(resource: "Notebook")
            }
            if fileKind == .solution { throw AppError.notFound(resource: "Notebook") }
        }
        // The reference solution is staff-only until the assignment's reveal
        // policy and this student's own gate admit them
        // (`solutionVisibleToStudent`: policy on, published, no re-open
        // override, their effective deadline passed, and no slip-day claim
        // still reachable). The student notebook route is reachable by any
        // enrolled student (and, read-only, for closed assignments), so guard
        // the solution view here rather than relying on the absence of a UI
        // link — never serve the answer key early.
        if fileKind == .solution {
            try await requireSolutionVisible(assignment: assignment, user: user, isStaff: isStaff, on: req.db)
        }
        // An upload-only assignment has no notebook workflow: send students to
        // the upload form instead of scaffolding an empty editor (the vanity
        // URL lands on this page, so this redirect is what makes a shared
        // assignment link work for upload labs).  The mirror of `submitForm`'s
        // browser-mode redirect in the other direction.  The editing view
        // keeps the page, and past-submission views (`?submissionID=`) stay
        // reachable so an uploaded `.ipynb` can still be reviewed read-only.
        if !isAuthor,
            (query.submissionID ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let manifest = decodeManifest(from: Data(setup.manifest.utf8)),
            // `effectiveSubmissionMode`, not the stored value: an assignment in
            // a language with no editor kernel has no notebook workflow however
            // its manifest is spelled, so it redirects even if some authoring
            // path let `notebook` be stored.
            manifest.effectiveSubmissionMode == .uploadOnly
        {
            return req.redirect(to: "/testsetups/\(setupID)/submit")
        }
        let queryTitle = (query.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let viewMode = try await resolveNotebookViewMode(
            req: req, setup: setup, assignment: assignment,
            fileKind: fileKind, isStaff: isAuthor, requested: query.view)
        // Treat an assignment as closed for read-only display whenever it is
        // not effectively open *for this user* — the per-user check honors a
        // deadline extension granted to the current student, so an extended
        // student still sees the Submit button after the assignment-wide
        // deadline.  A bare test setup with no APIAssignment row (instructor
        // preview / unpublished) is treated as not closed so authoring flows
        // are unaffected.
        let isClosed: Bool
        if let assignment {
            // Preview counts as open for staff and closed for students — handled
            // inside isAssignmentEffectivelyOpen — so staff get an editable
            // notebook on a Preview assignment and students see it read-only.
            isClosed = !(try await isAssignmentEffectivelyOpen(assignment, for: user, req: req))
        } else {
            isClosed = false
        }

        // Closed-assignment access gate: a closed assignment is only reachable
        // by a student who has previously engaged with it (and that access is
        // recorded durably so it stays reachable once it closes).  Posting
        // links in advance no longer spoils not-yet-opened labs.
        if let redirect = try await req.closedAssignmentRedirect(
            user: user, userID: userID, assignment: assignment, isClosed: isClosed)
        {
            return redirect
        }
        // A class composite deals the student's slot on first open inside its
        // session window (docs/class-composite.md). Staff are never dealt one.
        if !isStaff, !isClosed, let assignment {
            await CompositeSlots.dealOnOpen(
                setup: setup, assignment: assignment, userID: userID, on: req.db)
        }

        let dbTitle = (assignment?.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let assignmentTitle = {
            if let lecture { return lecture.title }
            if !queryTitle.isEmpty { return queryTitle }
            if !dbTitle.isEmpty { return dbTitle }
            return "Assignment"
        }()
        let requestedSubmissionID = (query.submissionID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        // --- Submission view (read-only) ---
        // Use a submission-specific working copy path and workspace ID so:
        //   1. The viewer's own assignment working copy is never overwritten.
        //   2. Each submission gets a fresh JupyterLite workspace; the browser
        //      IndexedDB cache from a previous visit to the edit/submit page
        //      cannot shadow the student's actual content.
        let extensionDueAt: Date? =
            if let assignment {
                try await studentExtensionDueAt(for: assignment, user: user, on: req.db)
            } else { nil }
        let args = NotebookPageRenderArgs(
            user: user,
            setup: setup,
            setupID: setupID,
            userID: userID,
            assignment: assignment,
            assignmentTitle: assignmentTitle,
            isClosed: isClosed,
            isAuthor: isAuthor,
            isPractice: isStaff && !isAuthor,
            viewMode: viewMode,
            // `?embedded=1` is a rendering hint from the workbench shell, not a
            // permission: every gate above (solution-is-staff-only, the closed
            // gate, `canSaveToAssignment`) has already been decided without
            // reference to it, so a student appending it to the URL gains
            // nothing beyond a page with no nav bar.
            embedded: query.embedded == true ? true : nil,
            lecture: lecture,
            // The viewer's own extension, so the toolbar shows the deadline in
            // force for them, as the dashboard and the upload page do.
            extensionDueAt: extensionDueAt
        )
        if !requestedSubmissionID.isEmpty {
            return try await renderSubmissionNotebookView(
                req: req,
                args: args,
                submissionID: requestedSubmissionID
            ).encodeResponse(for: req)
        }

        return try await renderAssignmentNotebookView(
            req: req,
            args: args,
            fileKind: fileKind
        ).encodeResponse(for: req)
    }

    // MARK: - POST /testsetups/:id/reset-notebook
    //
    // Student self-service reset of their *own* working-copy notebook back to
    // the assignment's canonical starter.  Mirrors the instructor-driven
    // `resetStudentNotebook`, but scoped to the caller and gated on the
    // assignment being open to them — `requireOpenStudentAssignment` enforces
    // course enrollment and effective-open state, throwing `.closed` for a
    // closed / not-yet-open assignment and `.notFound` for an unenrolled
    // student.  Past submissions are never touched: only the live working copy
    // at jupyterlite/files/users/{userID}/{setupID}/<filename> is overwritten.
    @Sendable
    func resetOwnNotebook(req: Request) async throws -> Response {
        let user = try req.auth.require(APIUser.self)
        guard let userID = user.id else { throw AppError.unauthenticated }
        guard
            let setupID = req.parameters.get("testSetupID"),
            let setup = try await APITestSetup.find(setupID, on: req.db)
        else {
            throw AppError.notFound(resource: "Assignment")
        }

        // A bare test setup with no assignment row is not a student-facing
        // assignment; `requireOpenStudentAssignment` returns nil there without
        // an enrollment check, so reject it explicitly to avoid a bypass. The
        // one exception is a published lecture notebook
        // (docs/lecture-notebooks.md), which any enrolled student may reset.
        var lecture: APICourseContentItem?
        if try await requireOpenStudentAssignment(for: setupID, user: user, gate: .access, on: req) == nil {
            try await req.cachedRequireCourseEnrollment(caller: user, courseID: setup.courseID)
            lecture = try await LectureNotebookService.item(forSetupID: setupID, on: req.db)
            let staffInCourse = try await req.cachedIsCourseStaff(user, inCourse: setup.courseID)
            guard let lecture, staffInCourse || LectureNotebookService.isVisibleToStudents(lecture) else {
                throw AppError.notFound(resource: "Assignment")
            }
        }

        let starter: Data
        do {
            starter = try await req.application.notebookBytesCache.notebookData(
                for: NotebookSourceRef(setup))
        } catch {
            throw AppError.badRequest(reason: "This assignment has no starter notebook to reset to.")
        }

        // Staff reset their copy on the student view, never their authoring copy.
        let isStaff = try await req.cachedIsCourseStaff(user, inCourse: setup.courseID)
        _ = try await overwriteUserNotebookWithPersonalizedStarter(
            setup: setup,
            userID: userID,
            starter: starter,
            relativePath: studentViewWorkingCopyRelativePath(
                setupID: setupID, userID: userID, fileKind: .assignment, isStaff: isStaff),
            on: req.db, application: req.application, logger: req.logger
        )

        req.logger.info("student_self_notebook_reset setup=\(setupID) student=\(userID.uuidString)")
        // A lecture notebook goes back to its editor: the reset is a step in
        // following the lecture, not the end of the work.
        return req.redirect(to: lecture == nil ? "/" : "/testsetups/\(setupID)/notebook")
    }

    /// Renders the submission-view branch of `notebookPage` (read-only,
    /// per-submission working copy, fresh JupyterLite workspace).
    private func renderSubmissionNotebookView(
        req: Request,
        args: NotebookPageRenderArgs,
        submissionID requestedSubmissionID: String
    ) async throws -> HTMLResponse<NotebookPage> {
        let setup = args.setup
        let setupID = args.setupID
        let userID = args.userID
        let userSlug = userID.uuidString.lowercased()
        let notebookData = try await notebookDataForHistorySelection(
            caller: args.user,
            submissionID: requestedSubmissionID,
            setupID: setupID,
            userID: userID,
            on: req.db
        )
        let submissionRelativePath = "users/\(userSlug)/\(setupID)/view-\(requestedSubmissionID).ipynb"
        _ = try await ensureUserNotebookWorkingCopy(
            setupID: setupID,
            userID: userID,
            fallbackSetup: setup,
            relativePath: submissionRelativePath,
            overwriteWith: notebookData,  // always overwrite — we want the exact submission
            on: req.db, application: req.application, logger: req.logger
        )
        let encodedPath =
            submissionRelativePath
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
            ?? submissionRelativePath
        let workspaceID = "\(setupID)-\(userSlug)-view-\(requestedSubmissionID)"
        let editorURL = "/jupyterlite/notebooks/index.html?workspace=\(workspaceID)&reset=1&path=\(encodedPath)"
        let notebookURL = "/testsetups/\(setupID)/notebook/source?submissionID=\(requestedSubmissionID)"
        let submissionViewAbsPath =
            req.application.directory.publicDirectory
            + "jupyterlite/files/" + submissionRelativePath
        return notebookPageResponse(
            req: req,
            context: NotebookContext(
                testSetupID: setupID,
                assignmentTitle: args.assignmentTitle,
                notebookURL: notebookURL,
                jupyterLiteEditorURL: editorURL,
                downloadURL: nil,  // download link lives on the submission page
                gradingMode: decodeManifestGradingMode(setup),
                browserUnsupported: SupportedBrowserMatrix.assess(req).tier == .unsupported,
                showSubmit: false,  // read-only view
                isClosed: args.isClosed,
                // A past submission is a record, not a working document: it
                // stays locked on exactly the same terms as before the staff
                // authoring bypass below (which is scoped to the assignment /
                // solution notebooks), and it is never savable back to the
                // assignment.
                isReadOnly: args.isClosed,
                canSaveToAssignment: false,
                fileKind: NotebookFileKind.assignment.rawValue,
                // A submission is a rendering by construction — it is the
                // bytes a student ran — and has no template to switch to.
                isTemplateView: false,
                viewToggleURL: nil,
                solutionViewURL: nil,
                isStudentSolutionView: false,
                workingCopyMtime: workingCopyMtimeEpoch(absolutePath: submissionViewAbsPath),
                currentUser: req.currentUserContext,
                embedded: args.embedded,
                kernelLanguage: NotebookBootFacts.kernelLanguage(manifestJSON: setup.manifest),
                bootBird: NotebookBootFacts.bird(avatarSpecJSON: args.user.avatarSpecJSON, isStaff: args.isAuthor),
                dueLabel: args.dueLabel,
                dueISO: args.dueISO,
                dueNote: args.dueNote,
                definitionPatterns: NotebookBootFacts.definitionPatterns(manifestJSON: setup.manifest),
                kernelAssetsJSON: NotebookBootFacts.kernelAssetsJSON(manifestJSON: setup.manifest, app: req.application)
            ))
    }

    /// Renders the normal assignment / solution branch of `notebookPage`.
    private func renderAssignmentNotebookView(
        req: Request,
        args: NotebookPageRenderArgs,
        fileKind: NotebookFileKind
    ) async throws -> HTMLResponse<NotebookPage> {
        notebookPageResponse(
            req: req,
            context: try await makeAssignmentNotebookContext(req: req, args: args, fileKind: fileKind))
    }

    /// The notebook page for `context`. Both branches of `notebookPage` render
    /// through here.
    private func notebookPageResponse(req: Request, context: NotebookContext) -> HTMLResponse<NotebookPage> {
        let page = PageRequestContext(request: req)
        return HTMLResponse {
            NotebookPage(
                page: page, notebook: NotebookBody(context, appVersion: page.appVersion, csrfToken: page.csrfToken))
        }
    }

    /// The `NotebookContext` for the assignment / solution branch — everything
    /// `renderAssignmentNotebookView` used to build inline, minus the render.
    ///
    /// Split out so the merged workbench can put the *same* notebook body in
    /// its right-hand pane without a second document.  Before #1266 the
    /// workbench composed this page as an iframe, so the context was built by
    /// a second request; now both callers go through one builder and the pane
    /// cannot drift from the standalone page.
    private func makeAssignmentNotebookContext(
        req: Request,
        args: NotebookPageRenderArgs,
        fileKind: NotebookFileKind
    ) async throws -> NotebookContext {
        let setup = args.setup
        let setupID = args.setupID
        let userID = args.userID
        let assignment = args.assignment
        let userSlug = userID.uuidString.lowercased()
        let viewMode = args.viewMode
        let workingCopyPath =
            args.isAuthor
            ? userNotebookWorkingCopyRelativePath(
                setupID: setupID, userID: userID, fileKind: fileKind, viewMode: viewMode)
            : studentViewWorkingCopyRelativePath(
                setupID: setupID, userID: userID, fileKind: fileKind, isStaff: args.isPractice)
        let seed = try await workingCopySeed(
            req: req, setup: setup, assignment: assignment, fileKind: fileKind, isStaff: args.isAuthor)
        let draftBackupFileName = try await openWorkingCopy(
            req: req,
            source: WorkingCopySeedSource(
                setupID: setupID, userID: userID, setup: setup, defaultData: seed.data, viewMode: viewMode),
            relativePath: workingCopyPath, refresh: seed.refresh,
            hasAssignment: assignment != nil || args.lecture != nil)
        let jupyterLiteNotebookPath = workingCopyPath
        let encodedPath =
            jupyterLiteNotebookPath.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
            ?? jupyterLiteNotebookPath
        // The workspace id carries the view mode so JupyterLite keeps a
        // separate layout (and IndexedDB copy) per view — switching to the
        // template must not surface the rendered copy from cache.
        let workspaceID =
            "\(setupID)-\(userSlug)-\(fileKind.rawValue)-\(viewMode.rawValue)" + (args.isPractice ? "-practice" : "")
        let editorURL = "/jupyterlite/notebooks/index.html?workspace=\(workspaceID)&reset=&path=\(encodedPath)"
        // `edit=1` keeps the content fetch on the same copy as the frame.
        let notebookURL =
            "/testsetups/\(setupID)/notebook/source"
            + "?file=\(fileKind.rawValue)&view=\(viewMode.rawValue)" + (args.isAuthor ? "&edit=1" : "")
        let links = try await notebookFileLinks(req: req, args: args, fileKind: fileKind)

        let workingCopyAbsPath =
            req.application.directory.publicDirectory
            + "jupyterlite/files/" + jupyterLiteNotebookPath
        // Course staff are the authors of these two notebooks, so the closed
        // state never locks their editor.  Saving an assignment returns it to
        // `.closed` (the close-on-save contract) and a freshly created or
        // cloned assignment starts closed, so the old blanket lock made the
        // starter and solution notebooks uneditable for exactly the window in
        // which they are being written.  Submission is gated separately:
        // `showSubmit` follows `isClosed`, and the editing view never has it.
        let isReadOnly = args.isClosed && !args.isAuthor
        // Staff can write the open notebook back to the assignment
        // (`POST /testsetups/:id/notebook/save`).  Mirrors that endpoint's own
        // gate — TA+ on a course that isn't archived — so the button is absent
        // rather than failing when the course is read-only.
        var canSaveToAssignment = false
        if args.isAuthor {
            let verdict = try await evaluateCourseWrite(
                user: args.user, courseID: setup.courseID, atLeast: .ta, db: req.db)
            canSaveToAssignment = verdict.denial == nil
        }
        // Staff-only view switch, offered only where the two views differ — an
        // assignment with no personalization reads identically in both, so the
        // control would be noise.  Being *in* the template view already proves
        // that (`resolveNotebookViewMode` only returns it for staff on a
        // notebook with placeholders), so the short-circuit spares the common
        // case a second read of the notebook.
        let canSwitchViews: Bool
        if viewMode == .template {
            canSwitchViews = true
        } else if args.isAuthor {
            canSwitchViews = await notebookHasPlaceholders(
                req: req, setup: setup, assignment: assignment, fileKind: fileKind)
        } else {
            canSwitchViews = false
        }
        let otherView: NotebookViewMode = viewMode == .template ? .personalized : .template
        var aiFeedbackNotice = false
        if !args.isAuthor, fileKind == .assignment, let assignment {
            aiFeedbackNotice = try await ReflectionFeedbackService.gatesOpen(assignment, on: req.db)
        }
        let viewToggleURL: String? =
            canSwitchViews
            ? "/testsetups/\(setupID)/notebook?file=\(fileKind.rawValue)&view=\(otherView.rawValue)"
            : nil
        return NotebookContext(
            testSetupID: setupID,
            assignmentTitle: args.assignmentTitle,
            notebookURL: notebookURL,
            jupyterLiteEditorURL: editorURL,
            downloadURL: links.downloadURL,
            // "none" for a lecture: browser-runner.js boots only for "browser",
            // and notebook.js grades nothing without a Submit button.
            gradingMode: args.lecture == nil ? decodeManifestGradingMode(setup) : "none",
            browserUnsupported: SupportedBrowserMatrix.assess(req).tier == .unsupported,
            // A template still holds `{{name}}`, which does not run and
            // would fail every test, so Submit belongs to the rendered
            // view only.  The editing view has no Submit: beside "Save to
            // assignment" it reads as a second save.  Staff test-submit from
            // the student view, as a student does.
            showSubmit: fileKind == .assignment && !args.isClosed && viewMode == .personalized && !args.isAuthor
                && args.lecture == nil,
            isClosed: args.isClosed,
            isReadOnly: isReadOnly,
            canSaveToAssignment: canSaveToAssignment,
            fileKind: fileKind.rawValue,
            isTemplateView: viewMode == .template,
            viewToggleURL: viewToggleURL,
            solutionViewURL: links.solutionViewURL,
            isStudentSolutionView: fileKind == .solution && !args.isAuthor,
            workingCopyMtime: workingCopyMtimeEpoch(absolutePath: workingCopyAbsPath),
            currentUser: req.currentUserContext,
            embedded: args.embedded,
            aiFeedbackNotice: aiFeedbackNotice,
            kernelLanguage: NotebookBootFacts.kernelLanguage(manifestJSON: setup.manifest),
            bootBird: NotebookBootFacts.bird(avatarSpecJSON: args.user.avatarSpecJSON, isStaff: args.isAuthor),
            dueLabel: args.dueLabel,
            dueISO: args.dueISO,
            dueNote: args.dueNote,
            isLecture: args.lecture != nil,
            definitionPatterns: NotebookBootFacts.definitionPatterns(manifestJSON: setup.manifest),
            // The server drive (#469) on any editable copy: the viewer's own
            // work, or a staff draft (#2925). Not a closed assignment's locked
            // copy, and not a new-assignment draft, whose working copy is its
            // stored notebook.
            serverDrive: !isReadOnly && !(args.isAuthor && assignment == nil && args.lecture == nil),
            draftBackupFileName: draftBackupFileName,
            draftBackupURL: draftBackupFileName.map { name in
                let folder = FilePath(workingCopyPath).removingLastComponent().string
                let path = "/jupyterlite/files/" + folder + "/" + name
                return path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
            },
            kernelAssetsJSON: NotebookBootFacts.kernelAssetsJSON(manifestJSON: setup.manifest, app: req.application)
        )
    }

    /// The notebook context for the **merged workbench's** right-hand pane.
    ///
    /// The workbench used to get this by loading `/testsetups/:id/notebook`
    /// into an iframe, which meant a second request re-deriving every gate.
    /// Now it asks here, so the pane and the standalone page are the same
    /// bytes by construction.
    ///
    /// Resolution mirrors `notebookPage` deliberately, with two differences,
    /// both because the caller is `/instructor/...` and already staff-gated by
    /// `ActiveCourseStaffMiddleware` + `loadAssignmentAndSetupForStaffRead`:
    ///
    /// - There is no `closedAssignmentGate` call. That gate exists to stop a
    ///   student reaching a lab they never engaged with; staff always may.
    /// - `isStaff` is still *computed*, not assumed. The workbench is reachable
    ///   by an admin who is not enrolled in the course, and `canSaveToAssignment`
    ///   must stay false for them rather than inheriting the route's gate.
    ///
    /// `embedded: true` is passed for the same presentational reason the iframe
    /// used to carry `?embedded=1`: it suppresses the notebook body's own
    /// duplicate Save / Download / view-toggle controls, which the workbench
    /// bar provides once.
    func workbenchNotebookContext(
        req: Request,
        user: APIUser,
        setup: APITestSetup,
        assignment: APIAssignment?,
        fileKind: NotebookFileKind,
        requestedView: String?
    ) async throws -> NotebookContext {
        guard let userID = user.id else { throw AppError.unauthenticated }
        let setupID = setup.id ?? ""
        let isStaff = try await req.cachedIsCourseStaff(user, inCourse: setup.courseID)
        let viewMode = try await resolveNotebookViewMode(
            req: req, setup: setup, assignment: assignment,
            fileKind: fileKind, isStaff: isStaff, requested: requestedView)
        let isClosed: Bool
        if let assignment {
            isClosed = !(try await isAssignmentEffectivelyOpen(assignment, for: user, req: req))
        } else {
            isClosed = false
        }
        let dbTitle = (assignment?.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let args = NotebookPageRenderArgs(
            user: user,
            setup: setup,
            setupID: setupID,
            userID: userID,
            assignment: assignment,
            assignmentTitle: dbTitle.isEmpty ? "Assignment" : dbTitle,
            isClosed: isClosed,
            isAuthor: isStaff,
            isPractice: false,
            viewMode: viewMode,
            embedded: true
        )
        return try await makeAssignmentNotebookContext(req: req, args: args, fileKind: fileKind)
    }

    /// Bundles the common state passed to both `notebookPage` render
    /// branches.  Reduces the per-helper parameter count and keeps the
    /// rendering signatures intentionally close to one another.
    private struct NotebookPageRenderArgs {
        let user: APIUser
        let setup: APITestSetup
        let setupID: String
        let userID: UUID
        let assignment: APIAssignment?
        let assignmentTitle: String
        let isClosed: Bool
        /// Whether the viewer is staff (TA+ or admin) of this setup's course
        /// and opened the editing view or a workbench pane. Authors are never
        /// locked out of the assignment / solution notebook by the closed
        /// state, and only they can save it back to the assignment.
        let isAuthor: Bool
        /// Staff on the student view: they work in a copy of their own
        /// (`staffPracticeWorkingCopyRelativePath`), apart from the authoring
        /// copy that a save writes back, so a test attempt never reaches a
        /// save.
        let isPractice: Bool
        /// Which reading of the notebook to put in the editor — the author's
        /// template or a per-viewer rendering.  Always `.personalized` for
        /// students and for the submission-history view.
        let viewMode: NotebookViewMode
        /// True when this render is a pane of the assignment workbench.
        /// Purely presentational — it suppresses the site chrome and lets the
        /// editor iframe fill the pane.  `nil` (not `false`) when absent, so
        /// the standalone page's HTML is unchanged.
        let embedded: Bool?
        /// The lecture-notebook item when the setup holds one
        /// (docs/lecture-notebooks.md): no Submit, no grading, and the
        /// author's copy is a draft as an assignment's is.
        var lecture: APICourseContentItem?
        /// The viewer's own deadline extension on the assignment, or nil.
        var extensionDueAt: Date?

        /// The deadline in force for the viewer: the later of the class due
        /// date and their extension (UI audit #3424, finding 1).
        var effectiveDueAt: Date? {
            laterDeadline(baseline: assignment?.dueAt, extensionDueAt: extensionDueAt)
        }
        var dueLabel: String? { effectiveDueAt.map(waterlooDateTimeText) }
        var dueISO: String? { effectiveDueAt.map(iso8601String) }
        /// "(extension)" while an extension is active, as on the dashboard.
        var dueNote: String? {
            studentHasActiveExtension(extensionDueAt: extensionDueAt) ? "(extension)" : nil
        }
    }

    /// The Download target for the open file plus the student "View solution"
    /// link, resolved together because both depend on who is looking:
    /// students reach the solution only through the reveal gate
    /// (`solutionVisibleToStudent`), so their download targets the gated
    /// student route rather than the staff files route (which would 403 the
    /// same student the page just admitted), and the solution link renders
    /// only on the assignment view once the gate admits them — staff reach
    /// the solution through the workbench tabs instead.
    private func notebookFileLinks(
        req: Request,
        args: NotebookPageRenderArgs,
        fileKind: NotebookFileKind
    ) async throws -> (downloadURL: String?, solutionViewURL: String?) {
        let downloadURL: String? = {
            // A lecture's notebook downloads through the same route as a
            // starter; `studentMayReadAssignmentContent` admits a published one.
            if args.lecture != nil { return "/api/v1/testsetups/\(args.setupID)/assignment/download" }
            guard let assignment = args.assignment else { return nil }
            return switch fileKind {
            case .assignment: "/api/v1/testsetups/\(args.setupID)/assignment/download"
            case .solution:
                args.isAuthor
                    ? "/instructor/\(assignment.publicID)/files/solution"
                    : "/testsetups/\(args.setupID)/solution/download"
            }
        }()
        var solutionViewURL: String?
        if !args.isAuthor, fileKind == .assignment, let assignment = args.assignment,
            try await solutionVisibleToStudent(assignment: assignment, user: args.user, on: req.db)
        {
            solutionViewURL = "/testsetups/\(args.setupID)/notebook?file=solution"
        }
        return (downloadURL, solutionViewURL)
    }

    /// Which reading of the notebook this request gets.
    ///
    /// Staff author these notebooks, so when there is a template to author —
    /// the stored notebook still carries `{{name}}` — that is their default
    /// view, and `?view=personalized` switches to the rendering for running
    /// and test-submitting.
    ///
    /// Everything else resolves to `.personalized`, which is what keeps this
    /// change confined to the case it is for:
    /// - **Students**, always. A raw `{{name}}` cell is not valid Python or R;
    ///   serving one would break the notebook and leak the class template.
    ///   The requested view is ignored rather than honoured, so the template
    ///   is not reachable by URL.
    /// - **An assignment with no personalization**, for staff too. The two
    ///   views are byte-identical there, so `.personalized` keeps the page
    ///   exactly as it was — Submit included.
    private func resolveNotebookViewMode(
        req: Request,
        setup: APITestSetup,
        assignment: APIAssignment?,
        fileKind: NotebookFileKind,
        isStaff: Bool,
        requested: String?
    ) async throws -> NotebookViewMode {
        guard isStaff else { return .personalized }
        guard
            await notebookHasPlaceholders(
                req: req, setup: setup, assignment: assignment, fileKind: fileKind)
        else {
            return .personalized
        }
        return notebookViewMode(from: requested) ?? .template
    }

    /// Opens the viewer's working copy for the page and returns the name of a
    /// staff draft's backup to link, if any.
    ///
    /// A staff copy on the server drive is a draft (#2925): it keeps
    /// unpublished edits across loads, and is refreshed from the stored
    /// notebook only when that changed elsewhere (`AuthoringDraftFiles`). A
    /// new-assignment draft (no assignment row yet) is not: its working copy
    /// *is* the stored notebook (`draftNotebookData`), so it stays a view on
    /// the IndexedDB drive, as does every staff copy behind the
    /// `ck_server_drive=0` opt-out: rebuilt from the stored notebook on load.
    private func openWorkingCopy(
        req: Request, source: WorkingCopySeedSource, relativePath: String, refresh: Bool, hasAssignment: Bool
    ) async throws -> String? {
        guard refresh, hasAssignment, JupyterLiteConfigFlagMiddleware.serverDriveEnabled(req) else {
            _ = try await ensureUserNotebookWorkingCopy(
                setupID: source.setupID,
                userID: source.userID,
                fallbackSetup: source.setup,
                relativePath: relativePath,
                defaultData: source.defaultData,
                refreshFromSeed: refresh,
                viewMode: source.viewMode,
                on: req.db, application: req.application, logger: req.logger
            )
            return nil
        }
        let outcome = try await ensureAuthoringDraft(
            source, relativePath: relativePath, on: req.db, application: req.application, logger: req.logger)
        if case .backedUp(let fileName) = outcome { return fileName }
        // A backup made by an earlier load or a save stays linked for a while,
        // so a reload does not lose the only pointer to it.
        return await recentAuthoringDraftBackup(relativePath: relativePath, application: req.application)
    }

    /// What a working copy of `fileKind` is seeded from, and whether an existing
    /// copy is refreshed from it. The page and `/notebook/source` both resolve
    /// it here, so the editor's frame and its content fetch never disagree.
    ///
    /// Course staff always open the stored notebook as it is now: the starter
    /// or the solution, refreshed whenever it has changed (by an MCP edit,
    /// another author's save, or a version restore). A stale staff copy would
    /// show the old notebook and, saved, would write it back over the new one.
    /// A student's copy holds their own work, so it is never refreshed; the
    /// solution, when revealed, still seeds it, and the starter comes from
    /// their latest submission inside `ensureUserNotebookWorkingCopy`.
    func workingCopySeed(
        req: Request,
        setup: APITestSetup,
        assignment: APIAssignment?,
        fileKind: NotebookFileKind,
        isStaff: Bool
    ) async throws -> (data: Data?, refresh: Bool) {
        switch fileKind {
        case .solution:
            let solution = try await solutionNotebookData(
                for: assignment, setup: setup, db: req.db,
                testSetupsDirectory: req.application.testSetupsDirectory)
            return (solution, isStaff)
        case .assignment:
            guard isStaff else { return (nil, false) }
            do {
                return (try await notebookData(for: setup), true)
            } catch {
                req.logger.warning(
                    "staff_working_copy_not_refreshed setup=\(setup.id ?? "unknown") reason=\(error)")
                return (nil, false)
            }
        }
    }

    /// Whether the stored notebook still carries `{{name}}` placeholders —
    /// i.e. whether the template and rendered views of it actually differ.
    /// Drives the staff view switch, which is pointless on an assignment
    /// without personalization.  Unreadable bytes answer `false`: the switch
    /// is an affordance, and a missing notebook has bigger problems.
    private func notebookHasPlaceholders(
        req: Request,
        setup: APITestSetup,
        assignment: APIAssignment?,
        fileKind: NotebookFileKind
    ) async -> Bool {
        let data: Data? =
            switch fileKind {
            case .assignment: try? await notebookData(for: setup)
            case .solution:
                try? await solutionNotebookData(
                    for: assignment, setup: setup, db: req.db,
                    testSetupsDirectory: req.application.testSetupsDirectory)
            }
        guard let data else { return false }
        return !NotebookSubstitution.placeholderNames(in: data).isEmpty
    }

    /// Decodes the manifest's *effective* grading mode for the notebook
    /// template — the value `notebook.js` / `browser-runner.js` use to decide
    /// whether to grade in-page.  Effective, not stored: an upload-mode
    /// assignment must never boot the browser runner, whatever an imported
    /// manifest claims.  Falls back to `.browser` whenever the manifest can't
    /// be decoded.
    func decodeManifestGradingMode(_ setup: APITestSetup) -> String {
        let data = Data(setup.manifest.utf8)
        guard let manifest = decodeManifest(from: data) else {
            return GradingMode.browser.rawValue
        }
        return manifest.effectiveGradingMode.rawValue
    }

    // MARK: - GET /testsetups/:id/notebook/source

    @Sendable
    func notebookSource(req: Request) async throws -> Response {
        struct NotebookSourceQuery: Content {
            var file: String?
            var view: String?
            var submissionID: String?
            var edit: Bool?
        }
        let user = try req.auth.require(APIUser.self)
        guard let userID = user.id else { throw AppError.unauthenticated }
        guard
            let setupID = req.parameters.get("testSetupID"),
            let setup = try await APITestSetup.find(setupID, on: req.db)
        else {
            throw AppError.notFound(resource: "Assignment")
        }

        try await req.cachedRequireCourseEnrollment(caller: user, courseID: setup.courseID)

        // Same closed-assignment gate as the notebook page, applied to the raw
        // content endpoint so a student can't fetch a not-yet-opened lab's
        // starter notebook by hitting `/notebook/source` directly.  A
        // legitimately reachable closed assignment already has a participation
        // row (or a submission), so this never fires on normal page loads.
        let isStaff = try await req.cachedIsCourseStaff(user, inCourse: setup.courseID)
        if !isStaff {
            if let assignment = try await assignmentByTestSetupID(setupID, on: req.db) {
                if !(try await isAssignmentEffectivelyOpen(assignment, for: user, req: req)),
                    !(try await studentHasOpenedAssignment(assignment: assignment, userID: userID, on: req.db))
                {
                    throw AppError.forbidden(action: "open the notebook for an assignment that is not open")
                }
            } else if let lecture = try await LectureNotebookService.item(forSetupID: setupID, on: req.db),
                !LectureNotebookService.isVisibleToStudents(lecture)
            {
                // An unpublished lecture notebook, on the page's own rule.
                throw AppError.notFound(resource: "Notebook")
            }
        }

        let query = try req.query.decode(NotebookSourceQuery.self)

        // When serving a submission view, read from the submission-specific
        // working copy path that notebookPage already wrote to disk.
        if let submissionID = query.submissionID, !submissionID.isEmpty {
            // The ID goes into a file path, so it must name a submission of
            // this setup that the caller may open, as on the notebook page.
            // Unchecked, a crafted ID reached a path outside the caller's
            // folder.
            _ = try await notebookDataForHistorySelection(
                caller: user, submissionID: submissionID, setupID: setupID, userID: userID, on: req.db)
            let userSlug = userID.uuidString.lowercased()
            let relativePath = "users/\(userSlug)/\(setupID)/view-\(submissionID).ipynb"
            let payload = try await ensureUserNotebookWorkingCopy(
                setupID: setupID,
                userID: userID,
                fallbackSetup: setup,
                relativePath: relativePath,
                on: req.db, application: req.application, logger: req.logger
            )
            var headers = HTTPHeaders()
            headers.replaceOrAdd(name: .contentType, value: "application/json; charset=utf-8")
            return Response(status: .ok, headers: headers, body: .init(data: payload))
        }

        let fileKind = notebookFileKind(from: query.file)
        let assignment = try await assignmentByTestSetupID(setupID, on: req.db)
        // The reference solution stays gated on the raw content endpoint with
        // exactly the page's rule (`solutionVisibleToStudent` for students,
        // unconditional for staff).  This endpoint once had no guard at all, so
        // any enrolled student could fetch the answer key as JSON by asking for
        // `?file=solution` directly — the exact bypass the page's own comment
        // warns about ("never serve the answer key early").
        if fileKind == .solution {
            try await requireSolutionVisible(assignment: assignment, user: user, isStaff: isStaff, on: req.db)
        }
        // Same resolution as the page, so the editor's frame and its content
        // fetch never disagree about which copy is open — and so a student
        // asking for `?view=template` by hand still gets their rendering.
        // Only `edit=1`, not `view=`: the page adds `edit=1` to every
        // content URL it builds for the editing view.
        let isAuthor = isStaff && query.edit == true
        let viewMode = try await resolveNotebookViewMode(
            req: req, setup: setup, assignment: assignment,
            fileKind: fileKind, isStaff: isAuthor, requested: query.view)
        let seed = try await workingCopySeed(
            req: req, setup: setup, assignment: assignment, fileKind: fileKind, isStaff: isAuthor)
        let relativePath =
            isAuthor
            ? userNotebookWorkingCopyRelativePath(
                setupID: setupID, userID: userID, fileKind: fileKind, viewMode: viewMode)
            : studentViewWorkingCopyRelativePath(
                setupID: setupID, userID: userID, fileKind: fileKind, isStaff: isStaff)

        let payload: Data
        if seed.refresh && assignment != nil && JupyterLiteConfigFlagMiddleware.serverDriveEnabled(req) {
            // A staff draft on the server drive follows the same rule as its
            // page (#2925): it keeps unpublished edits, follows a stored change
            // when it has none, and keeps them in a backup when both moved.
            _ = try await ensureAuthoringDraft(
                WorkingCopySeedSource(
                    setupID: setupID, userID: userID, setup: setup, defaultData: seed.data, viewMode: viewMode),
                relativePath: relativePath, on: req.db, application: req.application, logger: req.logger)
            let draftPath = req.application.directory.publicDirectory + "jupyterlite/files/" + relativePath
            payload = try await runBlocking { try Data(contentsOf: URL(fileURLWithPath: draftPath)) }
        } else {
            payload = try await ensureUserNotebookWorkingCopy(
                setupID: setupID,
                userID: userID,
                fallbackSetup: setup,
                relativePath: relativePath,
                defaultData: seed.data,
                refreshFromSeed: seed.refresh,
                viewMode: viewMode,
                on: req.db, application: req.application, logger: req.logger
            )
        }

        var headers = HTTPHeaders()
        headers.replaceOrAdd(name: .contentType, value: "application/json; charset=utf-8")
        return Response(status: .ok, headers: headers, body: .init(data: payload))
    }

    // MARK: - GET /testsetups/:id/solution/download

    /// Streams the reference solution file to a viewer the reveal gate admits:
    /// course staff always, an enrolled student once `solutionVisibleToStudent`
    /// says their reveal moment has passed.  This is the download students are
    /// linked to — the instructor files route stays staff-gated — and the only
    /// solution delivery an upload-only assignment has, since its solution is a
    /// source file with no notebook view.
    @Sendable
    func solutionDownload(req: Request) async throws -> Response {
        let user = try req.auth.require(APIUser.self)
        guard
            let setupID = req.parameters.get("testSetupID"),
            let setup = try await APITestSetup.find(setupID, on: req.db)
        else {
            throw AppError.notFound(resource: "Assignment")
        }
        try await req.cachedRequireCourseEnrollment(caller: user, courseID: setup.courseID)
        let isStaff = try await req.cachedIsCourseStaff(user, inCourse: setup.courseID)
        let assignment = try await assignmentByTestSetupID(setupID, on: req.db)
        try await requireSolutionVisible(assignment: assignment, user: user, isStaff: isStaff, on: req.db)
        return try await solutionFileDownloadResponse(req: req, assignment: assignment, setup: setup)
    }
}
