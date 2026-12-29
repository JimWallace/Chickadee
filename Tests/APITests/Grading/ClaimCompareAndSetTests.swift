// Tests/APITests/Grading/ClaimCompareAndSetTests.swift
//
// atomicallyClaimSubmission is the atomic claim at the heart of the job
// hand-out: a `FOR UPDATE SKIP LOCKED` row lock in a short transaction
// (#1172). A lost race returns nil and leaves the winner's row untouched —
// these tests pin that contract. A row that another claimer holds locked is
// skipped at once, not waited on. The
// endpoint-level race is covered by
// WorkerRoutesTests.requestJob_concurrentClaims_onlyOneSucceeds.

import Fluent
import Foundation
import SQLKit
import Synchronization
import Testing
import Vapor
import VaporTesting

@testable import APIServer
@testable import Core

@Suite(.serialized, .timeLimit(.minutes(2))) final class ClaimCompareAndSetTests {

    /// The result of a claim that runs while another connection holds the
    /// row: nil until the claim returns, then the claim's result.
    final class ClaimOutcome: Sendable {
        let returned = Mutex<APISubmission??>(nil)
    }

    let app: Application

    init() async throws {
        self.app = try await makeTestApp(prefix: "chickadee-claimcas")
    }

    private func seedPendingSubmission(id: String) async throws {
        let setupID = "setup_cas"
        if try await APITestSetup.find(setupID, on: app.db) == nil {
            let courseID = try await app.testCourseID()
            let setup = APITestSetup(
                id: setupID,
                manifest:
                    TestManifests.workerOnePythonSuite,
                zipPath: app.testSetupsDirectory + "\(setupID).zip",
                courseID: courseID
            )
            try await setup.save(on: app.db)
        }
        let sub = APISubmission(
            id: id,
            testSetupID: setupID,
            zipPath: app.submissionsDirectory + "\(id).zip",
            attemptNumber: 1,
            status: SubmissionStatus.pending.rawValue
        )
        try await sub.save(on: app.db)
    }

    private func makeRequest() -> Request {
        makeTestRequest(on: app, method: .POST, url: URI(path: "/api/v1/worker/request"))
    }

    private func payload(workerID: String) -> WorkerActivityPayload {
        WorkerActivityPayload(
            workerID: workerID,
            hostname: "host-\(workerID)",
            runnerVersion: "runner/1.0",
            maxConcurrentJobs: 1,
            activeJobs: 0,
            profile: nil
        )
    }

    @Test func pendingSubmissionIsClaimedAndStamped() async throws {
        try await withApp(app) { _ in
            try await seedPendingSubmission(id: "sub_cas_win")

            let claimed = try await WorkerJobRoutes().atomicallyClaimSubmission(
                id: "sub_cas_win", req: makeRequest(), body: payload(workerID: "w1"))

            let row = try #require(claimed)
            #expect(row.status == SubmissionStatus.assigned.rawValue)
            #expect(row.workerID == "w1")
            #expect(row.assignedAt != nil)
        }
    }

    @Test func lostRaceReturnsNilAndLeavesWinnerUntouched() async throws {
        try await withApp(app) { _ in
            try await seedPendingSubmission(id: "sub_cas_race")
            let routes = WorkerJobRoutes()

            let first = try await routes.atomicallyClaimSubmission(
                id: "sub_cas_race", req: makeRequest(), body: payload(workerID: "w1"))
            #expect(first != nil)

            // Second claimer arrives after the CAS flipped the row — must
            // lose without disturbing the winner's stamp.
            let second = try await routes.atomicallyClaimSubmission(
                id: "sub_cas_race", req: makeRequest(), body: payload(workerID: "w2"))
            #expect(second == nil)

            let row = try #require(try await APISubmission.find("sub_cas_race", on: app.db))
            #expect(row.status == SubmissionStatus.assigned.rawValue)
            #expect(row.workerID == "w1")
        }
    }

    @Test func unknownSubmissionReturnsNil() async throws {
        try await withApp(app) { _ in
            let claimed = try await WorkerJobRoutes().atomicallyClaimSubmission(
                id: "sub_cas_missing", req: makeRequest(), body: payload(workerID: "w1"))
            #expect(claimed == nil)
        }
    }

    /// SKIP LOCKED: while another transaction holds the row, a claim returns
    /// nil at once and leaves the row pending. A claim that waited on the lock
    /// would return only after that transaction ends, and then take the row.
    @Test func aRowAnotherClaimerHoldsIsSkippedAtOnce() async throws {
        try await withApp(app) { app in
            try await seedPendingSubmission(id: "sub_cas_locked")
            let outcome = ClaimOutcome()
            let claim = try await app.db.transaction { tx -> Task<APISubmission?, any Error> in
                let sql = try #require(tx as? any SQLDatabase)
                try await sql.raw("SELECT id FROM submissions WHERE id = 'sub_cas_locked' FOR UPDATE").run()
                let claim = Task {
                    let row = try await WorkerJobClaim.claimSubmission(
                        id: "sub_cas_locked", workerID: "w2", db: app.db)
                    outcome.returned.withLock { $0 = .some(row) }
                    return row
                }
                // Wait up to 10 s while the lock is held. The real claim
                // returns in milliseconds.
                for _ in 0..<100 where outcome.returned.withLock({ $0 == nil }) {
                    try await Task.sleep(for: .milliseconds(100))
                }
                return claim
            }
            let whileLocked = outcome.returned.withLock { $0 }
            #expect(whileLocked != nil, "the claim must not wait for the lock")
            #expect(whileLocked.flatMap { $0 } == nil, "a locked row is skipped, not claimed")
            #expect(try await claim.value == nil)
            let row = try #require(try await APISubmission.find("sub_cas_locked", on: app.db))
            #expect(row.status == SubmissionStatus.pending.rawValue)
            #expect(row.workerID == nil)
        }
    }
}
