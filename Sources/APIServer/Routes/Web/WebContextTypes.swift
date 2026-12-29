// APIServer/Routes/Web/WebContextTypes.swift
//
// View-context structs for the WebRoutes pages.
// Extracted from WebRoutes.swift — no behaviour changes.

import Core
import Foundation
import SystemPackage

// MARK: - Index page context types

struct TestSetupRow: Encodable {
    let id: String
    let title: String?  // from APIAssignment; nil when instructor sees unpublished setups
    let notebookURL: String
    let submitURL: String
    let historyURL: String
    let suiteCount: Int
    let createdAt: String
    let dueAt: String?  // formatted due date, nil if no assignment or no due date
    /// The same deadline as an ISO-8601 instant, for the Due column's
    /// `.js-relative-time[data-iso]` countdown and its `data-sort-value`.
    /// The formatted string beside it stays the no-JS fallback.
    let dueAtISO: String?
    /// Formatted automatic open date, set only while the start date is still
    /// in the future. Drives the "Opens …" hint in the Due column; nil once
    /// the assignment has opened or when no open date is set.
    let opensAtText: String?
    let status: String  // "unpublished" | "open" | "closed" (per viewer; preview resolves here)
    /// True only for course staff viewing a Preview assignment: it functions as
    /// open for them but carries a subtle "staff-only" marker so they can tell
    /// at a glance it isn't visible to students yet. Always false for students.
    let staffOnly: Bool
    let isOpen: Bool
    /// True when the Edit link should be shown: the assignment is open for
    /// this user, OR it is closed but the student has previously opened it
    /// (so they can keep reviewing past work).  The Upload link stays gated
    /// on `isOpen` alone — you can never submit to a closed assignment.
    let canEdit: Bool
    let gradingMode: String  // "browser" | "worker" (effective — upload mode pins worker)
    let submissionMode: String  // "notebook" | "uploadOnly"; "uploadOnly" hides the editor actions
    let hasNotebook: Bool  // false → hide Edit button (no starter notebook available)
    /// The submission count, the latest submission and the grade that
    /// counts. `gradeIsOverridden` drives the "overridden" tag.
    let latest: LatestSubmissionCell
    /// Inline-visible achievement badges only — capped to
    /// `AchievementBadge.dashboardBadgeDisplayLimit` so a student with many
    /// awards doesn't balloon the row height.  The full set still shows on the
    /// submission view.
    let badges: [AchievementBadge]
    /// Count of earned badges beyond the inline-visible `badges` slice.  0 when
    /// every earned badge fits; otherwise drives the "+N" overflow pill.
    let extraBadgeCount: Int
    /// Comma-joined labels of the overflow badges, surfaced as the "+N" pill's
    /// tooltip.  nil when `extraBadgeCount` is 0.
    let extraBadgesTooltip: String?
    /// True when this student has an active deadline extension on this
    /// assignment.  Used by the template to show the Submit button and
    /// surface the effective deadline even when the assignment-wide
    /// deadline has passed.
    let hasActiveExtension: Bool
    /// Formatted deadline that actually applies to this user (assignment
    /// `dueAt` or the extension's `extendedDueAt`, whichever is later).
    /// nil when there's no deadline and no extension.
    let effectiveDueAtText: String?
    /// `effectiveDueAtText` as an ISO-8601 instant — same job as `dueAtISO`.
    let effectiveDueAtISO: String?
    /// True when the slip-day action is offered on this row (#1228): the
    /// deadline passed inside the claim window, the viewer is a student with
    /// balance, and no staff extension stands in the way.
    /// The three per-row action gates.  These live here rather than as
    /// conditions spelled out in the view because the Actions cell also needs to
    /// know whether it is offering *anything* (`hasAnyAction`), and two copies
    /// of the same four conditions would eventually disagree — rendering a
    /// dash beside live buttons, or buttons beside a dash.
    let showEditAction: Bool
    let showUploadAction: Bool
    let showResetNotebookAction: Bool
    /// The OR of the three gates above plus `slipDayAvailable`.  Stored rather
    /// than computed because `Encodable` synthesis only encodes stored
    /// properties, so a computed one would not be encoded; the builder
    /// derives it from the gates rather than respelling their conditions.
    let hasAnyAction: Bool
    let slipDayAvailable: Bool
    let slipDayURL: String
    /// Tooltip/aria text for the calendar action, naming the exact deadline
    /// the spend would produce ("Use a slip day — extends your deadline to
    /// …"); empty when the action is hidden.
    let slipDayActionLabel: String
    /// True when the "View solution" action is offered on this row: the
    /// assignment's reveal policy is on and this student's own reveal moment
    /// has passed — the same rule the serving routes enforce.
    let solutionAvailable: Bool
    /// Where the solution action leads: the notebook page's solution view, or
    /// the plain download for an upload-only assignment.
    let solutionURL: String
    /// The class activity's leaderboard when this viewer may open it
    /// (`ClassActivity.leaderboardPath`); nil hides the action.
    let leaderboardURL: String?
    /// The declared type, which picks the row tile (docs/assignment-types.md).
    var assignmentType: AssignmentType = .assignment
    /// The buttons of the content items attached to this assignment (a lab's
    /// slides), drawn after the assignment's own actions. Filled by
    /// `buildIndexDisplayGroups`, and only with the items this viewer may see
    /// (`ContentItemVisibility`).
    var materialActions: [ContentActionView] = []
    /// The titles of those same items, for the row's details line, so a
    /// button is not the only place the material is named.
    var materialTitles: [String] = []
}

struct LatestSubmissionItem: Encodable {
    let submissionID: String
    let submittedAtText: String
}

/// One ungraded content item (reference material) rendered inside a section on
/// the dashboards.  Shared by the student view (published items only) and the
/// instructor view (all items; `isPublished == false` shows a "Hidden" marker).
/// Ungraded, so it carries none of `TestSetupRow`'s grade / history / badge
/// fields — just a title, a kind label, and its links.
/// One hosted file attachment on a content item, ready for the download link
/// (the gated `/content-files/:itemID/:attachmentID` route).
struct ContentAttachmentView: Encodable {
    let id: String
    let displayName: String
    let downloadURL: String
    let sizeLabel: String  // e.g. "1.2 MB"
    /// "/content-files/<item>/<att>/view" iff the stored file is a PDF, else nil.
    /// The extension decides here; the route re-checks the file's magic bytes,
    /// which a view model cannot read.
    let viewURL: String?
}

/// One icon button in a row's Actions cell.  Content items use the same
/// `.action-btn-icon` vocabulary as assignment actions, so every button on the
/// dashboard lines up.
struct ContentActionView: Encodable {
    let href: String
    let iconHref: String  // "#i-file-text" | "#i-download" | "#i-notebook" | "#i-external"
    let label: String  // title + aria-label
    let opensNewTab: Bool  // true → target="_blank" rel="noopener noreferrer"
}

struct ContentItemRow: Encodable {
    let id: String
    let title: String
    let kind: String  // raw ContentItemKind
    let kindLabel: String  // human-facing label, e.g. "Notebook"
    let itemDescription: String?
    let links: [ContentLink]
    /// Hosted file attachments, rendered as download links beside `links`.
    let attachments: [ContentAttachmentView]
    let updatedLabel: String?
    /// False → a draft item hidden from students (surfaced only on the
    /// instructor dashboard as a "Hidden" marker).
    let isPublished: Bool
    /// Kind-tile glyph (a sprite id); "" for a heading, which has no tile.
    let iconHref: String
    let isHeading: Bool
    /// " · "-joined details line: updated label, attachments, description.  The
    /// kind label is rendered separately, so it is not part of this string.
    let detailsText: String
    /// Icon buttons for the Actions cell: a lecture notebook's editor first,
    /// then attachments, then links.
    let actions: [ContentActionView]
    /// The public ID of the assignment this item is attached to, for the
    /// instructor edit form; nil for a standalone item. Set by the instructor
    /// dashboard builder, which holds the id map; the student page leaves it.
    var attachedAssignmentPublicID: String?
    /// A lecture notebook's editing view, for the instructor row's ⋯ menu; nil
    /// on the student page and for every other item.
    var lectureEditURL: String?

    init(from item: APICourseContentItem) {
        let itemID = item.id?.uuidString ?? ""
        self.id = itemID
        self.title = item.title
        self.kind = item.kind.rawValue
        self.kindLabel = item.isLectureNotebook ? "Lecture notebook" : ContentItemRow.label(for: item.kind)
        self.itemDescription = item.itemDescription
        self.links = item.links
        let attachmentViews = item.attachments.map { attachment in
            let downloadURL = "/content-files/\(itemID)/\(attachment.id.uuidString)"
            let isPDF = ContentItemRow.hasPDFExtension(attachment.originalName)
            return ContentAttachmentView(
                id: attachment.id.uuidString,
                displayName: attachment.displayName,
                downloadURL: downloadURL,
                sizeLabel: ByteCountFormatter.string(
                    fromByteCount: Int64(attachment.sizeBytes), countStyle: .file),
                viewURL: isPDF ? downloadURL + "/view" : nil)
        }
        self.attachments = attachmentViews
        self.updatedLabel = item.updatedLabel
        self.isPublished = item.isPublished
        self.iconHref = ContentItemRow.iconHref(for: item.kind)
        self.isHeading = item.kind == .heading
        self.detailsText = ContentItemRow.detailsText(
            updatedLabel: item.updatedLabel, attachments: attachmentViews,
            description: item.itemDescription)
        // A lecture notebook opens in the editor (docs/lecture-notebooks.md),
        // in this tab: it is the course's own page, not another site.
        let lectureActions = item.lectureTestSetupID.map { setupID in
            [
                ContentActionView(
                    href: "/testsetups/\(setupID)/notebook", iconHref: "#i-notebook",
                    label: "Open \(item.title) in the notebook editor", opensNewTab: false)
            ]
        }
        self.actions =
            (lectureActions ?? [])
            + attachmentViews.map(ContentItemRow.action(for:))
            + item.links.map { ContentItemRow.action(for: $0, kind: item.kind) }
    }

    /// The row on the instructor's item list: a lecture notebook's ⋯ menu also
    /// opens the editing view, where a Save stores the notebook students open.
    static func forStaff(from item: APICourseContentItem) -> ContentItemRow {
        var row = ContentItemRow(from: item)
        row.lectureEditURL = item.lectureTestSetupID.map { "/testsetups/\($0)/notebook?edit=1" }
        return row
    }

    static func iconHref(for kind: ContentItemKind) -> String {
        switch kind {
        case .slides: return "#i-slides"
        case .notebook: return "#i-notebook"
        case .document: return documentIconHref
        case .link: return "#i-link"
        case .outline: return "#i-list"
        case .heading: return ""
        }
    }

    static func detailsText(
        updatedLabel: String?, attachments: [ContentAttachmentView], description: String?
    ) -> String {
        var parts: [String] = []
        if let updatedLabel, !updatedLabel.isEmpty { parts.append("Updated \(updatedLabel)") }
        parts += attachments.map { "\($0.displayName), \($0.sizeLabel)" }
        if let description, !description.isEmpty { parts.append(description) }
        return parts.joined(separator: " · ")
    }

    /// The document page: the document kind tile, and the button that opens a
    /// PDF. Both mean "a document", so they share one constant.
    static let documentIconHref = "#i-file-text"

    /// The glyph for a PDF, hosted or linked. Where the file is stored does
    /// not change what it is, so a hosted PDF and a linked PDF look the same,
    /// and a PDF never borrows `#i-external`, which means "another website".
    static let pdfIconHref = documentIconHref

    /// True when a file name or URL path ends in `.pdf`, in any case.
    static func hasPDFExtension(_ path: String) -> Bool {
        (FilePath(path).extension ?? "").lowercased() == "pdf"
    }

    private static func action(for attachment: ContentAttachmentView) -> ContentActionView {
        if let viewURL = attachment.viewURL {
            return ContentActionView(
                href: viewURL, iconHref: pdfIconHref,
                label: "Open \(attachment.displayName) in a new tab (\(attachment.sizeLabel))",
                opensNewTab: true)
        }
        return ContentActionView(
            href: attachment.downloadURL, iconHref: "#i-download",
            label: "Download \(attachment.displayName) (\(attachment.sizeLabel))",
            opensNewTab: false)
    }

    private static func action(for link: ContentLink, kind: ContentItemKind) -> ContentActionView {
        // Do not double the verb: "Open in JupyterHub" stays as written.
        let label =
            link.label.lowercased().hasPrefix("open") ? link.label : "Open \(link.label)"
        // A slides item often carries "PDF" and "Jupyter Notebook" side by
        // side, so each link says what it opens. A PDF is checked first: a
        // notebook item's "PDF" link is still a PDF.
        let iconHref: String
        if isPDFLink(link) {
            iconHref = pdfIconHref
        } else if kind == .notebook || link.label.lowercased().contains("notebook") {
            iconHref = "#i-notebook"
        } else {
            iconHref = "#i-external"
        }
        return ContentActionView(href: link.url, iconHref: iconHref, label: label, opensNewTab: true)
    }

    /// A link is a PDF when its URL path ends in `.pdf` or its label has the
    /// word "PDF" ("Slides (PDF)", not "Why PDFs are hard"). A link only gives
    /// these two signals: a PDF behind a download URL with another label keeps
    /// `#i-external`.
    static func isPDFLink(_ link: ContentLink) -> Bool {
        if link.label.contains(/\bpdf\b/.ignoresCase()) { return true }
        guard let path = URLComponents(string: link.url)?.path else { return false }
        return hasPDFExtension(path)
    }

    static func label(for kind: ContentItemKind) -> String {
        switch kind {
        case .link: return "Link"
        case .notebook: return "Notebook"
        case .document: return "Document"
        case .slides: return "Slides"
        case .outline: return "Outline"
        case .heading: return "Heading"
        }
    }
}

/// When a list earns a Filter box.  One threshold for every list on the site
/// (the student dashboard's sections, the instructor pages), so "a filter
/// appears at 8 rows" is one rule and not one number per page.
enum ListFilterPolicy {
    static let minimumRows = 8

    static func showsFilter(rowCount: Int) -> Bool { rowCount >= minimumRows }
}

/// One rendered group on the student dashboard.  A named section renders an
/// `<h2>` heading; the trailing "ungrouped" bucket carries `name == nil` so it
/// renders no heading.  Each group carries one ordered `items` list that
/// interleaves the section's assignments and content items by their shared
/// `sort_order` (the two stacked lanes were merged in the unified-interleave
/// pass).  `IndexPage` renders it.
struct IndexDisplayGroup: Encodable {
    /// A filter box is noise on a short list.  Shown only on named sections with
    /// at least this many rows; the ungrouped bucket never gets one.
    static let filterThreshold = ListFilterPolicy.minimumRows

    let name: String?  // nil → ungrouped bucket (no heading)
    let items: [IndexSectionItem]
    let showFilter: Bool

    init(name: String?, items: [IndexSectionItem]) {
        self.name = name
        self.items = items
        self.showFilter = name != nil && ListFilterPolicy.showsFilter(rowCount: items.count)
    }
}

// MARK: - Notebook page

struct NotebookContext: Encodable {
    let testSetupID: String
    let assignmentTitle: String
    let notebookURL: String
    let jupyterLiteEditorURL: String
    let downloadURL: String?
    let gradingMode: String  // "browser" | "worker"
    /// True when the request's User-Agent is below Chickadee's supported-browser
    /// matrix (`SupportedBrowserMatrix`) — drives a non-blocking "your browser may
    /// not be fully supported" banner.  Conservative: only a confidently-old
    /// browser sets this; an unknown/unparseable UA does not.
    let browserUnsupported: Bool
    let showSubmit: Bool
    /// True when the assignment is closed (deadline passed without an active
    /// override, or explicitly closed by the instructor).  Drives the
    /// submission affordances and the header notice.
    let isClosed: Bool
    /// True when the editor itself must be locked: `notebook.js` reads this via
    /// the iframe's `data-read-only` attribute to disable cell editing and run
    /// shortcuts inside JupyterLite.  A closed assignment is read-only for
    /// students, but *not* for course staff — they author the starter and
    /// solution notebooks in this editor, and an assignment is closed for the
    /// whole time it is being written (creation, cloning, and every save return
    /// it to `.closed`).  Submission stays gated by `isClosed` for everyone.
    let isReadOnly: Bool
    /// True when the viewer may write what they are editing back to the
    /// assignment — course staff (TA+) on a non-archived course, viewing the
    /// starter or solution notebook (never a past submission).  Renders the
    /// "Save to assignment" button, which POSTs to
    /// `/testsetups/:id/notebook/save`.
    let canSaveToAssignment: Bool
    /// Which notebook is open — `"assignment"` or `"solution"`.  Labels the
    /// save button and rides along as the endpoint's `?file=` argument.
    let fileKind: String
    /// True when the editor holds the author's *template* — `{{name}}` left
    /// standing — rather than a rendering of it.  Staff default on an
    /// assignment with personalization; never true for a student.  Drives the
    /// header notice and the absence of Submit (a template does not run).
    let isTemplateView: Bool
    /// Link to the same notebook in the other view, or nil when there is
    /// nothing to switch between (no placeholders, or the viewer is not
    /// staff).  Rides `?view=` on the notebook page.
    let viewToggleURL: String?
    /// Student link to the revealed reference solution, or nil when the viewer
    /// may not see it (policy off, their reveal moment not reached, staff —
    /// who use the workbench tabs — or already on the solution view).
    let solutionViewURL: String?
    /// True when a student is viewing the revealed reference solution — drives
    /// the "Reference solution" toolbar notice.  Always false for staff, whose
    /// solution view is an authoring surface with its own save controls.
    let isStudentSolutionView: Bool
    /// Unix-epoch mtime (seconds) of the user's working-copy notebook file
    /// on disk at render time.  Embedded in the iframe as
    /// `data-working-copy-mtime`; `notebook.js` compares it against a
    /// per-setup value in `localStorage` and force-overwrites the
    /// in-browser IndexedDB copy when the server's mtime is newer (e.g.
    /// after an instructor "Reset notebook" action).  0 if the working
    /// copy could not be stat'd.
    let workingCopyMtime: Int
    let currentUser: CurrentUserContext?
    /// True when this page is being rendered into a pane of the assignment
    /// workbench rather than as a top-level document.  The layout reads it to
    /// suppress the site chrome (nav, colour bar, course tabs); the notebook
    /// page reads it to let the editor iframe fill the pane.  `nil` on every
    /// standalone render, which is what keeps the existing page byte-identical.
    let embedded: Bool?
    /// True for a student on an assignment with both AI-assisted feedback
    /// gates on (docs/ai-assisted-feedback.md): the header says so before
    /// they submit.
    var aiFeedbackNotice = false
    /// The declared language's name when it has an editor kernel ("Python"),
    /// for the loading panel and the kernel chip. Nil when the assignment
    /// declares no language, or one that is upload-only.
    let kernelLanguage: String?
    /// The viewer's own bird for the loading panel, with the curious face, or
    /// nil when they have no bird.
    let bootBird: AvatarPresentation?
    /// The due date for the toolbar, formatted for display, or nil. For a
    /// student it is the deadline in force for them, extension included.
    var dueLabel: String?
    /// The same due date as ISO 8601, for the relative reading.
    var dueISO: String?
    /// A qualifier after the date, "(extension)" while one is active.
    var dueNote: String?
    /// True when the notebook is a lecture notebook (docs/lecture-notebooks.md):
    /// ungraded, so the page has no Submit and no upload, and the reset goes
    /// back to the instructor's version.
    var isLecture = false
    /// The patterns the editor extension reads defined names with.
    var definitionPatterns: [String] = []
    /// The guide of the student whose notebook a workbench preview shows
    /// (notebook views NB6b), or nil. A student's own notebook reads its
    /// guide from `/testsetups/:id/notebook-guide.json` instead.
    var previewGuideURL: String?
    /// True when the editor may use the server-backed drive (#469): the copy
    /// holds the viewer's own work and nothing on the server rewrites it under
    /// the open editor. False for a staff authoring copy, which the page
    /// rebuilds from the stored notebook on every load (`workingCopySeed`), and
    /// for a submission record or a preview. Rendered as
    /// `data-server-drive`; `serverDrive.ts` and `notebook.js` read it.
    var serverDrive = false
    /// The file that kept a staff member's unpublished draft edits when the
    /// stored notebook had changed elsewhere since (#2925), or nil. The page
    /// names it, so the author can find and compare it.
    var draftBackupFileName: String?
    /// Where the author downloads that file: its URL under `/jupyterlite/files/`.
    var draftBackupURL: String?
    /// The declared language's kernel boot files as JSON (`KernelAssetList`),
    /// for the cold-load measurement in `kernel-asset-telemetry.js`. Empty
    /// when the language has no vendored kernel.
    var kernelAssetsJSON = ""
}

// MARK: - Submission history page

/// One row of the student's own history page: the row the two staff history
/// pages show, plus the notebook link only the student's page offers.
struct SubmissionHistoryRow: Encodable {
    let history: AssignmentSubmissionHistoryRow
    let submissionFilename: String?
    let canOpenInNotebook: Bool
    let openInNotebookURL: String?
}

// MARK: - Submission result page

struct OutcomeRow: Encodable {
    let testName: String
    let tier: String
    let status: String  // pass | fail | error | timeout
    let shortResult: String
    let longResult: String?  // full output shown in <details>; nil for passing tests
    let markLabel: String  // Pass | Fail | Error | Timeout | —
    let markClass: String  // pass | fail | error | timeout | skipped
    let isSkipped: Bool  // shortResult matches the dependency-skip pattern
    let blockerName: String?  // extracted prerequisite name ("test_build"), no extension
    let deltaImproved: Bool  // was non-pass last attempt, is pass now
    let deltaRegressed: Bool  // was pass last attempt, is non-pass now
    let pointsLabel: String?  // e.g. "2 pts" when assignment is weighted; nil otherwise
    let hint: String?  // instructor "💡 Hint" callout, present only on failing tests
    /// True on the FIRST non-passing row that has output, so its panel renders
    /// open while the rest stay closed.  A reader lands on the first thing to
    /// fix without five stack traces unrolling at once.
    var isFirstFailureOutput: Bool = false
}

/// One section block on the student submission page.  `sectionName == nil`
/// means "render these outcomes with no heading" — used for the legacy /
/// ungrouped bucket so the page looks identical to the pre-sections layout
/// when an assignment has no sections defined.
struct SectionedOutcomes: Encodable {
    let sectionName: String?
    let outcomes: [OutcomeRow]
    /// Aggregate pass/fail counts for the secret-tier tests that belong to
    /// this section (students only; nil when the section has no secret tests
    /// or the viewer is an instructor, who sees secret tests itemized as
    /// ordinary rows instead).  Secret tests are never named or itemized for
    /// students — surfacing the per-section count lets a student see *where*
    /// hidden tests are failing without revealing which.
    let secretSummary: TierSummary?
    /// The same secret outcomes as MASKED rows — "hidden test 1…N", each
    /// carrying its real mark and its points but no name, message, output,
    /// hint or blocker.
    ///
    /// The complaint the summary line left unanswered was never that names are
    /// hidden; it is that a student could not tell how many points moved or how
    /// many things broke. These rows answer that without revealing which test
    /// is which. Empty when the viewer sees secret tests itemized normally (an
    /// instructor, or a student who spent the reveal token).
    let secretRows: [OutcomeRow]
    /// "4 hidden tests · 4 of 8 points" — the stake, stated in the block
    /// header. nil when there are no secret tests in this section.
    let secretStake: String?
}

/// Aggregate pass/fail summary for a tier that is never itemized for the
/// student (currently secret).  No individual test names or output are
/// included — only counts.
struct TierSummary: Encodable {
    let total: Int
    let passCount: Int
    let failCount: Int
    let errorCount: Int
    let timeoutCount: Int
    /// true = release tier hidden until deadline; false = secret (never shown)
    let isRelease: Bool

    init(outcomes: [TestOutcome], isRelease: Bool) {
        total = outcomes.count
        passCount = outcomes.count(where: { $0.status == .pass })
        failCount = outcomes.count(where: { $0.status == .fail })
        errorCount = outcomes.count(where: { $0.status == .error })
        timeoutCount = outcomes.count(where: { $0.status == .timeout })
        self.isRelease = isRelease
    }
}

struct SubmissionContext: Encodable {
    let submissionID: String
    let testSetupID: String
    let status: String
    let attemptNumber: Int
    let submissionFilename: String?
    let openInNotebookURL: String?
    let isPending: Bool
    /// True when the browser run is done but the worker hasn't reported yet.
    let isBrowserComplete: Bool
    /// "browser" or "worker" — which result is currently displayed.
    let resultSource: String
    let buildFailed: Bool
    let compilerOutput: String?
    let hasWarnings: Bool
    let warnings: [String]
    let outcomes: [OutcomeRow]
    /// Outcomes grouped into sections for the student view.  When a manifest
    /// has no sections (or no outcome carries a sectionID) this is a single
    /// bucket with `sectionName == nil`, which the template renders with no
    /// header — behaviour identical to the pre-sections page.
    let sectionedOutcomes: [SectionedOutcomes]
    let passCount: Int
    /// The other count tiles in the score band (`ResultCountTiles`): with
    /// `passCount` and `skippedCount` they partition the tests, so a test
    /// skipped behind a failed prerequisite is counted once, as skipped.
    let failCount: Int
    let errorCount: Int
    let timeoutCount: Int
    /// Tests skipped because a prerequisite failed, over every tier. Derived
    /// per outcome rather than being a `TestStatus`.
    let skippedCount: Int
    let totalTests: Int
    let gradePercent: Int
    /// True when an instructor has overridden this student's grade for the
    /// assignment.  The override is the effective grade regardless of this
    /// attempt's autograded score; the template shows `overrideGradeText`.
    let gradeIsOverridden: Bool
    /// Formatted override grade (e.g. "85%"), nil when not overridden.
    let overrideGradeText: String?
    let executionTimeMs: Int
    /// True when any test has points > 1 (i.e. grade uses weighted points).
    let isWeighted: Bool
    /// Sum of points across all tiers; equals totalTests when unweighted.
    let totalPoints: Int
    /// Sum of `points × score` across all tiers (partial credit included),
    /// preformatted for display ("3", "2.75"); equals passCount when unweighted.
    let earnedPoints: String
    /// True when a prior attempt exists and delta data is populated.
    let hasDelta: Bool
    /// E.g. "↑ fixed 2 tests · ↓ broke 1 test since attempt 3"; nil on first attempt.
    let deltaHeaderText: String?
    let badges: [AchievementBadge]
    /// Class-wide goals for this assignment with their current progress, shown
    /// as an "Achievements" section.  Empty when the assignment has no class
    /// goals (or the sweep hasn't produced a snapshot yet).
    let classGoals: [ClassGoalView]
    /// True when this viewer may spend their secret-reveal token here:
    /// toggle on, manifest has secret tests, viewer is the (non-staff)
    /// owner, token not yet spent.  Renders the offer box + POST form.
    let secretRevealAvailable: Bool
    /// True when the reveal is active (toggle on + token spent): secret
    /// rows are itemized and the "revealed" info banner shows.
    let secretRevealActive: Bool
    /// Link to the revealed reference solution for the owner-student, nil
    /// while their reveal moment has not arrived (or for staff).  Renders
    /// the "Solution available" notice box.
    let solutionURL: String?
    /// Link to the class activity's leaderboard, nil unless one is open to
    /// the viewer.
    let leaderboardURL: String?
    /// Staff-only link to the starter-to-submission diff; nil for students,
    /// for whom the comparison is not offered.
    let diffURL: String?
    /// The commit a GitHub submission was made from; nil for an upload.
    let sourceCommit: SubmissionSourceCommitView?
    /// Staff-released AI-assisted feedback on this submission's written
    /// answers (docs/ai-assisted-feedback.md), as paragraphs; empty when
    /// there is none.
    var releasedFeedback: [String] = []
    /// This submission's contribution to a class composite
    /// (docs/class-composite.md); nil on every other assignment.
    var compositeTile: CompositeTilePanel?
    /// The bird of the student who made the submission: reacting to this
    /// result when the viewer is that student, as stored when staff read it
    /// (docs/result-celebration.md). Nil for any other submission kind.
    var bird: SubmissionBird?
    /// The assignment's title, for the page's `<h1>` and tab title; nil when
    /// the submission has no published assignment.
    var assignmentTitle: String?
    /// When the submission arrived: an ISO 8601 stamp for the relative
    /// rendering, and its absolute form as the no-JS fallback.
    var submittedAtISO: String?
    var submittedAtText: String?
    /// The way back: the student's history of this assignment, or the
    /// assignment's submissions page for staff. Nil when there is none.
    var backURL: String?
    var backLabel: String?
}

/// The submitting student's bird on a result page, and how it reacts to the
/// result (`AvatarReaction`; `.none` for a staff reader). The reaction is
/// already applied to `avatar`.
struct SubmissionBird: Encodable {
    let avatar: AvatarPresentation
    let reaction: AvatarReaction
    /// The viewer is the student who made the submission. Only their own
    /// bird reacts to their pointer; staff see `.submission-bird-other`.
    var isOwn = false
    /// The celebration the page plays, nil when it plays none.
    var celebration: SubmissionCelebration?
    /// The autograded grade is 100% and no override replaces it: the grade
    /// reads in the open colour on every load (docs/result-celebration.md).
    var isFullMarks = false
    /// The item that this page load granted, for the Earned toast; nil
    /// shows no toast.
    var earned: SubmissionEarnedItem?
}

/// The repository and commit a GitHub submission came from
/// (docs/github-submissions.md slice 3), for the results page.
struct SubmissionSourceCommitView: Encodable, Equatable {
    let repositoryName: String
    let shortSHA: String
    let commitURL: String

    /// The view for a GitHub submission, or nil for any other row.
    init?(submission: APISubmission) {
        guard submission.sourceKind == SubmissionSource.github.rawValue,
            let name = submission.sourceRepoName, let sha = submission.sourceCommit
        else { return nil }
        repositoryName = name
        shortSHA = String(sha.prefix(7))
        commitURL = GitHubSourceLink.commitURL(repositoryName: name, sha: sha)
    }
}

/// One class-goal achievement's display state for the submission page.
struct ClassGoalView: Encodable {
    let name: String
    let detail: String?
    /// e.g. "+5 pts", or the reward label for non-points rewards.
    let rewardLabel: String
    /// 0–100 — the share of the goal reached (the progress-bar fill).
    let progressPercent: Int
    let studentsMeeting: Int
    let denominator: Int
    /// What `studentsMeeting` counts, in the reader's words: "students" on a
    /// grade goal, "students contributing" on a union goal.
    ///
    /// The arithmetic is identical — a count of enrolled students over the
    /// roster — but the per-student predicate is not, and one noun phrase for
    /// both invites "12 students have finished" on a bug hunt.
    let studentsLabel: String
    /// UNION goals only: "9 / 15 items found", the coverage half of the goal.  nil on
    /// a grade-counted goal, which unions nothing.
    ///
    /// Without it the status line reads "40% of the way · 30 / 30 students",
    /// which is two true numbers that together look wrong — the bar reports the
    /// SMALLER of coverage and breadth, so a class that has met breadth needs
    /// to see the half still holding the goal back.
    let coverageSummary: String?
    /// True once the class has fully reached the goal.
    let met: Bool
    /// True once the deadline has passed and the snapshot is final.
    let locked: Bool
}
