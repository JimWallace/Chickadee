// APIServer/Views/Pages/InstructorGroupsPage.swift
//
// GET /instructor/groups: the Groups tab (docs/lab-groups.md, slice 1). The
// active course's group set, its groups with their student counts, and the
// forms that make a set, add or remove a group, and import a CSV file. A
// student moves between groups on the Students tab. A course linked to LEARN
// can read its groups from LEARN instead (slice 6b): the source picker offers
// the Sections and each LEARN group category, and a synced set shows where
// its groups come from, "Stop syncing", "Change source" and "Sync now".
// Each group's count opens the list of its students, with the pending
// students whom LEARN puts there ("Pending students"). Each lab shows when it
// meets, read from UW's Schedule of Classes by "Fetch lab times" ("Lab
// times"); never where.

import Elementary

struct InstructorGroupsPage: HTML {
    let page: PageRequestContext
    var flash = FlashMessages()
    let hasActiveCourse: Bool
    let courseCode: String
    /// An instructor of a course that is not archived.
    let canEdit: Bool
    /// Why the viewer cannot edit, or nil when they can.
    let readOnlyNote: String?
    /// The course's group set, or nil before one is made.
    let groupSet: GroupSetPanel?
    /// The course can read its groups from LEARN: it is linked to an org unit.
    var learnLinked = false
    /// The LEARN sources to choose from, read when the instructor pressed
    /// "Read from LEARN"; nil otherwise.
    var learnChoices: LearnSourceChoices?
    /// The lab rosters show each member's student number: an instructor or
    /// an admin. A TA reads the rosters without them.
    var showsStudentNumbers = false
    /// Course staff of a course that is not archived may read the lab times.
    var canFetchLabTimes = false

    var body: some HTML {
        BaseLayout(title: "Groups", page: page, flash: flash) {
            InstructorTabs(active: .groups)
            if let learnChoices, canEdit {
                LearnSourcePicker(csrfToken: page.csrfToken, choices: learnChoices)
            }
            if !hasActiveCourse {
                section(.class("page-section")) {
                    p(.class("empty")) { "Select a course to manage its groups." }
                }
            } else if let groupSet {
                GroupSetSection(
                    csrfToken: page.csrfToken, panel: groupSet, canEdit: canEdit && groupSet.isManual,
                    canChangeSource: canEdit, learnLinked: learnLinked,
                    readOnlyNote: groupSet.isManual ? readOnlyNote : nil, showsStudentNumbers: showsStudentNumbers,
                    canFetchLabTimes: canFetchLabTimes)
            } else {
                NoGroupSetSection(
                    csrfToken: page.csrfToken, courseCode: courseCode, canEdit: canEdit, learnLinked: learnLinked,
                    readOnlyNote: readOnlyNote)
            }
        }
    }

}

/// Where a synced set's groups come from, and when Chickadee last read them.
private struct LearnSourceNote: HTML {
    let panel: GroupSetPanel

    var body: some HTML {
        p(.class("section-note")) {
            switch panel.source {
            case .learnSections: "Read from the LEARN Sections of this course"
            case .learnGroups: "Read from a LEARN group category"
            case .manual, nil: "Read from LEARN"
            }
            if let text = panel.lastSyncedText {
                ", last "
                if let iso = panel.lastSyncedISO {
                    span(.class("js-relative-time"), .data("iso", value: iso)) { text }
                } else {
                    text
                }
                "."
            } else {
                ", not read yet."
            }
        }
    }
}

/// Where the lab times come from, when they were last read or why the last
/// read failed, and "Fetch lab times" for course staff (docs/lab-groups.md,
/// "Lab times").
private struct LabTimesNote: HTML {
    let csrfToken: String
    let panel: GroupSetPanel
    let canFetch: Bool

    var body: some HTML {
        if let error = panel.labTimesError {
            p(.class("section-note text-error")) { error }
        }
        div(.class("toolbar")) {
            p(.class("section-note")) {
                if let text = panel.labTimesFetchedText {
                    "Lab times from UW's Schedule of Classes, last read "
                    if let iso = panel.labTimesFetchedISO {
                        span(.class("js-relative-time"), .data("iso", value: iso)) { text }
                    } else {
                        text
                    }
                    "."
                } else {
                    "Lab times have not been read from UW's Schedule of Classes."
                }
            }
            if canFetch {
                form(.method(.post), .action("/instructor/groups/lab-times"), .class("inline-form")) {
                    CSRFField(token: csrfToken)
                    button(.class("btn action-btn"), .type(.submit)) { "Fetch lab times" }
                }
            }
        }
    }
}

/// The tab before the course has a group set: what a set is, and the form
/// that makes one.
private struct NoGroupSetSection: HTML {
    let csrfToken: String
    let courseCode: String
    let canEdit: Bool
    let learnLinked: Bool
    let readOnlyNote: String?

    var body: some HTML {
        section(.class("page-section")) {
            div(.class("page-titlebar")) { h2 { "Groups" } }
            p(.class("section-intro")) {
                "Lab groups divide the students of \(courseCode) into the sections that meet together."
            }
            if canEdit {
                form(.method(.post), .action("/instructor/groups/sets"), .class("form-stack")) {
                    CSRFField(token: csrfToken)
                    label(.class("form-label")) {
                        "Name"
                        input(
                            .class("form-input"), .type(.text), .name("name"), .value("Lab sections"), .required,
                            .maxlength(CourseGroupStore.nameLimit))
                    }
                    div(.class("toolbar")) {
                        button(.class("btn btn-primary"), .type(.submit)) { "Create groups" }
                    }
                }
                if learnLinked { ReadFromLearnButton() }
            } else {
                p(.class("empty")) { "No groups yet." }
                if let readOnlyNote { p(.class("section-note")) { readOnlyNote } }
            }
        }
    }
}

/// The course's group set: its groups, and the add and import panels.
private struct GroupSetSection: HTML {
    let csrfToken: String
    let panel: GroupSetPanel
    /// The viewer may edit the groups: an instructor, and a manual set.
    let canEdit: Bool
    /// The viewer may change where the groups come from: an instructor.
    let canChangeSource: Bool
    let learnLinked: Bool
    let readOnlyNote: String?
    let showsStudentNumbers: Bool
    let canFetchLabTimes: Bool

    var body: some HTML {
        section(.class("page-section")) {
            div(.class("page-titlebar")) {
                h2 {
                    "\(panel.name) "
                    span(.class("text-muted")) {
                        "\(panel.studentCount) \(panel.studentCount == 1 ? "student" : "students") · \(panel.ungroupedCount) in no group"
                        if panel.pendingPlacedCount > 0 { " · \(panel.pendingPlacedCount) pending" }
                    }
                }
                if canEdit {
                    div(.class("assignment-actions-cell")) {
                        if learnLinked { ReadFromLearnButton() }
                        GroupAddMenu()
                    }
                }
                if !panel.isManual && canChangeSource {
                    LearnSyncActions(csrfToken: csrfToken, learnLinked: learnLinked)
                }
            }
            if !panel.isManual { LearnSourceNote(panel: panel) }
            if !panel.groups.isEmpty { LabTimesNote(csrfToken: csrfToken, panel: panel, canFetch: canFetchLabTimes) }
            if let readOnlyNote { p(.class("section-note")) { readOnlyNote } }
            if canEdit {
                addPanel
                importPanel
            }
            if panel.groups.isEmpty {
                p(.class("empty")) { "No groups yet." }
                if canEdit { p(.class("section-note")) { "Add a group, or import a CSV file." } }
            } else {
                GroupRowsTable(
                    csrfToken: csrfToken, groups: panel.groups, canEdit: canEdit,
                    showsStudentNumbers: showsStudentNumbers)
            }
            if canEdit {
                p(.class("section-note")) {
                    "Move one student on the "
                    a(.href("/instructor/students")) { "Students" }
                    " tab."
                }
            }
        }
    }

    private var addPanel: some HTML {
        div(.class("add-panel card"), .id("group-add-panel")) {
            form(.method(.post), .action("/instructor/groups/add"), .class("form-stack")) {
                CSRFField(token: csrfToken)
                input(.type(.hidden), .name("setID"), .value(panel.id))
                label(.class("form-label")) {
                    "Name"
                    input(
                        .class("form-input"), .type(.text), .name("name"), .required,
                        .maxlength(CourseGroupStore.nameLimit), .placeholder("Lab 103"))
                }
                div(.class("toolbar")) {
                    button(.class("btn btn-primary"), .type(.submit)) { "Add" }
                    button(.class("btn action-btn js-add-cancel"), .type(.button)) { "Cancel" }
                }
            }
        }
    }

    private var importPanel: some HTML {
        div(.class("add-panel card"), .id("group-import-panel")) {
            form(
                .method(.post), .action("/instructor/groups/import"), .enctype(.multipartFormData),
                .class("form-stack"),
                .data("confirm", value: "Replace every student's group with the groups in this file?")
            ) {
                CSRFField(token: csrfToken)
                input(.type(.hidden), .name("setID"), .value(panel.id))
                label(.class("form-label")) {
                    "CSV file"
                    input(.class("form-input"), .type(.file), .name("file"), .accept(".csv"), .required)
                    span(.class("field-note field-note--muted")) {
                        "A username column and a group column, one row per student."
                    }
                }
                div(.class("toolbar")) {
                    button(.class("btn btn-primary"), .type(.submit)) { "Import" }
                    button(.class("btn action-btn js-add-cancel"), .type(.button)) { "Cancel" }
                }
            }
        }
    }
}

/// The one "+ Add" menu: a group by name, or groups from a file. Each item
/// opens its add panel, as on the Students tab.
private struct GroupAddMenu: HTML {
    var body: some HTML {
        details(.class("add-section-details popup-anchor")) {
            summary(.class("btn action-btn summary-btn")) {
                "+ Add "
                Icon("i-chevron-down")
            }
            div(.class("add-section-popup card suite-section-popup row-menu-panel"), .role("menu")) {
                a(
                    .class("row-menu-item"), .href("#group-add-panel"), .role("menuitem"),
                    .data("add-target", value: "group-add-panel")
                ) {
                    span(.class("item-tile"), .data("kind", value: "outline")) { Icon("i-plus") }
                    span {
                        "Add group"
                        br()
                        span(.class("card-meta")) { "One group, by name" }
                    }
                }
                a(
                    .class("row-menu-item"), .href("#group-import-panel"), .role("menuitem"),
                    .data("add-target", value: "group-import-panel")
                ) {
                    span(.class("item-tile"), .data("kind", value: "document")) { Icon("i-upload") }
                    span {
                        "Import CSV"
                        br()
                        span(.class("card-meta")) { "Usernames and groups" }
                    }
                }
            }
        }
    }
}

/// Opens the LEARN source picker. Following the link reads the course's
/// group categories from LEARN; nothing changes until a source is chosen.
private struct ReadFromLearnButton: HTML {
    var title = "Read from LEARN"

    var body: some HTML {
        a(.class("btn action-btn"), .href("/instructor/groups/learn-source")) { title }
    }
}

/// The LEARN sources the groups can come from: the course's Sections, or one
/// of its group categories. A choice of one, so a radio group. It confirms
/// only when it replaces groups that exist.
private struct LearnSourcePicker: HTML {
    let csrfToken: String
    let choices: LearnSourceChoices

    var body: some HTML {
        section(.class("card page-section")) {
            h2 { "Read groups from LEARN" }
            form(.method(.post), .action("/instructor/groups/source"), .class("form-stack")) {
                CSRFField(token: csrfToken)
                fieldset(.class("fieldset-plain")) {
                    legend { "Source" }
                    // Each checkbox row is a flex row, so no space joins the
                    // radio and its text.
                    div(.class("checkbox-list")) {
                        SourceRadio(
                            value: LearnSourceChoices.sectionsValue, text: "LEARN Sections",
                            selected: choices.selectedValue)
                        for category in choices.categories {
                            SourceRadio(
                                value: LearnSourceChoices.value(forCategoryID: category.id),
                                text: "Group category: \(category.name)", selected: choices.selectedValue)
                        }
                    }
                }
                if choices.categories.isEmpty {
                    p(.class("section-note")) { "This LEARN course has no group categories." }
                }
                div(.class("toolbar")) {
                    button(.class("btn btn-primary"), .type(.submit)) { "Use these groups" }
                    a(.class("btn action-btn"), .href("/instructor/groups")) { "Cancel" }
                }
            }
            .attributes(
                .data("confirm", value: "Replace these groups with the groups from LEARN?"),
                when: choices.replacesGroups)
        }
    }
}

/// One LEARN source in the picker's radio group.
private struct SourceRadio: HTML {
    let value: String
    let text: String
    /// The radio value checked when the picker opens.
    let selected: String

    var body: some HTML {
        label(.class("checkbox-row")) {
            input(.type(.radio), .name("source"), .value(value), .required)
                .attributes(.checked, when: value == selected)
            text
        }
    }
}

/// A synced set's actions: stop reading it from LEARN, and read it now while
/// the course is linked to LEARN.
private struct LearnSyncActions: HTML {
    let csrfToken: String
    let learnLinked: Bool

    var body: some HTML {
        div(.class("assignment-actions-cell")) {
            form(
                .method(.post), .action("/instructor/groups/source"), .class("inline-form"),
                .data("confirm", value: "Stop reading these groups from LEARN? You can then edit them here.")
            ) {
                CSRFField(token: csrfToken)
                input(.type(.hidden), .name("source"), .value("manual"))
                button(.class("btn action-btn"), .type(.submit)) { "Stop syncing" }
            }
            if learnLinked {
                ReadFromLearnButton(title: "Change source")
                form(.method(.post), .action("/instructor/groups/sync"), .class("inline-form")) {
                    CSRFField(token: csrfToken)
                    button(.class("btn btn-primary"), .type(.submit)) { "Sync now" }
                }
            }
        }
    }
}

/// One row per group: its name, its student count, and the remove action.
private struct GroupRowsTable: HTML {
    let csrfToken: String
    let groups: [GroupSetPanel.Row]
    let canEdit: Bool
    let showsStudentNumbers: Bool

    var body: some HTML {
        table(.class("results-table section-items section-items--manage")) {
            thead(.class("visually-hidden")) {
                tr {
                    th(.custom(name: "scope", value: "col")) { "Type" }
                    th(.custom(name: "scope", value: "col")) { "Group" }
                    th(.custom(name: "scope", value: "col")) { "Actions" }
                }
            }
            tbody {
                for group in groups {
                    tr {
                        td(.class("item-tile-cell")) {
                            span(.class("item-tile"), .data("kind", value: "outline")) { Icon("i-layers") }
                        }
                        td(.class("item-main")) {
                            div(.class("item-title")) { group.name }
                            if let labTimes = group.labTimes { div(.class("item-details")) { labTimes } }
                            GroupRosterDisclosure(group: group, showsStudentNumbers: showsStudentNumbers)
                        }
                        td(.class("item-actions-td")) {
                            if canEdit { GroupRemoveMenu(csrfToken: csrfToken, group: group) }
                        }
                    }
                }
            }
        }
    }
}

/// A group's count, which opens the list of its students: enrolled members,
/// then pending students, marked as such (docs/lab-groups.md, "Pending
/// students"). Closed by default: staff open one lab at a time.
private struct GroupRosterDisclosure: HTML {
    let group: GroupSetPanel.Row
    let showsStudentNumbers: Bool

    var body: some HTML {
        if group.memberCount + group.pendingCount == 0 {
            div(.class("item-details")) { group.countText }
        } else {
            details {
                summary(.class("disclosure-summary")) {
                    span(.class("accordion-caret"), .ariaHidden) { Icon("i-chevron-right") }
                    group.countText
                    span(.class("visually-hidden")) { " in \(group.name)" }
                }
                if let labDates = group.labDates { div(.class("card-meta")) { "Meets \(labDates)." } }
                GroupRosterTable(group: group, showsStudentNumbers: showsStudentNumbers)
            }
        }
    }
}

/// The students of one group, as the Students tab names them, with the
/// student number for an instructor.
private struct GroupRosterTable: HTML {
    let group: GroupSetPanel.Row
    let showsStudentNumbers: Bool

    var body: some HTML {
        table(.class("results-table")) {
            caption(.class("visually-hidden")) { "Students in \(group.name)" }
            thead {
                tr {
                    th(.custom(name: "scope", value: "col")) { "Name" }
                    th(.custom(name: "scope", value: "col")) { "Username" }
                    if showsStudentNumbers {
                        th(.custom(name: "scope", value: "col"), .class("col-hide-phone")) { "Student number" }
                    }
                }
            }
            tbody {
                for entry in group.roster {
                    tr {
                        td {
                            if entry.isPending {
                                em(.class("text-muted")) { entry.name }
                                " "
                                span(.class("tier tier-preview")) { "Pending" }
                            } else {
                                entry.name
                            }
                        }
                        td { code { entry.username } }
                        if showsStudentNumbers {
                            td(.class("col-hide-phone")) { entry.studentNumber ?? "—" }
                        }
                    }
                }
            }
        }
    }
}

/// A group's row menu, with the one action: remove the group.
private struct GroupRemoveMenu: HTML {
    let csrfToken: String
    let group: GroupSetPanel.Row

    var body: some HTML {
        div(.class("assignment-actions-cell")) {
            RowMenu(for: group.name) {
                form(
                    .method(.post), .action("/instructor/groups/remove"),
                    .data("confirm", value: "Remove \(group.name) and leave its students in no group?")
                ) {
                    CSRFField(token: csrfToken)
                    input(.type(.hidden), .name("groupID"), .value(group.id))
                    button(.class("row-menu-item row-menu-item--danger"), .type(.submit), .role("menuitem")) {
                        Icon("i-trash")
                        "Remove group"
                    }
                }
            }
        }
    }
}
