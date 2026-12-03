// APIServer/Routes/Web/InstructorDashboardRoutes+Groups.swift
//
// The instructor Groups tab: the active course's group set and its groups
// (docs/lab-groups.md, slice 1).
//
//   GET  /instructor/groups             → InstructorGroupsPage
//   POST /instructor/groups/sets        → make the course's group set
//   POST /instructor/groups/add         → add a group to a set
//   POST /instructor/groups/remove      → remove a group
//   POST /instructor/groups/import      → replace a set's memberships from a CSV file
//   POST /instructor/groups/membership  → put one student in a group (the Students tab)
//   POST /instructor/groups/source      → read the groups from LEARN, or stop (slice 6b)
//   POST /instructor/groups/sync        → read them from LEARN now (slice 6b)
//   POST /instructor/groups/lab-times   → read the lab times from UW's Schedule of Classes
//
// No route takes a path parameter. Each write names its set or group in the
// form and is authorized against that row's own course, at the instructor
// floor, in a course that is not archived: group membership is enrollment
// management. The `/instructor` gate admits course staff to read.

import Core
import Elementary
import Fluent
import Foundation
import NIOFoundationCompat
import Vapor

extension InstructorDashboardRoutes {

    private struct CreateSetForm: Content {
        var name: String?
    }

    private struct AddGroupForm: Content {
        var setID: String?
        var name: String?
    }

    private struct RemoveGroupForm: Content {
        var groupID: String?
    }

    private struct ImportForm: Content {
        var setID: String?
        var file: File?
    }

    private struct MembershipForm: Content {
        var setID: String?
        var userID: String?
        /// The group's id, or "" for no group.
        var groupID: String?
    }

    /// The success messages a redirect may name. A code, not text, so a
    /// crafted link cannot put words in the banner.
    enum GroupsNotice: String {
        case setCreated = "set"
        case groupAdded = "added"
        case groupRemoved = "removed"
        case learnSynced = "learn"
        case learnStopped = "manual"
        case labTimesFetched = "times"

        var text: String {
            switch self {
            case .setCreated: "Group set created."
            case .groupAdded: "Group added."
            case .groupRemoved: "Group removed, and its students are in no group."
            case .learnSynced: "The groups were read from LEARN."
            case .learnStopped: "These groups are no longer read from LEARN. You can edit them here."
            case .labTimesFetched: "The lab times were read from UW's Schedule of Classes."
            }
        }
    }

    /// The Groups tab routes, under the `/instructor` group.
    func registerGroupRoutes(on r: any RoutesBuilder) {
        r.get("groups", use: groupsPage)
        r.post("groups", "sets", use: createGroupSet)
        r.post("groups", "add", use: addGroup)
        r.post("groups", "remove", use: removeGroup)
        r.on(.POST, "groups", "import", body: .collect(maxSize: "2mb"), use: importGroups)
        r.post("groups", "membership", use: setGroupMembership)
        r.get("groups", "learn-source", use: learnSourcePage)
        r.post("groups", "source", use: setGroupSource)
        r.post("groups", "sync", use: syncGroupsFromLearn)
        r.post("groups", "lab-times", use: fetchLabTimes)
    }

    // MARK: - Page

    @Sendable
    func groupsPage(req: Request) async throws -> Response {
        let notice = req.query[String.self, at: "notice"].flatMap(GroupsNotice.init(rawValue:))
        return try await renderGroupsPage(req: req, flash: FlashMessages(success: notice?.text))
    }

    /// The Groups tab for the active course, with `flash` above it. Every
    /// write that fails renders through here, so its message is the store's
    /// own sentence and never a query parameter.
    func renderGroupsPage(
        req: Request, flash: FlashMessages, learnChoices: LearnSourceChoices? = nil
    ) async throws -> Response {
        let user = try req.auth.require(APIUser.self)
        let courseState = try await req.resolveActiveCourse(for: user)
        var course: APICourse?
        if let courseID = courseState.activeCourseUUID {
            course = try await APICourse.find(courseID, on: req.db)
        }
        let isArchived = course?.isArchived ?? false
        let isInstructor = user.isAdmin || (courseState.active?.role ?? .student) >= .instructor
        let readOnlyNote: String? =
            if isArchived {
                "This course is archived and is read-only."
            } else if !isInstructor {
                "Only this course's instructors can change its groups."
            } else {
                nil
            }
        var panel: GroupSetPanel?
        if let courseID = course?.id, let set = try await CourseGroupStore.sets(courseID: courseID, on: req.db).first {
            panel = try await Self.groupSetPanel(for: set, courseID: courseID, on: req.db)
        }
        let learnLinked = course.map { Self.learnLinked($0, on: req.application) } ?? false
        let page = try await PageRequestContext.courseAware(req)
        return try await HTMLResponse {
            InstructorGroupsPage(
                page: page, flash: flash, hasActiveCourse: course != nil, courseCode: course?.code ?? "",
                canEdit: readOnlyNote == nil, readOnlyNote: readOnlyNote, groupSet: panel, learnLinked: learnLinked,
                learnChoices: learnChoices, showsStudentNumbers: isInstructor,
                canFetchLabTimes: course != nil && !isArchived)
        }.encodeResponse(for: req)
    }

    /// The set's groups, each with its enrolled students counted and listed,
    /// and its pending students (docs/lab-groups.md, "Pending students").
    static func groupSetPanel(
        for set: APICourseGroupSet, courseID: UUID, on db: any Database
    ) async throws -> GroupSetPanel {
        let setID = try set.requireID()
        let groups = try await CourseGroupStore.groups(inSet: setID, on: db)
        let students = try await CourseRoster.studentIDs(in: courseID, on: db)
        let groupByUser = try await CourseGroupStore.groupIDsByUser(inSet: setID, on: db)
        let pendingByPre = try await CourseGroupStore.pendingGroupIDsByPreEnrollment(inSet: setID, on: db)
        var rosters = try await memberRosters(
            groupByUser: groupByUser.filter { students.contains($0.key) }, on: db)
        if !pendingByPre.isEmpty {
            let preEnrollments = try await APIPreEnrollment.query(on: db)
                .filter(\.$id ~~ Array(pendingByPre.keys))
                .filter(\.$course.$id == courseID)
                .all()
            for row in preEnrollments {
                guard let id = row.id, let groupID = pendingByPre[id] else { continue }
                rosters[groupID, default: []].append(
                    GroupSetPanel.RosterEntry(name: row.username, username: row.username, isPending: true))
            }
        }
        let meetings = try await LabScheduleService.meetings(ofGroups: groups.compactMap(\.id), on: db)
        var memberTotal = 0
        var pendingTotal = 0
        let rows = groups.compactMap { group -> GroupSetPanel.Row? in
            guard let id = group.id else { return nil }
            let roster = (rosters[id] ?? []).sorted(by: rosterOrder)
            let pending = roster.count(where: \.isPending)
            memberTotal += roster.count - pending
            pendingTotal += pending
            return GroupSetPanel.Row(
                id: id.uuidString, name: group.name, memberCount: roster.count - pending, pendingCount: pending,
                roster: roster, labTimes: meetings[id].flatMap(LabMeetingText.summary),
                labDates: meetings[id].flatMap(LabMeetingText.dates))
        }
        return GroupSetPanel(
            id: setID.uuidString, name: set.name, isManual: set.acceptsManualEdits, source: set.source,
            lastSyncedText: set.lastSyncedAt.map(waterlooDateTimeText),
            lastSyncedISO: set.lastSyncedAt.map { iso8601String($0) }, groups: rows,
            studentCount: students.count, ungroupedCount: students.count - memberTotal,
            pendingPlacedCount: pendingTotal,
            labTimesFetchedText: set.scheduleFetchedAt.map(waterlooDateTimeText),
            labTimesFetchedISO: set.scheduleFetchedAt.map { iso8601String($0) }, labTimesError: set.scheduleError)
    }

    /// Each group's enrolled members, read in one query, by group id.
    private static func memberRosters(
        groupByUser: [UUID: UUID], on db: any Database
    ) async throws -> [UUID: [GroupSetPanel.RosterEntry]] {
        guard !groupByUser.isEmpty else { return [:] }
        let users = try await APIUser.query(on: db).filter(\.$id ~~ Array(groupByUser.keys)).all()
        var rosters: [UUID: [GroupSetPanel.RosterEntry]] = [:]
        for user in users {
            guard let id = user.id, let groupID = groupByUser[id] else { continue }
            let number = user.studentID?.trimmingCharacters(in: .whitespacesAndNewlines)
            rosters[groupID, default: []].append(
                GroupSetPanel.RosterEntry(
                    name: user.displayName ?? user.username, username: user.username,
                    studentNumber: number?.isEmpty == false ? number : nil))
        }
        return rosters
    }

    /// Enrolled members before pending students, each by name.
    private static func rosterOrder(_ lhs: GroupSetPanel.RosterEntry, _ rhs: GroupSetPanel.RosterEntry) -> Bool {
        if lhs.isPending != rhs.isPending { return !lhs.isPending }
        return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }

    // MARK: - Writes

    @Sendable
    func createGroupSet(req: Request) async throws -> Response {
        let user = try req.auth.require(APIUser.self)
        let courseID = try await req.requireActiveCourseForWrite(
            user, atLeast: .instructor, action: "managing groups"
        ).requireID()
        // A course has one set (`idx_course_group_sets_course`), so a second
        // is not made. A create that loses a race with another lands on the
        // index and goes to the set that won.
        if try await !CourseGroupStore.sets(courseID: courseID, on: req.db).isEmpty {
            return req.redirect(to: "/instructor/groups")
        }
        let form = try await req.decodeContent(CreateSetForm.self)
        do {
            let set = try await CourseGroupStore.createSet(courseID: courseID, name: form.name ?? "", on: req.db)
            await Self.auditGroups(change: "set_created", title: set.name, courseID: courseID, on: req)
            return req.redirect(to: "/instructor/groups?notice=\(GroupsNotice.setCreated.rawValue)")
        } catch let error as CourseGroupError {
            return try await renderGroupsPage(req: req, flash: FlashMessages(error: error.description))
        } catch  where isInsertConflict(error) {
            return req.redirect(to: "/instructor/groups")
        }
    }

    @Sendable
    func addGroup(req: Request) async throws -> Response {
        let user = try req.auth.require(APIUser.self)
        let form = try await req.decodeContent(AddGroupForm.self)
        let set = try await requireWritableSet(form.setID, user: user, on: req)
        do {
            let group = try await CourseGroupStore.addGroup(named: form.name ?? "", to: set, on: req.db)
            await Self.auditGroups(change: "group_added", title: group.name, courseID: set.courseID, on: req)
            return req.redirect(to: "/instructor/groups?notice=\(GroupsNotice.groupAdded.rawValue)")
        } catch let error as CourseGroupError {
            return try await renderGroupsPage(req: req, flash: FlashMessages(error: error.description))
        }
    }

    @Sendable
    func removeGroup(req: Request) async throws -> Response {
        let user = try req.auth.require(APIUser.self)
        let form = try await req.decodeContent(RemoveGroupForm.self)
        guard let groupID = form.groupID.flatMap(UUID.init(uuidString:)),
            let group = try await APICourseGroup.find(groupID, on: req.db)
        else {
            throw AppError.notFound(resource: "Group")
        }
        let set = try await requireWritableSet(group.setID.uuidString, user: user, on: req)
        do {
            try await CourseGroupStore.removeGroup(group, of: set, on: req.db)
            await Self.auditGroups(change: "group_removed", title: group.name, courseID: set.courseID, on: req)
            return req.redirect(to: "/instructor/groups?notice=\(GroupsNotice.groupRemoved.rawValue)")
        } catch let error as CourseGroupError {
            return try await renderGroupsPage(req: req, flash: FlashMessages(error: error.description))
        }
    }

    @Sendable
    func importGroups(req: Request) async throws -> Response {
        let user = try req.auth.require(APIUser.self)
        let form = try await req.decodeContent(ImportForm.self)
        let set = try await requireWritableSet(form.setID, user: user, on: req)
        guard let file = form.file, file.data.readableBytes > 0 else {
            return try await renderGroupsPage(req: req, flash: FlashMessages(error: "Choose a CSV file to import."))
        }
        do {
            let parsed = try GroupRosterCSV.parse(Data(buffer: file.data))
            let result = try await CourseGroupStore.importRoster(parsed, into: set, on: req.db)
            await Self.auditGroups(
                change: "imported", title: set.name, courseID: set.courseID,
                extra: ["placed": String(result.placed), "unmatched": String(result.unmatched.count)], on: req)
            return try await renderGroupsPage(req: req, flash: Self.importFlash(result))
        } catch let error as CourseGroupError {
            return try await renderGroupsPage(req: req, flash: FlashMessages(error: error.description))
        }
    }

    @Sendable
    func setGroupMembership(req: Request) async throws -> Response {
        let user = try req.auth.require(APIUser.self)
        let form = try await req.decodeContent(MembershipForm.self)
        let set = try await requireWritableSet(form.setID, user: user, on: req)
        guard let userID = form.userID.flatMap(UUID.init(uuidString:)) else {
            throw AppError.invalidParameter(name: "userID", reason: "Invalid user id.")
        }
        let raw = form.groupID ?? ""
        let groupID = raw.isEmpty ? nil : UUID(uuidString: raw)
        guard raw.isEmpty || groupID != nil else {
            throw AppError.invalidParameter(name: "groupID", reason: "Invalid group id.")
        }
        do {
            try await CourseGroupStore.setMembership(userID: userID, groupID: groupID, in: set, on: req.db)
        } catch is CourseGroupError {
            return req.redirect(to: "/instructor/students?groupError=1")
        }
        await Self.auditGroups(
            change: "member_moved", title: set.name, courseID: set.courseID,
            extra: ["subject_user_id": userID.uuidString, "group_id": groupID?.uuidString ?? ""], on: req)
        return req.redirect(to: "/instructor/students")
    }

    /// Fills each student row's group from the course's group set. Returns
    /// false when the course has no set, so the roster shows no Group column.
    static func applyGroupColumn(
        to rows: inout [EnrolledStudentRow], courseID: UUID, on db: any Database
    ) async throws -> Bool {
        guard let set = try await CourseGroupStore.sets(courseID: courseID, on: db).first else { return false }
        let setID = try set.requireID()
        let groups = try await CourseGroupStore.groups(inSet: setID, on: db)
        let groupByUser = try await CourseGroupStore.groupIDsByUser(inSet: setID, on: db)
        let options = groups.compactMap { group in group.id.map { GroupOption(id: $0.uuidString, name: group.name) } }
        let nameByID = Dictionary(groups.compactMap { group in group.id.map { ($0, group.name) } }) { first, _ in first
        }
        // A pending row's group is the LEARN lab the sync recorded; the view
        // marks it pending, and it has no select (docs/lab-groups.md,
        // "Pending students").
        let pendingByPre = try await CourseGroupStore.pendingGroupIDsByPreEnrollment(inSet: setID, on: db)
        for index in rows.indices where rows[index].isPending {
            guard let preID = UUID(uuidString: rows[index].id), let groupID = pendingByPre[preID] else { continue }
            rows[index].groupName = nameByID[groupID]
        }
        for index in rows.indices where !rows[index].isPending && rows[index].role == CourseRole.student.rawValue {
            guard let userID = UUID(uuidString: rows[index].id) else { continue }
            let groupID = groupByUser[userID]
            rows[index].groupName = groupID.flatMap { nameByID[$0] }
            if set.acceptsManualEdits {
                rows[index].groupSelect = GroupSelectCell(
                    userID: rows[index].id, setID: setID.uuidString, personName: rows[index].displayName,
                    groupID: groupID?.uuidString ?? "", options: options)
            }
        }
        return true
    }

    // MARK: - Helpers

    /// The set named by `rawID`, after the caller is authorized to change its
    /// course: an instructor (or admin) of that course, and the course not
    /// archived.
    private func requireWritableSet(
        _ rawID: String?, user: APIUser, on req: Request
    ) async throws
        -> APICourseGroupSet
    {
        guard let setID = rawID.flatMap(UUID.init(uuidString:)),
            let set = try await APICourseGroupSet.find(setID, on: req.db)
        else {
            throw AppError.notFound(resource: "Group set")
        }
        try await requireCourseWriteAccess(caller: user, courseID: set.courseID, atLeast: .instructor, db: req.db)
        return set
    }

    private static func importFlash(_ result: CourseGroupStore.ImportResult) -> FlashMessages {
        var text = result.placed == 1 ? "Placed 1 student." : "Placed \(result.placed) students."
        if !result.groupsCreated.isEmpty {
            text += " Added \(result.groupsCreated.joined(separator: ", "))."
        }
        guard !result.unmatched.isEmpty else { return FlashMessages(success: text) }
        let shown = result.unmatched.prefix(10).joined(separator: ", ")
        let more = result.unmatched.count > 10 ? " and \(result.unmatched.count - 10) more" : ""
        return FlashMessages(
            success: text, notice: "No student of this course has these usernames: \(shown)\(more).")
    }

    static func auditGroups(
        change: String, title: String, courseID: UUID, extra: [String: String] = [:], on req: Request
    ) async {
        var metadata = ["change": change, "title": title, "course_id": courseID.uuidString]
        metadata.merge(extra) { _, new in new }
        await AuditLogger.record(
            action: .enrollmentGroupsChanged, targetType: .course, targetID: courseID.uuidString,
            metadata: metadata, courseID: courseID, on: req)
    }
}
