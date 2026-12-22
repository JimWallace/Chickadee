// Tests/APITests/Grading/ClaimWalkTests.swift
//
// `evaluateAndClaimCandidate` walks the ordered candidate list and claims the
// first one this runner may grade.  Two of its branches were previously
// unreachable from a test: the lost-race `continue` (another runner claimed a
// candidate between our scan and our claim) and the walk-past-a-blocked-
// candidate `continue`, because both depend on what the *claim step* does and
// the claim step was a method on the route collection.
//
// #1253 moved the walk into WorkerClaimEvaluation.swift and made the claim
// step an injected closure, so both branches are now directly drivable.  These
// tests exist because that seam is the reason the move was worth making.
//
// The atomic claim itself is pinned separately by ClaimCompareAndSetTests.

import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import APIServer
@testable import Core

@Suite(.serialized) final class ClaimWalkTests {

    let app: Application

    init() async throws {
        self.app = try await makeTestApp(prefix: "chickadee-claimwalk")
    }

    private static let manifest =
        TestManifests.workerOnePythonSuite

    /// Builds a candidate triple without going through the database ordering
    /// query — the walk takes the list as an argument, so the order under test
    /// is the one written here.
    private func candidate(
        id: String, setupID: String
    ) throws -> (
        APISubmission, APITestSetup, TestProperties
    ) {
        let setup = APITestSetup(
            id: setupID,
            manifest: Self.manifest,
            zipPath: app.testSetupsDirectory + "\(setupID).zip",
            courseID: UUID()
        )
        let submission = APISubmission(
            id: id,
            testSetupID: setupID,
            zipPath: app.submissionsDirectory + "\(id).zip",
            attemptNumber: 1,
            status: SubmissionStatus.pending.rawValue
        )
        let manifestData = try #require(Self.manifest.data(using: .utf8))
        let props = try #require(decodeManifest(from: manifestData))
        return (submission, setup, props)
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

    private var evaluator: ClaimEvaluator {
        evaluator(db: app.db, logger: app.logger)
    }

    private func evaluator(db: any Database, logger: Logger) -> ClaimEvaluator {
        ClaimEvaluator(
            assignmentRequirements: app.assignmentRequirements,
            compatibilityMatcher: CompatibilityMatcher(),
            db: db,
            application: app,
            logger: logger
        )
    }

    /// The statements that one walk over `candidates` sends, where every
    /// claim loses. PostgresKit logs each statement on the logger of the
    /// database it runs on (`StatementCounter.swift`).
    private func statements(walking candidates: [ClaimCandidate]) async throws -> [String] {
        let log = CapturedLog()
        let db = try #require(app.databases.database(logger: log.logger, on: app.eventLoopGroup.any()))
        _ = try await evaluateAndClaimCandidate(
            candidates: candidates, body: payload(workerID: "w1"), runnerProfile: nil,
            evaluator: evaluator(db: db, logger: app.logger), claim: { _ in nil })
        return log.matching(message: StatementCountingLogHandler.statementMessage).compactMap { $0.metadata["sql"] }
    }

    /// A candidate another runner claims between our scan and our claim must
    /// not end the walk — the next candidate may still be ours.  This is the
    /// branch the code comments describe as impossible to trigger
    /// deterministically through the HTTP endpoint.
    @Test func lostRaceOnFirstCandidateFallsThroughToTheNext() async throws {
        try await withApp(app) { _ in
            let candidates = [
                try candidate(id: "sub_walk_taken", setupID: "setup_walk_a"),
                try candidate(id: "sub_walk_ours", setupID: "setup_walk_b"),
            ]

            var attempted: [String] = []
            let claimed = try await evaluateAndClaimCandidate(
                candidates: candidates,
                body: payload(workerID: "w1"),
                runnerProfile: nil,
                evaluator: evaluator,
                claim: { id in
                    attempted.append(id)
                    // First candidate was taken by another runner; second is ours.
                    guard id == "sub_walk_ours" else { return nil }
                    return candidates[1].0
                }
            )

            #expect(attempted == ["sub_walk_taken", "sub_walk_ours"])
            #expect(try #require(claimed).submission.id == "sub_walk_ours")
        }
    }

    /// Every candidate lost to another runner: the walk ends empty rather than
    /// handing back a job it did not claim.
    @Test func allCandidatesLostYieldsNoJob() async throws {
        try await withApp(app) { _ in
            let candidates = [
                try candidate(id: "sub_walk_x", setupID: "setup_walk_x"),
                try candidate(id: "sub_walk_y", setupID: "setup_walk_y"),
            ]

            var attempts = 0
            let claimed = try await evaluateAndClaimCandidate(
                candidates: candidates,
                body: payload(workerID: "w1"),
                runnerProfile: nil,
                evaluator: evaluator,
                claim: { _ in
                    attempts += 1
                    return nil
                }
            )

            #expect(attempts == 2, "The walk must try every candidate before giving up")
            #expect(claimed == nil)
        }
    }

    /// The claimed job carries the setup and manifest of the candidate that was
    /// actually claimed, not of the first one scanned — a mismatch here would
    /// hand the runner one submission graded against another's test setup.
    @Test func claimedJobCarriesItsOwnSetupAndManifest() async throws {
        try await withApp(app) { _ in
            let candidates = [
                try candidate(id: "sub_walk_first", setupID: "setup_walk_first"),
                try candidate(id: "sub_walk_second", setupID: "setup_walk_second"),
            ]

            let claimed = try await evaluateAndClaimCandidate(
                candidates: candidates,
                body: payload(workerID: "w1"),
                runnerProfile: nil,
                evaluator: evaluator,
                claim: { id in id == "sub_walk_second" ? candidates[1].0 : nil }
            )

            let job = try #require(claimed)
            #expect(job.submission.id == "sub_walk_second")
            #expect(job.setup.id == "setup_walk_second")
        }
    }

    /// The requirement row of one setup is loaded once per walk. A runner
    /// that loses claim races, or cannot grade the head of the queue, walks
    /// many candidates of one assignment, and a load per candidate cost two
    /// statements each. A candidate on another setup still loads its own row,
    /// so the cache never hands one assignment's requirements to another.
    @Test func eachSetupsRequirementsAreLoadedOncePerWalk() async throws {
        try await withApp(app) { _ in
            let one = try await statements(walking: [try candidate(id: "sub_cache_a1", setupID: "setup_cache_a")])
            #expect(!one.isEmpty)

            let sameSetup = try await statements(walking: [
                try candidate(id: "sub_cache_a1", setupID: "setup_cache_a"),
                try candidate(id: "sub_cache_a2", setupID: "setup_cache_a"),
            ])
            #expect(sameSetup.count == one.count, "the second candidate of a setup sends no statement")

            let twoSetups = try await statements(walking: [
                try candidate(id: "sub_cache_a1", setupID: "setup_cache_a"),
                try candidate(id: "sub_cache_b1", setupID: "setup_cache_b"),
            ])
            #expect(twoSetups.count == 2 * one.count, "a candidate on another setup loads its own requirements")
        }
    }

    /// The compatibility answer is kept per setup, not per walk. A runner
    /// that cannot grade the head of the queue still claims a job of another
    /// assignment behind it.
    @Test func aBlockedSetupDoesNotBlockTheNextSetup() async throws {
        try await withApp(app) { _ in
            var (blockedSubmission, blockedSetup, blockedManifest) = try candidate(
                id: "sub_head_blocked", setupID: "setup_head_blocked")
            blockedManifest.minimumRunnerVersion = "99.0.0"
            let gradable = try candidate(id: "sub_behind_ok", setupID: "setup_behind_ok")

            let claimed = try await evaluateAndClaimCandidate(
                candidates: [(blockedSubmission, blockedSetup, blockedManifest), gradable],
                body: payload(workerID: "w1"), runnerProfile: nil, evaluator: evaluator,
                claim: { id in id == "sub_behind_ok" ? gradable.0 : nil })

            #expect(try #require(claimed).submission.id == "sub_behind_ok")
        }
    }

    /// A walk that claims nothing reports one blocked job, the first one it
    /// saw, so the "no compatible runner" warning names the head of the
    /// queue and the counter goes up by one per poll, not per candidate.
    /// Each candidate still logs its own requirements line.
    @Test func aWalkThatClaimsNothingReportsTheFirstBlockedCandidateOnce() async throws {
        try await withApp(app) { app in
            var candidates: [ClaimCandidate] = []
            for id in ["sub_blocked_first", "sub_blocked_second"] {
                var (submission, setup, manifest) = try candidate(id: id, setupID: "setup_\(id)")
                manifest.minimumRunnerVersion = "99.0.0"
                candidates.append((submission, setup, manifest))
            }
            let log = CapturedLog()
            let counters = app.diagnostics.compatibilityCounters
            let before = await counters.snapshot().jobsBlockedNoCompatibleRunner

            var attempted: [String] = []
            let claimed = try await evaluateAndClaimCandidate(
                candidates: candidates, body: payload(workerID: "w1"), runnerProfile: nil,
                evaluator: evaluator(db: app.db, logger: log.logger),
                claim: { id in
                    attempted.append(id)
                    return nil
                })

            #expect(claimed == nil)
            #expect(attempted.isEmpty)
            #expect(await counters.snapshot().jobsBlockedNoCompatibleRunner == before + 1)
            let blocked = log.matching(event: ObservabilityEvent.noCompatibleRunnerAvailable.rawValue)
            #expect(blocked.map { $0.metadata["submission_id"] } == ["sub_blocked_first"])
            let loaded = log.matching(event: ObservabilityEvent.assignmentRequirementsLoaded.rawValue)
            #expect(loaded.map { $0.metadata["submission_id"] } == ["sub_blocked_first", "sub_blocked_second"])
        }
    }
}
