// APIServer/Services/CourseGroupStore.swift
//
// Every read and write of a course's groups (docs/lab-groups.md, slice 1). The
// Groups tab, the roster's group select, the CSV import and the LEARN group
// sync (slice 6) write through here.
//
// Rules the store keeps:
//
//   * A person is in at most one group of a set. The database enforces it
//     with the unique key (set, user); `setMembership` replaces the row.
//   * Only a manual set is written by hand (`CourseGroupError.setNotEditable`),
//     and only a synced set is written by the LEARN sync (`setNotSynced`).
//   * A removed group keeps its row and loses its members, and its pending
//     placements.
//   * A pending student (a pre-enrolment) is never a member. The LEARN sync
//     records their lab as a pending placement (`CourseGroupStore+Pending`),
//     and their first sign-in turns it into a membership.
//   * A membership names a person enrolled in the set's course when it is
//     written. A membership of a person who later leaves the course stays,
//     and every read that counts members counts enrolled students only.

import Core
import Fluent
import Foundation

enum CourseGroupStore {

    /// The longest set or group name.
    static let nameLimit = 80

    // MARK: - Reads

    /// The course's group sets, oldest first.
    static func sets(courseID: UUID, on db: any Database) async throws -> [APICourseGroupSet] {
        try await APICourseGroupSet.query(on: db)
            .filter(\.$courseID == courseID)
            .all()
            .sorted { ($0.createdAt ?? .distantPast, $0.name) < ($1.createdAt ?? .distantPast, $1.name) }
    }

    /// The set's groups in display order. Removed groups are left out unless
    /// `includingRemoved` is true.
    static func groups(
        inSet setID: UUID, includingRemoved: Bool = false, on db: any Database
    ) async throws -> [APICourseGroup] {
        var query = APICourseGroup.query(on: db).filter(\.$setID == setID)
        if !includingRemoved { query = query.filter(\.$removedAt == nil) }
        return try await query.all().sorted(by: displayOrder)
    }

    /// Each member's group in the set, by user id.
    static func groupIDsByUser(inSet setID: UUID, on db: any Database) async throws -> [UUID: UUID] {
        let rows = try await APICourseGroupMembership.query(on: db).filter(\.$setID == setID).all()
        return Dictionary(rows.map { ($0.userID, $0.groupID) }, uniquingKeysWith: { first, _ in first })
    }

    /// One person's group in the set, or nil when they are in none. The
    /// unique key (set, user) means there is at most one row, so this reads
    /// what `groupIDsByUser(inSet:on:)[userID]` reads, from one row.
    static func groupID(ofUser userID: UUID, inSet setID: UUID, on db: any Database) async throws -> UUID? {
        try await APICourseGroupMembership.query(on: db)
            .filter(\.$setID == setID)
            .filter(\.$userID == userID)
            .first()?.groupID
    }

    // MARK: - Writes

    /// Creates a manual set in `courseID`. A course has one set
    /// (`idx_course_group_sets_course`): a second insert fails as an insert
    /// conflict (`isInsertConflict`).
    static func createSet(courseID: UUID, name: String, on db: any Database) async throws -> APICourseGroupSet {
        let set = APICourseGroupSet(courseID: courseID, name: try validName(name), source: .manual)
        try await set.save(on: db)
        return set
    }

    /// Adds a group at the end of a manual set. A name that an existing group
    /// of the set already has, in any letter case, is refused.
    static func addGroup(
        named name: String, to set: APICourseGroupSet, on db: any Database
    ) async throws
        -> APICourseGroup
    {
        try requireEditable(set)
        let setID = try set.requireID()
        let name = try validName(name)
        let existing = try await groups(inSet: setID, on: db)
        if existing.contains(where: { $0.name.lowercased() == name.lowercased() }) {
            throw CourseGroupError.duplicateGroupName(name)
        }
        let group = APICourseGroup(setID: setID, name: name, sortOrder: nextSortOrder(after: existing))
        try await group.save(on: db)
        return group
    }

    /// Removes a group of a manual set: the row stays, marked removed, and
    /// its members are in no group of the set.
    static func removeGroup(_ group: APICourseGroup, of set: APICourseGroupSet, on db: any Database) async throws {
        try requireEditable(set)
        guard group.setID == set.id else { throw CourseGroupError.groupNotInSet }
        guard group.removedAt == nil else { return }
        let now = Date()
        try await db.transaction { tx in try await markRemoved(group, now: now, on: tx) }
    }

    /// Puts one person in `groupID`, or in no group of the set when it is
    /// nil. The person must be enrolled in the set's course.
    static func setMembership(
        userID: UUID, groupID: UUID?, in set: APICourseGroupSet, on db: any Database
    ) async throws {
        try requireEditable(set)
        let setID = try set.requireID()
        guard try await CourseRoster.enrollment(of: userID, in: set.courseID, on: db) != nil else {
            throw CourseGroupError.notEnrolled
        }
        if let groupID { try await requireActiveGroup(groupID, inSet: setID, on: db) }
        try await db.transaction { tx in
            try await APICourseGroupMembership.query(on: tx)
                .filter(\.$setID == setID)
                .filter(\.$userID == userID)
                .delete()
            if let groupID {
                try await APICourseGroupMembership(setID: setID, groupID: groupID, userID: userID).save(on: tx)
            }
        }
    }

    /// Replaces every membership of the set with `assignments` (user id to
    /// group id). A person absent from `assignments` ends in no group. The
    /// CSV import and the LEARN sweep both call this.
    static func replaceMemberships(
        in set: APICourseGroupSet, assignments: [UUID: UUID], on db: any Database
    ) async throws {
        let setID = try set.requireID()
        let active = Set(try await groups(inSet: setID, on: db).compactMap(\.id))
        guard assignments.values.allSatisfy(active.contains) else { throw CourseGroupError.groupNotInSet }
        let rows = assignments.map { userID, groupID in
            APICourseGroupMembership(setID: setID, groupID: groupID, userID: userID)
        }
        try await db.transaction { tx in
            try await APICourseGroupMembership.query(on: tx).filter(\.$setID == setID).delete()
            // A multi-row INSERT per chunk rather than one round trip per
            // student; a chunk's bind count stays far below Postgres's limit.
            for start in stride(from: 0, to: rows.count, by: membershipInsertChunk) {
                try await Array(rows[start..<min(start + membershipInsertChunk, rows.count)]).create(on: tx)
            }
        }
    }

    /// Rows per INSERT in `replaceMemberships`: five binds each.
    private static let membershipInsertChunk = 1_000

    // MARK: - Import

    /// What an import did, for the message the Groups tab shows.
    struct ImportResult: Equatable, Sendable {
        /// Students placed in a group.
        let placed: Int
        /// The names of the groups the file made.
        let groupsCreated: [String]
        /// Usernames of the file that name no student of the course.
        let unmatched: [String]
    }

    /// Replaces the set's memberships with the students of `parsed`. A group
    /// name the set does not have yet is made. Names match in any letter
    /// case. A username that names no student of the course is reported and
    /// skipped.
    static func importRoster(
        _ parsed: GroupRosterCSV.Parsed, into set: APICourseGroupSet, on db: any Database
    ) async throws -> ImportResult {
        try requireEditable(set)
        let setID = try set.requireID()
        let studentIDs = try await CourseRoster.studentIDs(in: set.courseID, on: db)
        let students = try await APIUser.query(on: db).filter(\.$id ~~ Array(studentIDs)).all()
        let studentIDByUsername = Dictionary(
            students.compactMap { user in user.id.map { (user.username.lowercased(), $0) } },
            uniquingKeysWith: { first, _ in first })
        let unmatched = parsed.usernames.filter { studentIDByUsername[$0] == nil }

        let existing = try await groups(inSet: setID, on: db)
        let newNames = newGroupNames(parsed: parsed, matched: studentIDByUsername, existing: existing)
        return try await db.transaction { tx in
            var inSet = existing
            for name in newNames {
                let group = APICourseGroup(setID: setID, name: name, sortOrder: nextSortOrder(after: inSet))
                try await group.save(on: tx)
                inSet.append(group)
            }
            let groupIDByName = Dictionary(
                inSet.compactMap { group in group.id.map { (group.name.lowercased(), $0) } },
                uniquingKeysWith: { first, _ in first })
            var assignments: [UUID: UUID] = [:]
            for (username, groupName) in parsed.groupByUsername {
                guard let userID = studentIDByUsername[username],
                    let groupID = groupIDByName[groupName.lowercased()]
                else { continue }
                assignments[userID] = groupID
            }
            try await replaceMemberships(in: set, assignments: assignments, on: tx)
            return ImportResult(placed: assignments.count, groupsCreated: newNames, unmatched: unmatched)
        }
    }

    /// The group names the file needs that the set does not have, once each,
    /// in natural order ("Lab 2" before "Lab 10"). Only rows of matched
    /// students count, so a typo row does not make an empty group.
    private static func newGroupNames(
        parsed: GroupRosterCSV.Parsed, matched: [String: UUID], existing: [APICourseGroup]
    ) -> [String] {
        var known = Set(existing.map { $0.name.lowercased() })
        var names: [String] = []
        for username in parsed.usernames {
            guard matched[username] != nil, let name = parsed.groupByUsername[username] else { continue }
            if known.insert(name.lowercased()).inserted { names.append(name) }
        }
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    // MARK: - LEARN sync

    /// Sets where the course's group set reads its groups: made in Chickadee
    /// (`manual`), the LEARN Sections of the course offering
    /// (`learnSections`), or one LEARN group category (`learnGroups`, whose
    /// D2L category ID is `externalID`). A course with no set gets one. The groups and the
    /// memberships stay as they are: a manual set keeps the groups that LEARN
    /// gave it, and a LEARN set changes at its next sync. A caller whose
    /// change succeeds ends the join placements (`endJoinPlacements`).
    @discardableResult
    static func setSource(
        _ source: CourseGroupSource, externalID: String? = nil, courseID: UUID, on db: any Database
    ) async throws -> APICourseGroupSet {
        func apply(_ set: APICourseGroupSet) async throws -> APICourseGroupSet {
            set.sourceRaw = source.rawValue
            set.externalID = externalID
            try await db.transaction { tx in
                try await set.save(on: tx)
                // A pending placement is LEARN's word for the old source; the
                // next sync of a synced source writes them again.
                try await APIPendingGroupPlacement.query(on: tx).filter(\.$setID == set.requireID()).delete()
            }
            return set
        }
        if let existing = try await sets(courseID: courseID, on: db).first { return try await apply(existing) }
        do {
            return try await apply(APICourseGroupSet(courseID: courseID, name: "Lab sections", source: source))
        } catch  where isInsertConflict(error) {
            // Another request made the course's one set first
            // (`idx_course_group_sets_course`): set the source on that one.
            guard let existing = try await sets(courseID: courseID, on: db).first else { throw error }
            return try await apply(existing)
        }
    }

    /// Ends every join placement of the set's groups (`placed_in_group`)
    /// after a change of source: a membership from before the change is no
    /// longer the join's to undo, so Remove keeps it.
    static func endJoinPlacements(in set: APICourseGroupSet, on db: any Database) async throws {
        let groupIDs = try await groups(inSet: try set.requireID(), includingRemoved: true, on: db).compactMap(\.id)
        let sessionIDs = try await APIActivitySession.query(on: db).filter(\.$groupID ~~ groupIDs).all()
            .compactMap(\.id)
        try await APIActivitySessionAttendance.query(on: db)
            .filter(\.$sessionID ~~ sessionIDs)
            .filter(\.$placedInGroup == true)
            .set(\.$placedInGroup, to: false)
            .update()
    }

    /// One group or section as LEARN lists it.
    struct SyncedGroup: Equatable, Sendable {
        let externalID: String
        let name: String
    }

    /// What a sync changed, for the log.
    struct SyncResult: Equatable, Sendable {
        /// Students placed in a group.
        var placed = 0
        /// Pending students (pre-enrolments) whose LEARN group was recorded.
        var pendingPlaced = 0
        /// Groups made, and removed groups that LEARN lists again.
        var added = 0
        var renamed = 0
        var removed = 0
    }

    /// Makes a synced set match LEARN: its groups match `remote` by external
    /// id, and each student of `members` (user id to the external id of their
    /// group) is in that group, and every other person in none. A new group
    /// goes at the end, a renamed one takes the new name, and a removed one
    /// that LEARN lists again comes back. Quest's class-section names are
    /// shortened ("1271-HLTH.230.101.1.LAB" to "Lab 101", `displayNames`).
    ///
    /// An active group made in Chickadee matches a LEARN group of the same
    /// name and takes its external id. A group that LEARN no longer lists loses its
    /// members. It is removed,
    /// as `removeGroup` removes it, only when it has no session: a lab that
    /// held a session keeps its row active, so its joins, its rankings and
    /// its students' class-goal bonus still count (`LabGoalGroups` reads
    /// active groups only).
    ///
    /// `pending` (pre-enrolment id to the external id of a group) replaces
    /// every pending placement of the set in the same transaction
    /// (`replacePendingPlacements`). A pending student is never a member.
    static func applySync(
        _ remote: [SyncedGroup], members: [UUID: String], pending: [UUID: String] = [:],
        to set: APICourseGroupSet, now: Date, on db: any Database
    ) async throws -> SyncResult {
        guard set.source == .learnGroups || set.source == .learnSections else {
            throw CourseGroupError.setNotSynced
        }
        let setID = try set.requireID()
        let existing = try await groups(inSet: setID, includingRemoved: true, on: db)
        var byExternalID = Dictionary(
            existing.compactMap { group in group.externalID.map { ($0, group) } },
            uniquingKeysWith: { first, _ in first })
        // An active group made in Chickadee takes the LEARN group of its
        // name, so a set that switches to LEARN keeps its labs, their sessions
        // and their joins. A removed one stays removed: a removed group counts
        // for nobody, and LEARN gets a new group instead.
        let listedIDs = Set(remote.map(\.externalID))
        let keptNames = existing.compactMap { group -> String? in
            guard group.removedAt == nil, let id = group.externalID, !listedIDs.contains(id) else { return nil }
            return group.name
        }
        let names = displayNames(for: remote, besides: keptNames)
        var madeHereByName = Dictionary(
            existing.filter { $0.externalID == nil && $0.removedAt == nil }.map { ($0.name.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first })
        for item in remote where byExternalID[item.externalID] == nil {
            let candidates = [names[item.externalID], syncedName(item)].compactMap { $0?.lowercased() }
            guard let key = candidates.first(where: { madeHereByName[$0] != nil }),
                let group = madeHereByName.removeValue(forKey: key)
            else { continue }
            group.externalID = item.externalID
            byExternalID[item.externalID] = group
        }
        let known = byExternalID
        let listed = Set(remote.map(\.externalID))
        let unlisted = existing.filter { group in
            group.removedAt == nil && !(group.externalID.map(listed.contains) ?? false)
        }
        let heldSessions = Set(
            try await APIActivitySession.query(on: db)
                .filter(\.$groupID ~~ unlisted.compactMap(\.id))
                .all()
                .map(\.groupID))
        let toRemove = unlisted.filter { group in group.id.map { !heldSessions.contains($0) } ?? false }
        // LEARN's order, not the short names': a Quest name sorts by section.
        let ordered = remote.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let readSource = set.sourceRaw
        let readExternalID = set.externalID
        return try await db.transaction { tx in
            // The LEARN reads before this took seconds. A set that an
            // instructor switched in that time (to manual, or to another
            // category) is not written with what was read for its old source.
            guard let fresh = try await APICourseGroupSet.find(setID, on: tx),
                fresh.sourceRaw == readSource, fresh.externalID == readExternalID
            else {
                throw CourseGroupError.setNotSynced
            }
            var result = SyncResult()
            var inSet = existing
            var groupIDByExternalID: [String: UUID] = [:]
            for item in ordered where groupIDByExternalID[item.externalID] == nil {
                let name = names[item.externalID] ?? syncedName(item)
                let group: APICourseGroup
                if let match = known[item.externalID] {
                    group = match
                    if group.name != name {
                        group.name = name
                        result.renamed += 1
                    }
                    if group.removedAt != nil {
                        group.removedAt = nil
                        result.added += 1
                    }
                } else {
                    group = APICourseGroup(
                        setID: setID, name: name, sortOrder: nextSortOrder(after: inSet),
                        externalID: item.externalID)
                    inSet.append(group)
                    result.added += 1
                }
                try await group.save(on: tx)
                groupIDByExternalID[item.externalID] = try group.requireID()
            }
            for group in toRemove {
                try await markRemoved(group, now: now, on: tx)
                result.removed += 1
            }
            let assignments = members.compactMapValues { groupIDByExternalID[$0] }
            try await replaceMemberships(in: set, assignments: assignments, on: tx)
            result.pendingPlaced = try await replacePendingPlacements(
                inSet: setID, placements: pending.compactMapValues { groupIDByExternalID[$0] }, on: tx)
            set.lastSyncedAt = now
            try await set.save(on: tx)
            result.placed = assignments.count
            return result
        }
    }

    /// The group name for each LEARN group, by external id. A Quest
    /// class-section name is shortened ("Lab 101", `QuestGroupName`) unless
    /// its short name is another listed group's short or LEARN name, or the
    /// name of a group the set keeps after LEARN dropped it (`keptNames`), so
    /// no two labs of the set share a name. Every other group keeps LEARN's
    /// name, so one odd group does not change the others.
    private static func displayNames(for remote: [SyncedGroup], besides keptNames: [String]) -> [String: String] {
        let full = Dictionary(remote.map { ($0.externalID, syncedName($0)) }, uniquingKeysWith: { first, _ in first })
        var shortCounts: [String: Int] = [:]
        for name in full.values {
            if let short = QuestGroupName.short(name) { shortCounts[short.lowercased(), default: 0] += 1 }
        }
        let taken = Set(full.values.map { $0.lowercased() } + keptNames.map { $0.lowercased() })
        return full.mapValues { name in
            guard let short = QuestGroupName.short(name), shortCounts[short.lowercased()] == 1,
                !taken.contains(short.lowercased())
            else { return name }
            return short
        }
    }

    /// A LEARN name as a group name: trimmed and cut to `nameLimit`. A blank
    /// name falls back to the external id.
    private static func syncedName(_ group: SyncedGroup) -> String {
        let name = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? group.externalID : String(name.prefix(nameLimit))
    }

    // MARK: - Helpers

    /// Marks `group` removed: its members are in no group of the set, and its
    /// open sessions end with it, so no submission lands in a group nobody
    /// can see.
    private static func markRemoved(_ group: APICourseGroup, now: Date, on db: any Database) async throws {
        let groupID = try group.requireID()
        try await APICourseGroupMembership.query(on: db).filter(\.$groupID == groupID).delete()
        try await APIPendingGroupPlacement.query(on: db).filter(\.$groupID == groupID).delete()
        try await APIActivitySession.query(on: db)
            .filter(\.$groupID == groupID)
            .filter(\.$closedAt == nil)
            .set(\.$closedAt, to: now)
            .update()
        group.removedAt = now
        try await group.save(on: db)
    }

    private static func requireEditable(_ set: APICourseGroupSet) throws {
        guard set.acceptsManualEdits else { throw CourseGroupError.setNotEditable }
    }

    private static func requireActiveGroup(_ groupID: UUID, inSet setID: UUID, on db: any Database) async throws {
        guard let group = try await APICourseGroup.find(groupID, on: db), group.setID == setID else {
            throw CourseGroupError.groupNotInSet
        }
        guard group.removedAt == nil else { throw CourseGroupError.groupRemoved }
    }

    private static func validName(_ raw: String) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw CourseGroupError.blankName }
        guard name.count <= nameLimit else { throw CourseGroupError.nameTooLong(limit: nameLimit) }
        return name
    }

    private static func nextSortOrder(after groups: [APICourseGroup]) -> Int {
        (groups.map(\.sortOrder).max() ?? -1) + 1
    }

    private static func displayOrder(_ lhs: APICourseGroup, _ rhs: APICourseGroup) -> Bool {
        if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
        return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }
}
