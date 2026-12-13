// APIServer/Views/Pages/AdminPage.swift
//
// GET /admin: the admin Overview. Diagnostic cards, the runners table (polled
// through `WorkerRows`), the active courses and the database configuration.
// Public/admin-dashboard.js wires the cards, the Active Users card and the
// import-course picker.

import Core
import Elementary

struct AdminPage: HTML {
    let page: PageRequestContext
    let workers: [AdminRunnerRow]
    let courses: [AdminCourseRow]
    /// The default (24h) activity series, drawn before the first poll.
    let activityChart: ActivityChartData
    /// The live database configuration (`DatabaseProfileService`).
    let database: DatabaseProfileSnapshot

    /// Whether the course list is long enough to earn a filter box.
    private var showCourseFilter: Bool {
        ListFilterPolicy.showsFilter(rowCount: courses.count)
    }

    var body: some HTML {
        BaseLayout(title: "Admin", page: page) {
            AdminTabs(active: .overview, page: page)
            diagnosticsSection
            runnersSection
            coursesSection
            AdminDatabaseSection(database: database)
            script(.src(page.asset("/sortable-table.js"))) {}
            script(.src(page.asset("/list-filter.js"))) {}
            script(.src(page.asset("/table-poll.js"))) {}
            script(.src(page.asset("/admin-dashboard.js"))) {}
        }
    }

    // MARK: - Diagnostics

    private var diagnosticsSection: some HTML {
        section(.class("diagnostics-section")) {
            div(.class("diagnostics-cards"), .id("diagnostics-cards")) {
                div(
                    .class("diagnostic-card diagnostic-card-cyclable"), .dataFlag("activity-card"),
                    .role("button"), .tabindex(0)
                ) {
                    div(.class("diagnostic-label")) {
                        span(.class("diagnostic-window-chip"), .ariaHidden) { "24h" }
                        DiagnosticWindowSpoken(chip: "24h")
                        " Active Users"
                    }
                    div(.class("diagnostic-value"), .id("activity-card-value")) { "—" }
                    DiagnosticCardPressHint()
                    div(.class("diagnostic-spark"), .id("activity-card-spark"), .ariaHidden) {
                        for bucket in activityChart.buckets {
                            div(
                                .class("spark-slot"), .data("count", value: String(bucket.count)),
                                .data("label", value: bucket.label)
                            ) {
                                span(.class("spark-fill")) {}
                            }
                        }
                    }
                }
                MetricsDiagnosticCard(
                    hook: .admin, key: "jobsProcessed", label: "Jobs Processed",
                    valueID: "diag-jobs-processed")
                MetricsDiagnosticCard(
                    hook: .admin, key: "load", label: "Max Load", valueID: "diag-max-load")
                MetricsDiagnosticCard(
                    hook: .admin, key: "queueWaitP95Ms", label: "P95 Wait Time",
                    valueID: "diag-queue-p95")
            }
        }
    }

    // MARK: - Runners

    private var runnersSection: some HTML {
        section(.class("page-section")) {
            h2 { "Runners" }
            table(
                .id("workers-table"), .class("results-table section-items section-items--manage sortable-table"),
                .data("sort-initial", value: "runner:asc"), .data("sort-tiebreak", value: "runner"),
                .data("poll-url", value: "/admin/runners?fragment=rows"), .data("poll-interval", value: "5000")
            ) {
                colgroup {
                    col(.class("section-items-tile"))
                    col()
                    col(.class("section-items-status"))
                    col(.class("section-items-seen col-hide-phone"))
                    col(.class("section-items-count"))
                }
                thead {
                    tr {
                        th(.custom(name: "scope", value: "col")) { span(.class("visually-hidden")) { "Runner" } }
                        SortHeader(key: "runner", type: "text", label: "Runner")
                        SortHeader(key: "load", type: "number", label: "Load")
                        SortHeader(key: "last-active", type: "date", label: "Last active", hideOnPhone: true)
                        th(.custom(name: "scope", value: "col")) { span(.class("visually-hidden")) { "Open" } }
                    }
                }
                tbody(.id("workers-body")) {
                    WorkerRows(workers: workers)
                }
            }
        }
    }

    // MARK: - Courses

    private var coursesSection: some HTML {
        section(.class("page-section")) {
            div(.class("page-titlebar")) {
                h2 {
                    "Courses "
                    span(.class("text-muted")) { "\(courses.count) active" }
                }
                addMenu
            }
            // The hidden import form, submitted by the menu item above.
            form(
                .method(.post), .action("/admin/courses/import"), .enctype(.multipartFormData),
                .id("importCourseForm")
            ) {
                CSRFField(token: page.csrfToken)
                input(
                    .type(.file), .name("file"), .custom(name: "accept", value: ".zip"), .id("importCourseFile"),
                    .hidden)
            }
            if courses.isEmpty {
                p(.class("empty")) { "No courses yet." }
            } else {
                if showCourseFilter {
                    courseFilter
                }
                coursesTable
            }
        }
    }

    private var addMenu: some HTML {
        details(.class("add-section-details popup-anchor")) {
            summary(.class("btn action-btn summary-btn")) {
                "+ Add "
                Icon("i-chevron-down")
            }
            div(.class("add-section-popup card suite-section-popup row-menu-panel"), .role("menu")) {
                a(.class("row-menu-item"), .href("/admin/courses/new"), .role("menuitem")) {
                    span(.class("item-tile"), .data("kind", value: "notebook")) { Icon("i-plus") }
                    span {
                        "Create course"
                        br()
                        span(.class("card-meta")) { "A new offering in a term" }
                    }
                }
                button(.class("row-menu-item"), .type(.button), .id("importCourseBtn"), .role("menuitem")) {
                    span(.class("item-tile"), .data("kind", value: "document")) { Icon("i-upload") }
                    span {
                        "Import course bundle"
                        br()
                        span(.class("card-meta")) { "From a .zip exported here" }
                    }
                }
            }
        }
    }

    private var courseFilter: some HTML {
        div(.class("toolbar toolbar--end section-gap")) {
            span(.class("filter-group")) {
                label(.class("filter-label"), .for("courses-filter")) { "Filter" }
                input(
                    .id("courses-filter"), .class("form-input filter-input"), .type(.search),
                    .placeholder("Filter by code or name…"), .data("list-filter", value: "courses-table"),
                    .data("list-filter-empty", value: "No courses match this filter."))
            }
        }
    }

    private var coursesTable: some HTML {
        table(.class("results-table section-items section-items--manage"), .id("courses-table")) {
            colgroup {
                col(.class("section-items-tile"))
                col()
                col(.class("section-items-count"))
                col(.class("section-items-count"))
            }
            thead(.class("visually-hidden")) {
                tr {
                    th(.custom(name: "scope", value: "col")) { "Course" }
                    th(.custom(name: "scope", value: "col")) { "Name" }
                    th(.custom(name: "scope", value: "col")) { "Students" }
                    th(.custom(name: "scope", value: "col")) { "Actions" }
                }
            }
            tbody {
                for course in courses {
                    AdminCourseTableRow(course: course, csrfToken: page.csrfToken)
                }
            }
        }
    }
}

/// One active course, with its clone link and its export and archive menu.
private struct AdminCourseTableRow: HTML {
    let course: AdminCourseRow
    let csrfToken: String

    private var detailsText: String {
        let submissions = "\(course.submissionCount) \(course.submissionCount == 1 ? "submission" : "submissions")"
        guard let term = course.termLabel, !term.isEmpty else { return submissions }
        return "\(term) · \(submissions)"
    }

    var body: some HTML {
        tr {
            td(.class("item-tile-cell")) {
                span(.class("item-tile"), .data("kind", value: "notebook")) { Icon("i-layers") }
            }
            td(.class("item-main")) {
                div(.class("item-title")) {
                    a(.href("/admin/courses/\(course.id)")) { "\(course.code) — \(course.name)" }
                }
                div(.class("item-details")) { detailsText }
            }
            td(.class("item-status item-grade")) {
                strong { String(course.enrollmentCount) }
                div(.class("item-details")) { "students" }
            }
            td(.class("item-actions-td")) {
                div(.class("assignment-actions-cell")) {
                    a(
                        .class("btn action-btn action-btn-icon"), .href("/admin/courses/\(course.id)#clone-course"),
                        .title("Clone course"), .ariaLabel("Clone course")
                    ) {
                        Icon("i-copy-plus")
                    }
                    rowMenu
                }
            }
        }
    }

    private var rowMenu: some HTML {
        RowMenu(for: course.code) {
            a(.class("row-menu-item"), .href("/admin/courses/\(course.id)/export"), .role("menuitem")) {
                Icon("i-download")
                "Export course bundle"
            }
            form(
                .method(.post), .action("/admin/courses/\(course.id)/archive"),
                .data(
                    "confirm",
                    value:
                        "Archive \(course.code)? \(course.enrollmentCount) \(course.enrollmentCount == 1 ? "student loses" : "students lose") access immediately. Submissions, grades and audit records are kept, and Unarchive on the course page puts it back."
                )
            ) {
                CSRFField(token: csrfToken)
                button(.class("row-menu-item row-menu-item--danger"), .type(.submit), .role("menuitem")) {
                    Icon("i-archive")
                    "Archive course"
                }
            }
        }
    }
}

/// The word budget of the Database card's "Previously" note: a note under a
/// card reads at a glance.
let adminDatabasePreviousNoteWordCap = 20

/// The database configuration (`DatabaseProfileSnapshot`): what the server is
/// connected to now, and since when. A read that failed shows "unavailable".
struct AdminDatabaseSection: HTML {
    let database: DatabaseProfileSnapshot

    var body: some HTML {
        section(.class("page-section")) {
            h2 { "Database" }
            div(.class("card section-gap")) {
                dl(.class("detail-grid detail-grid--cells")) {
                    DatabaseFact(label: "PostgreSQL", value: database.serverVersion, varies: true)
                    DatabaseFact(label: "Data checksums", value: database.dataChecksums.map { $0 ? "on" : "off" })
                    DatabaseFact(label: "Size", value: database.sizeBytes.map(humanReadableBytes), varies: true)
                    DatabaseFact(label: "Max connections", value: database.maxConnections.map(String.init))
                    DatabaseFact(
                        label: "pg_stat_statements",
                        value: database.statStatementsLoaded.map { $0 ? "loaded" : "not loaded" })
                    DatabaseFact(label: "Encoding", value: database.serverEncoding)
                    DatabaseFact(label: "Collation", value: collationText)
                    DatabaseFact(label: "MCP pool", value: mcpPoolText)
                    div {
                        dt { "Since" }
                        dd {
                            if let since = database.since {
                                let iso = iso8601String(since)
                                span(.class("js-relative-time"), .data("iso", value: iso)) {
                                    waterlooDateTimeText(since)
                                }
                            } else {
                                span(.class("text-muted")) { "unavailable" }
                            }
                        }
                    }
                }
                if !database.previousChanges.isEmpty {
                    p(.class("section-note")) { Self.previousText(database.previousChanges) }
                }
            }
        }
    }

    private var mcpPoolText: String? {
        switch database.mcpPool {
        case .shared: return "Shared"
        case .separateRole: return "Separate role"
        case .sameRole: return "Same role"
        case .unavailable: return nil
        }
    }

    /// The effective locale and its provider: "en (icu)".
    private var collationText: String? {
        guard let collation = database.collation else { return nil }
        return database.localeProvider.map { "\(collation) (\($0))" } ?? collation
    }

    /// How many changes the "Previously" note names before "+N more".
    static let previousNoteChangeCap = 3

    /// "Previously PostgreSQL 16.4, max connections 100, data checksums off,
    /// +2 more." Within `adminDatabasePreviousNoteWordCap` words for
    /// configuration values of ordinary length.
    static func previousText(_ changes: [DatabaseFingerprint.Change]) -> String {
        var parts = changes.prefix(previousNoteChangeCap).map { "\($0.labelInSentence) \($0.old)" }
        if changes.count > previousNoteChangeCap {
            parts.append("+\(changes.count - previousNoteChangeCap) more")
        }
        return "Previously " + parts.joined(separator: ", ") + "."
    }
}

/// One cell of the database facts grid; nil reads "unavailable".
private struct DatabaseFact: HTML {
    let label: String
    let value: String?
    /// A value that differs between two runs of the same fixture (the size,
    /// the image's version): `data-database-varies` lets the visual
    /// regression capture freeze its text.
    var varies = false

    var body: some HTML {
        div {
            dt { label }
            dd {
                if let value, varies {
                    span(.data("database-varies", value: "")) { value }
                } else if let value {
                    value
                } else {
                    span(.class("text-muted")) { "unavailable" }
                }
            }
        }
    }
}
