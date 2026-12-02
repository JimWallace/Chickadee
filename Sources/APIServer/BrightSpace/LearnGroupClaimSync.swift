// APIServer/BrightSpace/LearnGroupClaimSync.swift
//
// Gives a student their LEARN lab group soon after their first sign-in. When a
// pending pre-enrolment becomes an enrolment (`resolvePendingPreEnrollments`),
// the sign-in starts one run of the course's LEARN group sync in the
// background, so the student does not wait up to ten minutes for the periodic
// sweep (docs/lab-groups.md, "The LEARN sync").
//
// The run is the same sync the sweep and the Groups tab's "Sync now" use
// (`syncLearnGroupSet`, then `CourseGroupStore.applySync`); there is no second
// sync path. It is best-effort: it runs after the sign-in has answered, and a
// LEARN failure is logged and left to the periodic sweep.
//
// A class that signs in together must not read LEARN once per student. The
// gate allows one run per course per `window`. A claim that arrives while a
// run is waiting is covered by that run. A claim that arrives after a run has
// started schedules one trailing run, at the end of the window, so its
// enrolment (saved after the earlier run read the roster) is not missed.

import Fluent
import Foundation
import Vapor

/// One run per course per window, with at most one more run waiting.
actor LearnGroupClaimSyncGate {
    private var lastStart: [UUID: Date] = [:]
    private var waiting: Set<UUID> = []

    /// Reserves a run for `courseID`. Returns how long to wait before it starts,
    /// or nil when a run that has not started yet already covers this claim.
    func reserve(_ courseID: UUID, now: Date, window: TimeInterval) -> TimeInterval? {
        guard !waiting.contains(courseID) else { return nil }
        waiting.insert(courseID)
        guard let last = lastStart[courseID] else { return 0 }
        return max(0, last.addingTimeInterval(window).timeIntervalSince(now))
    }

    /// Records that the reserved run for `courseID` is starting now. A claim
    /// after this point reserves the next run.
    func started(_ courseID: UUID, at now: Date) {
        waiting.remove(courseID)
        lastStart[courseID] = now
    }

    /// Releases a reservation whose run will not start (the task was cancelled).
    func abandon(_ courseID: UUID) {
        waiting.remove(courseID)
    }
}

struct LearnGroupClaimSyncGateKey: StorageKey {
    typealias Value = LearnGroupClaimSyncGate
}

extension Application {
    /// The per-process gate for claim-time group syncs.
    var learnGroupClaimSyncGate: LearnGroupClaimSyncGate {
        lazyStored(LearnGroupClaimSyncGateKey.self) { LearnGroupClaimSyncGate() }
    }
}

/// The shortest time between two claim-time syncs of one course.
let learnGroupClaimSyncWindow: TimeInterval = 45

/// Starts, in the background, the LEARN group sync of each course in
/// `courseIDs`, the courses a sign-in has just enrolled its user in. Returns
/// at once; nothing it does can fail or slow the sign-in.
func startLearnGroupSyncAfterClaim(courseIDs: [UUID], application: Application) async {
    guard application.brightSpaceAppCredentials != nil, !courseIDs.isEmpty else { return }
    for courseID in courseIDs {
        await application.backgroundWork.start {
            await runLearnGroupSyncAfterClaim(
                courseID: courseID, application: application,
                gate: application.learnGroupClaimSyncGate, window: learnGroupClaimSyncWindow,
                resolveClient: { course in try await application.brightSpaceClient(forCourse: course) })
        }
    }
}

/// Runs the LEARN group sync of `courseID` once, after the gate allows it.
/// Does nothing for a course that is archived, has no org unit, has no synced
/// group set or resolves no BrightSpace client. Returns the number of sets
/// synced. Every error is logged, never thrown.
@discardableResult
func runLearnGroupSyncAfterClaim(
    courseID: UUID,
    application: Application,
    gate: LearnGroupClaimSyncGate,
    window: TimeInterval,
    resolveClient: (APICourse) async throws -> (any BrightSpaceGrading)?
) async -> Int {
    let logger = application.logger
    let db = application.db
    do {
        // Only a course that can sync reserves a run, so a course with no
        // synced set, org unit or client never reads LEARN or holds the gate.
        let sets = try await APICourseGroupSet.query(on: db)
            .filter(\.$courseID == courseID)
            .filter(\.$sourceRaw != CourseGroupSource.manual.rawValue)
            .all()
        guard !sets.isEmpty,
            let course = try await APICourse.find(courseID, on: db), !course.isArchived,
            let orgUnitID = course.brightspaceOrgUnitID, !orgUnitID.isEmpty,
            let client = try await resolveClient(course)
        else { return 0 }

        guard let delay = await gate.reserve(courseID, now: Date(), window: window) else { return 0 }
        if delay > 0 {
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                await gate.abandon(courseID)
                return 0
            }
        }
        await gate.started(courseID, at: Date())
        // The wait may have outlasted an archive or an unlink.
        guard let current = try await APICourse.find(courseID, on: db), !current.isArchived,
            current.brightspaceOrgUnitID == orgUnitID
        else { return 0 }

        var synced = 0
        // Read the sets again: the wait may have outlasted a source change.
        let currentSets = try await APICourseGroupSet.query(on: db)
            .filter(\.$courseID == courseID)
            .filter(\.$sourceRaw != CourseGroupSource.manual.rawValue)
            .all()
        for set in currentSets {
            do {
                if try await syncLearnGroupSet(
                    set, orgUnitID: orgUnitID, client: client, on: db, application: application) != nil
                {
                    synced += 1
                }
            } catch {
                logger.warning(
                    "LEARN group sync after a first sign-in failed for course \(course.code); the periodic sweep will place the student: \(error)"
                )
            }
        }
        return synced
    } catch {
        logger.warning("LEARN group sync after a first sign-in could not start for course \(courseID): \(error)")
        return 0
    }
}
