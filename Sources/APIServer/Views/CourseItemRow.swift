// APIServer/Views/CourseItemRow.swift
//
// One row of the instructor Overview item list (`AssignmentsPage`): a graded
// assignment, an unpublished setup, a piece of ungraded material, or a
// heading. Every row is a tile, a name with one details line, a state track,
// a submitted count and an actions track; the drag handle sits in its own
// leading cell.
//
// The sections table and the ungrouped table render the same row. They were
// two copies once, and the copies drifted: the ungrouped one lost the retest
// action and the copy-student-link action, so an assignment outside a section
// rendered without them. Keep one row.

import Core
import Elementary

struct CourseItemRow: HTML {
    let item: InstructorSectionItem
    /// The course's enrolled students, for the "X / Y submitted" count.
    let enrolledStudentCount: Int
    let csrfToken: String
    /// The instructor-only controls the viewer gets. Material rows need none.
    let controls: DashboardControls
    /// The assignments a material's edit form offers under "Show on".
    var attachTargets: [AssignmentAttachTarget] = []

    var body: some HTML {
        if item.isContent, let content = item.content {
            CourseContentItemRow(content: content, csrfToken: csrfToken, attachTargets: attachTargets)
        } else if let row = item.row {
            CourseAssignmentItemRow(
                row: row, enrolledStudentCount: enrolledStudentCount, csrfToken: csrfToken, controls: controls,
                attachTargets: attachTargets)
        }
    }
}

/// A piece of ungraded material, or a heading.
private struct CourseContentItemRow: HTML {
    let content: ContentItemRow
    let csrfToken: String
    let attachTargets: [AssignmentAttachTarget]

    var body: some HTML {
        tr(.data("content-item-id", value: content.id)) {
            td(.class("section-items-handle")) { span(.class("suite-drag-handle"), .ariaHidden) { "⋮⋮" } }
            if content.isHeading {
                td(.custom(name: "colspan", value: "4")) {
                    strong { content.title }
                    if let description = content.itemDescription {
                        " "
                        span(.class("text-muted")) { description }
                    }
                }
            } else {
                td(.class("item-tile-cell")) {
                    span(.class("item-tile"), .data("kind", value: content.kind)) {
                        SVG.svg(.class("icon"), .ariaHidden) { SVG.use(.href(content.iconHref)) {} }
                    }
                }
                td(.class("item-main")) {
                    div(.class(content.isPublished ? "item-title" : "item-title text-muted")) { content.title }
                    div(.class("item-details")) {
                        span(.class("content-item-kind"), .data("kind", value: content.kind)) { content.kindLabel }
                        if !content.detailsText.isEmpty { " · \(content.detailsText)" }
                    }
                }
                td(.class("item-status")) { visibilityForm }
                td(.class("col-hide-phone")) {}
            }
            td(.class("item-actions-td")) {
                div(.class("assignment-actions-cell")) {
                    for action in content.actions {
                        a(
                            .class("btn action-btn action-btn-icon"), .href(action.href), .title(action.label),
                            .ariaLabel(action.label)
                        ) {
                            SVG.svg(.class("icon"), .ariaHidden) { SVG.use(.href(action.iconHref)) {} }
                        }
                        .attributes(.target(.blank), .rel("noopener noreferrer"), when: action.opensNewTab)
                    }
                    ContentItemEditPopover(content: content, csrfToken: csrfToken, attachTargets: attachTargets)
                    RowMenu(for: content.title) {
                        if let lectureEditURL = content.lectureEditURL {
                            a(.class("row-menu-item"), .href(lectureEditURL), .role("menuitem")) {
                                Icon("i-pencil")
                                "Edit notebook"
                            }
                        }
                        form(
                            .method(.post), .action("/instructor/content-items/\(content.id)/delete"),
                            .data("confirm", value: "Delete this material?")
                        ) {
                            CSRFField(token: csrfToken)
                            button(
                                .class("row-menu-item row-menu-item--danger"), .type(.submit), .role("menuitem")
                            ) {
                                Icon("i-trash")
                                "Delete material"
                            }
                        }
                    }
                }
            }
        }
        .attributes(.class("section-items-heading"), when: content.isHeading)
    }

    private var visibilityForm: some HTML {
        form(
            .method(.post), .action("/instructor/content-items/\(content.id)/visibility"), .class("status-form")
        ) {
            CSRFField(token: csrfToken)
            label(.class("visually-hidden"), .for("visibility-\(content.id)")) { "Visibility of \(content.title)" }
            span(.class("state-select"), .data("state", value: content.isPublished ? "visible" : "hidden")) {
                select(
                    .id("visibility-\(content.id)"), .class("form-input"), .name("isPublished"),
                    .dataFlag("ck-submit-on-change")
                ) {
                    option(.value("true")) { "Visible" }.attributes(.selected, when: content.isPublished)
                    option(.value("false")) { "Hidden" }.attributes(.selected, when: !content.isPublished)
                }
            }
        }
    }
}

/// A material's pencil button and edit form: on its own row, and on the
/// assignment row it is attached to.
private struct ContentItemEditPopover: HTML {
    let content: ContentItemRow
    let csrfToken: String
    let attachTargets: [AssignmentAttachTarget]
    /// On an assignment's row the button shows the material's kind icon, so
    /// it is not a second pencil beside the assignment's own.
    var showsKindIcon = false

    private static let kinds: [(value: String, label: String)] = [
        ("link", "Link"), ("notebook", "Notebook"), ("document", "Document"), ("slides", "Slides"),
        ("outline", "Outline"), ("heading", "Heading"),
    ]

    var body: some HTML {
        details(.class("ext-details popup-anchor")) {
            summary(
                .class("btn action-btn action-btn-icon ext-summary"),
                .title(showsKindIcon ? "Edit \(content.title)" : "Edit"), .ariaLabel("Edit \(content.title)")
            ) {
                if showsKindIcon {
                    SVG.svg(.class("icon"), .ariaHidden) { SVG.use(.href(content.iconHref)) {} }
                } else {
                    Icon("i-pencil")
                }
            }
            div(.class("popover-panel")) {
                form(
                    .method(.post), .action("/instructor/content-items/\(content.id)/edit"),
                    .enctype(.multipartFormData), .class("form popup-form")
                ) {
                    CSRFField(token: csrfToken)
                    label(.class("form-label")) {
                        "Title"
                        input(
                            .class("form-input editor-input"), .type(.text), .name("title"), .value(content.title),
                            .required)
                    }
                    label(.class("form-label")) {
                        "Type"
                        select(.class("form-input editor-input"), .name("kind")) {
                            for kind in Self.kinds {
                                option(.value(kind.value)) { kind.label }
                                    .attributes(.selected, when: content.kind == kind.value)
                            }
                        }
                    }
                    if !content.isHeading {
                        showOnField
                    }
                    div(.class("content-item-link-fields")) {
                        for link in content.links {
                            LinkPairFields(label: link.label, url: link.url)
                        }
                        LinkPairFields(label: nil, url: nil)
                    }
                    label(.class("form-label")) {
                        "Description"
                        input(
                            .class("form-input editor-input"), .type(.text), .name("description"),
                            .value(content.itemDescription ?? ""))
                    }
                    label(.class("form-label")) {
                        "Updated label"
                        input(
                            .class("form-input editor-input"), .type(.text), .name("updatedLabel"),
                            .value(content.updatedLabel ?? ""), .placeholder("e.g. 2026-05-11"))
                    }
                    label(.class("form-label")) {
                        "Visibility"
                        select(.class("form-input editor-input"), .name("isPublished")) {
                            option(.value("true")) { "Published" }.attributes(.selected, when: content.isPublished)
                            option(.value("false")) { "Hidden" }.attributes(.selected, when: !content.isPublished)
                        }
                    }
                    label(.class("form-label")) {
                        "Add files"
                        input(
                            .class("form-input editor-input"), .type(.file), .name("attachmentFiles[]"), .multiple)
                    }
                    button(.class("btn btn-primary btn-compact"), .type(.submit)) { "Save changes" }
                }
                if !content.attachments.isEmpty {
                    div(.class("content-item-attachment-list")) {
                        for attachment in content.attachments {
                            AttachmentRow(attachment: attachment, contentID: content.id, csrfToken: csrfToken)
                        }
                    }
                }
            }
        }
    }

    /// Where the material shows: a row of its own, or on an assignment's row
    /// beside the assignment's own actions, once the assignment opens.
    private var showOnField: some HTML {
        label(.class("form-label")) {
            "Show on"
            select(.class("form-input editor-input"), .name("assignmentID")) {
                option(.value("")) { "Its own row" }
                    .attributes(.selected, when: content.attachedAssignmentPublicID == nil)
                for target in attachTargets {
                    option(.value(target.publicID)) { target.title }
                        .attributes(.selected, when: content.attachedAssignmentPublicID == target.publicID)
                }
            }
            span(.class("field-note field-note--muted")) {
                "On an assignment, students see it once they can work on the assignment."
            }
        }
    }
}

/// A material attached to an assignment, as one details line inside the
/// assignment's row: its kind, its title and when students see it. Its edit
/// form (where "Show on" detaches it) is in the row's actions.
private struct AttachedMaterialLine: HTML {
    let material: ContentItemRow

    var body: some HTML {
        div(.class("item-details"), .data("attached-content-item-id", value: material.id)) {
            span(.class("content-item-kind"), .data("kind", value: material.kind)) { material.kindLabel }
            " · \(material.title) · "
            if material.isPublished {
                "Visible when open"
            } else {
                span(.class("text-muted")) { "Hidden" }
            }
        }
    }
}

/// One label and URL pair of a material's edit form. The trailing blank pair
/// carries no value.
private struct LinkPairFields: HTML {
    let label: String?
    let url: String?

    var body: some HTML {
        span(.class("content-item-link-pair")) {
            if let label, let url {
                input(
                    .class("form-input editor-input"), .type(.text), .name("linkLabels[]"), .value(label),
                    .placeholder("Label"))
                input(
                    .class("form-input editor-input"), .type(.text), .name("linkURLs[]"), .value(url),
                    .placeholder("https://…"))
            } else {
                input(.class("form-input editor-input"), .type(.text), .name("linkLabels[]"), .placeholder("Label"))
                input(.class("form-input editor-input"), .type(.text), .name("linkURLs[]"), .placeholder("https://…"))
            }
        }
    }
}

/// One hosted file on a material, with its Remove form.
private struct AttachmentRow: HTML {
    let attachment: ContentAttachmentView
    let contentID: String
    let csrfToken: String

    var body: some HTML {
        div(.class("content-item-attachment")) {
            a(.href(attachment.downloadURL)) { attachment.displayName }
            " "
            span(.class("text-muted content-item-attachment-size")) { attachment.sizeLabel }
            form(
                .method(.post), .action("/instructor/content-items/\(contentID)/attachments/\(attachment.id)/delete"),
                .data("confirm", value: "Remove this file?")
            ) {
                CSRFField(token: csrfToken)
                button(.class("btn action-btn action-danger"), .type(.submit)) { "Remove" }
            }
        }
    }
}

/// A graded assignment, or an unpublished setup (no assignment ID).
private struct CourseAssignmentItemRow: HTML {
    let row: AssignmentRow
    let enrolledStudentCount: Int
    let csrfToken: String
    let controls: DashboardControls
    let attachTargets: [AssignmentAttachTarget]

    private var statusClass: String {
        switch row.status {
        case "open": "status-open"
        case "preview": "status-preview"
        case "closed": "status-closed"
        default: ""
        }
    }

    var body: some HTML {
        tr(.class(statusClass)) {
            td(.class("section-items-handle")) {
                if row.assignmentID != nil {
                    span(.class("suite-drag-handle"), .ariaHidden) { "⋮⋮" }
                }
            }
            td(.class("item-tile-cell")) {
                if row.assignmentID != nil {
                    AssignmentTypeTile(type: row.assignmentType)
                } else {
                    span(.class("item-tile")) { Icon("i-file-dashed") }
                }
            }
            td(.class("item-main")) { mainCell }
            td(.class("item-status")) { statusCell }
            td(.class("col-hide-phone nowrap")) {
                if row.assignmentID != nil {
                    let submitted = row.submittedStudentCount.map(String.init) ?? ""
                    span(
                        .title(
                            "\(submitted) / \(enrolledStudentCount) \(enrolledStudentCount == 1 ? "student" : "students") submitted"
                        )
                    ) {
                        "\(submitted) / \(enrolledStudentCount)"
                    }
                    div(.class("item-details")) { "submitted" }
                }
            }
            td(.class("item-actions-td")) {
                if row.status == "unpublished" {
                    unpublishedActions
                } else {
                    // Every published status (open, closed, staff-only preview)
                    // gets the same actions: copy link and edit up front, the
                    // rest in the row menu.
                    publishedActions
                }
            }
        }
        .attributes(.data("assignment-id", value: row.assignmentID ?? ""), when: row.assignmentID != nil)
    }

    @HTMLBuilder private var mainCell: some HTML {
        if let assignmentID = row.assignmentID {
            div(.class("item-title")) { a(.href("/instructor/\(assignmentID)/submissions")) { row.title ?? "" } }
            div(.class("item-details")) {
                if let dueAt = row.dueAt { "Due \(dueAt)" } else { "No due date" }
                if row.variantState != "none" {
                    " · "
                    let note = "Reference solution graded on synthetic per-student seeds"
                    if row.variantState == "failed" {
                        span(.class("tier tier-danger"), .title(note)) { row.variantSummaryText }
                    } else {
                        span(.title(note)) { row.variantSummaryText }
                    }
                }
                if row.variantState == "failed" {
                    " · Students on those variants fail too"
                    if let failedID = row.failedVariantSubmissionID {
                        " · "
                        a(.href("/submissions/\(failedID)")) { "View variant" }
                    }
                }
                switch row.validationStatus {
                case "failed":
                    if let submissionID = row.validationSubmissionID {
                        " · "
                        a(.href("/submissions/\(submissionID)")) { "View results" }
                    }
                case "pending":
                    if let submissionID = row.validationSubmissionID {
                        " · "
                        a(.href("/submissions/\(submissionID)")) { "Track status" }
                    }
                case "no-runner":
                    " · Ask an admin for a compatible runner, then re-save."
                default:
                    ""
                }
            }
            for material in row.attachedMaterials {
                AttachedMaterialLine(material: material)
            }
        } else {
            div(.class("item-title text-muted")) { em { "Unpublished" } }
            div(.class("item-details")) {
                "Uploaded \(row.createdAt) · \(row.suiteCount) \(row.suiteCount == 1 ? "test" : "tests")"
            }
        }
    }

    @HTMLBuilder private var statusCell: some HTML {
        if let assignmentID = row.assignmentID {
            switch row.validationStatus {
            case "passed" where !controls.assignmentLifecycle:
                span(.class("tier \(statusTierClass)")) { Self.statusLabel(row.status) }
            case "passed":
                form(.method(.post), .action("/instructor/\(assignmentID)/status"), .class("status-form")) {
                    CSRFField(token: csrfToken)
                    label(.class("visually-hidden"), .for("status-\(assignmentID)")) {
                        "Status for \(row.title ?? "")"
                    }
                    span(.class("state-select"), .data("state", value: row.status)) {
                        select(
                            .id("status-\(assignmentID)"), .class("form-input"), .name("status"),
                            .dataFlag("ck-submit-on-change")
                        ) {
                            for status in ["open", "preview", "closed"] {
                                option(.value(status)) { Self.statusLabel(status) }
                                    .attributes(.selected, when: row.status == status)
                            }
                        }
                    }
                }
            case "failed":
                span(.class("tier tier-danger")) { "Validation failed" }
            case "pending":
                span(.class("tier tier-preview")) { "Validating…" }
            case "no-runner":
                span(
                    .class("tier tier-danger"),
                    .title("No runner could grade this when it was last saved, so validation did not run.")
                ) { "No runner" }
            default:
                span(.class("tier tier-closed")) { AssignmentVisibility.closed.displayLabel }
            }
        } else {
            span(.class("tier tier-unpublished")) { "unpublished" }
        }
    }

    /// The read-only status, for a viewer who may not change it.
    private var statusTierClass: String {
        switch row.status {
        case "open": "tier-open"
        case "preview": "tier-preview"
        default: "tier-closed"
        }
    }

    /// The words for a published status, in the select and in the read-only
    /// label.
    private static func statusLabel(_ status: String) -> String {
        (AssignmentVisibility(rawValue: status) ?? .closed).displayLabel
    }

    private var unpublishedActions: some HTML {
        div(.class("assignment-actions-cell")) {
            if controls.createAssignment {
                publishDetails
            } else {
                span(.class("text-muted")) { "An instructor publishes it." }
            }
            if controls.assignmentLifecycle {
                RowMenu(for: "unpublished setup \(row.setupID)") {
                    form(
                        .method(.post), .action("/instructor/setup/\(row.setupID)/delete"),
                        .data("confirm", value: "Delete this unpublished setup? This cannot be undone.")
                    ) {
                        CSRFField(token: csrfToken)
                        button(
                            .class("row-menu-item row-menu-item--danger"), .type(.submit), .role("menuitem")
                        ) {
                            Icon("i-trash")
                            "Delete setup"
                        }
                    }
                }
            }
        }
    }

    private var publishDetails: some HTML {
        details(.class("publish-details")) {
            summary(.class("btn action-btn summary-btn")) { "Publish…" }
            form(.class("publish-form"), .method(.post), .action("/instructor")) {
                input(.type(.hidden), .name("testSetupID"), .value(row.setupID))
                label(.class("form-label publish-label")) {
                    "Title"
                    input(
                        .class("form-input editor-input"), .type(.text), .name("title"),
                        .placeholder("e.g. Lab 1 — Warmup"), .required)
                }
                label(.class("form-label publish-label")) {
                    "Due date (optional)"
                    input(
                        .class("form-input js-publish-due-date editor-input"), .type(.datetimeLocal),
                        .name("dueAt"))
                }
                TimeZoneNote()
                // Shown by Public/assignments.js when the date lands on a UW date.
                div(.class("publish-uw-warning card-meta"), .custom(name: "style", value: "display:none")) {}
                button(.class("btn btn-primary btn-compact"), .type(.submit)) { "Create draft" }
            }
        }
    }

    private var publishedActions: some HTML {
        let assignmentID = row.assignmentID ?? ""
        return div(.class("assignment-actions-cell")) {
            button(
                .class("btn action-btn action-btn-icon"), .type(.button), .title("Copy student link"),
                .ariaLabel("Copy student link"), .data("copy-url", value: row.vanityURL ?? "")
            ) { Icon("i-copy") }
            a(
                .class("btn action-btn action-btn-icon"), .href("/instructor/\(assignmentID)/workbench"),
                .title("Edit assignment"), .ariaLabel("Edit assignment")
            ) { Icon("i-pencil") }
            for material in row.attachedMaterials {
                ContentItemEditPopover(
                    content: material, csrfToken: csrfToken, attachTargets: attachTargets, showsKindIcon: true)
            }
            RowMenu(for: row.title ?? "") {
                if let leaderboardURL = row.leaderboardURL {
                    a(.class("row-menu-item"), .href(leaderboardURL), .role("menuitem")) {
                        Icon("i-podium")
                        "Leaderboard"
                    }
                }
                if controls.createAssignment {
                    menuForm(
                        action: "/instructor/\(assignmentID)/clone",
                        confirm:
                            "Duplicate this assignment? A closed, unvalidated copy will be created for you to edit.",
                        icon: "i-copy-plus", label: "Duplicate", danger: false)
                }
                menuForm(
                    action: "/instructor/\(assignmentID)/retest",
                    confirm:
                        "Retest every submission for this assignment? The worker will re-grade each one against the current test suite.",
                    icon: "i-refresh", label: "Retest all submissions", danger: false)
                if controls.assignmentLifecycle {
                    menuForm(
                        action: "/instructor/\(assignmentID)/delete",
                        confirm: "Delete this assignment? Students will no longer see it.",
                        icon: "i-trash", label: "Delete assignment", danger: true)
                }
            }
        }
    }

    private func menuForm(action: String, confirm: String, icon: String, label: String, danger: Bool) -> some HTML {
        form(.method(.post), .action(action), .data("confirm", value: confirm)) {
            CSRFField(token: csrfToken)
            button(
                .class(danger ? "row-menu-item row-menu-item--danger" : "row-menu-item"), .type(.submit),
                .role("menuitem")
            ) {
                Icon(icon)
                label
            }
        }
    }
}
