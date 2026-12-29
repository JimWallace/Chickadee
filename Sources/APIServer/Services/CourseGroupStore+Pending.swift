// APIServer/Services/CourseGroupStore+Pending.swift
//
// The LEARN lab of each student who has not signed in yet (docs/lab-groups.md,
// "Pending students"). The LEARN sync writes a pending placement per
// pre-enrolment it can match (`applySync`, through
// `replacePendingPlacements`); the Groups and Students tabs read them; the
// first sign-in turns them into memberships (`placeClaimedStudent`). A pending
// student is never written into `course_group_memberships`.

import Fluent
import Foundation
import SQLKit

extension CourseGroupStore {

    // MARK: - Reads

    /// Each pending student's group in the set, by pre-enrolment id. Only
    /// pre-enrolments still pending have a row: a sign-in or a removal
    /// deletes the pre-enrolment, and its row with it.
    static func pendingGroupIDsByPreEnrollment(
        inSet setID: UUID, on db: any Database
    ) async throws -> [UUID: UUID] {
        let rows = try await APIPendingGroupPlacement.query(on: db).filter(\.$setID == setID).all()
        return Dictionary(rows.map { ($0.preEnrollmentID, $0.groupID) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: - Writes

    /// Replaces every pending placement of the set with `placements`
    /// (pre-enrolment id to group id). A pre-enrolment that a sign-in or a
    /// removal deleted since the sync read it is left out, and the rest stay
    /// locked until the transaction ends (`lockLivePreEnrollments`), so the
    /// insert meets no missing key. Returns the number of rows written. Call it
    /// inside the sync's transaction.
    static func replacePendingPlacements(
        inSet setID: UUID, placements: [UUID: UUID], on db: any Database
    ) async throws -> Int {
        try await APIPendingGroupPlacement.query(on: db).filter(\.$setID == setID).delete()
        guard !placements.isEmpty else { return 0 }
        let live = try await lockLivePreEnrollments(Array(placements.keys), on: db)
        let rows = placements.compactMap { preEnrollmentID, groupID in
            live.contains(preEnrollmentID)
                ? APIPendingGroupPlacement(preEnrollmentID: preEnrollmentID, setID: setID, groupID: groupID) : nil
        }
        for start in stride(from: 0, to: rows.count, by: pendingInsertChunk) {
            try await Array(rows[start..<min(start + pendingInsertChunk, rows.count)]).create(on: db)
        }
        return rows.count
    }

    /// The ids of `ids` whose pre-enrolment still exists. On Postgres the
    /// read takes `FOR KEY SHARE` on each row, so a sign-in that deletes one
    /// waits until the caller's transaction commits, and the insert that
    /// follows never meets a missing key (the cascade then removes the
    /// placement). Call it inside a transaction.
    private static func lockLivePreEnrollments(_ ids: [UUID], on db: any Database) async throws -> Set<UUID> {
        struct Row: Decodable { let id: UUID }
        if let sql = db as? (any SQLDatabase) {
            let rows = try await sql.raw(
                """
                SELECT id FROM \(unsafeRaw: APIPreEnrollment.schema)
                WHERE id = ANY(\(bind: ids))
                FOR KEY SHARE
                """
            ).all(decoding: Row.self)
            return Set(rows.map(\.id))
        }
        return Set(
            try await APIPreEnrollment.query(on: db).filter(\.$id ~~ ids).field(\.$id).all().compactMap(\.id))
    }

    /// Rows per INSERT in `replacePendingPlacements`: five binds each.
    private static let pendingInsertChunk = 1_000

    /// Puts a student who has just signed in into the lab LEARN gave them
    /// while they were pending: one membership per pending placement of
    /// `preEnrollmentID`, in a set that LEARN still syncs and a group that
    /// is not removed. A membership the student already has in that set is
    /// kept: it is newer than the placement. The caller then deletes the
    /// pre-enrolment, which deletes the placements. The next LEARN sync
    /// still corrects any drift. Returns the number of groups joined.
    @discardableResult
    static func placeClaimedStudent(
        userID: UUID, preEnrollmentID: UUID, on db: any Database
    ) async throws -> Int {
        let placements = try await APIPendingGroupPlacement.query(on: db)
            .filter(\.$preEnrollmentID == preEnrollmentID)
            .all()
        guard !placements.isEmpty else { return 0 }
        let sets = try await APICourseGroupSet.query(on: db)
            .filter(\.$id ~~ placements.map(\.setID))
            .all()
        let syncedSetIDs = Set(sets.filter { !$0.acceptsManualEdits }.compactMap(\.id))
        let activeGroupIDs = Set(
            try await APICourseGroup.query(on: db)
                .filter(\.$id ~~ placements.map(\.groupID))
                .filter(\.$removedAt == nil)
                .all()
                .compactMap(\.id))
        let alreadyIn = Set(
            try await APICourseGroupMembership.query(on: db)
                .filter(\.$userID == userID)
                .filter(\.$setID ~~ placements.map(\.setID))
                .all()
                .map(\.setID))
        var joined = 0
        for placement in placements
        where syncedSetIDs.contains(placement.setID) && activeGroupIDs.contains(placement.groupID)
            && !alreadyIn.contains(placement.setID)
        {
            // The unique key (set, user) keeps a membership that a sync wrote
            // after the read above; that one wins.
            try await APICourseGroupMembership(setID: placement.setID, groupID: placement.groupID, userID: userID)
                .createIgnoringConflict(on: db)
            joined += 1
        }
        return joined
    }
}
