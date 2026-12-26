// Tests/APITests/Gamification/ClassRecordRecomputeTests.swift
//
// A retest result recomputes the 100%-earned class records (first to solve,
// fastest, fewest attempts) from each student submission's latest result
// (#2054, A12). Before, the records only ever moved to a better result: a
// worse retest kept the holder, and after a retest-all first to solve went to
// whichever retest result arrived first.

import Core
import Fluent
import Foundation
import Testing
import VaporTesting

@testable import APIServer

@Suite(.serialized, .timeLimit(.minutes(5)))
struct ClassRecordRecomputeTests {

    private func effects(_ app: Application) -> ResultIngestEffects {
        ResultIngestEffects(application: app, db: app.db, logger: app.logger)
    }

    private func collection(
        _ submissionID: String, setupID: String, passed: Bool, executionTimeMs: Int = 50
    ) -> TestOutcomeCollection {
        let outcomes = [wrMakeOutcome(name: "t1", status: passed ? .pass : .fail)]
        return TestOutcomeCollection(
            submissionID: submissionID, testSetupID: setupID, attemptNumber: 1, buildStatus: .passed,
            compilerOutput: nil, outcomes: outcomes, totalTests: 1,
            passCount: passed ? 1 : 0, failCount: passed ? 0 : 1,
            errorCount: 0, timeoutCount: 0, executionTimeMs: executionTimeMs, runnerVersion: "test",
            timestamp: Date())
    }

    /// An enrolled student with one submission, submitted at `submittedAt`.
    private func student(
        _ name: String, setupID: String, submittedAt: Date, attemptNumber: Int = 1, on app: Application
    ) async throws -> APISubmission {
        let user = try await arInsertStudent(username: name, on: app)
        try await arEnrollStudentInTestCourse(user, on: app)
        let submission = try await arInsertSubmission(
            id: "\(name)_sub", testSetupID: setupID, userID: try user.requireID(), attemptNumber: attemptNumber,
            on: app)
        submission.submittedAt = submittedAt
        try await submission.update(on: app.db)
        return submission
    }

    /// Stores `collection` as a result row received at `receivedAt`.
    private func store(
        _ collection: TestOutcomeCollection, for submission: APISubmission, receivedAt: Date,
        on app: Application
    ) async throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let json = try #require(String(data: try encoder.encode(collection), encoding: .utf8))
        let result = APIResult(id: "res_\(UUID().uuidString.prefix(8))", submissionID: try submission.requireID())
        try await result.saveWithCollection(json: json, on: app.db)
        result.receivedAt = receivedAt
        try await result.update(on: app.db)
    }

    /// Stores `collection`, then applies the ingest effects as the worker
    /// report does.
    private func ingest(
        _ collection: TestOutcomeCollection, for submission: APISubmission, receivedAt: Date,
        on app: Application
    ) async throws {
        try await store(collection, for: submission, receivedAt: receivedAt, on: app)
        await effects(app).apply(submission: submission, collection: collection)
    }

    private func holder(
        _ achievementID: String, setupID: String, on app: Application
    ) async throws -> APIClassAchievement? {
        try await APIClassAchievement.query(on: app.db)
            .filter(\.$testSetupID == setupID)
            .filter(\.$achievementID == achievementID)
            .first()
    }

    private func markRetested(_ submission: APISubmission, on app: Application) async throws {
        submission.retestedAt = Date()
        try await submission.update(on: app.db)
    }

    /// Runs the recompute itself, as a retest result does.
    private func recompute(_ setup: APITestSetup, on app: Application) async throws {
        try await recomputeClassRecords(setup: setup, on: app.db)
    }

    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func aRetestBelowFullMarksTakesTheRecordsAway() async throws {
        try await withTestApp { app in
            let setupID = "a12_drop_setup"
            _ = try await arInsertSetup(id: setupID, on: app)
            let sub = try await student("a12_drop", setupID: setupID, submittedAt: t0, on: app)
            let id = try sub.requireID()

            try await ingest(collection(id, setupID: setupID, passed: true), for: sub, receivedAt: t0, on: app)
            #expect(try await holder("trailblazer", setupID: setupID, on: app) != nil)

            try await markRetested(sub, on: app)
            try await ingest(
                collection(id, setupID: setupID, passed: false), for: sub,
                receivedAt: t0.addingTimeInterval(60), on: app)
            #expect(try await holder("trailblazer", setupID: setupID, on: app) == nil)
            #expect(try await holder("speed_champion", setupID: setupID, on: app) == nil)
            #expect(try await holder("minimalist", setupID: setupID, on: app) == nil)
        }
    }

    @Test func aRetestAllGivesFirstToSolveToTheEarliestSubmitter() async throws {
        try await withTestApp { app in
            let setupID = "a12_all_setup"
            _ = try await arInsertSetup(id: setupID, on: app)
            let early = try await student("a12_early", setupID: setupID, submittedAt: t0, on: app)
            let late = try await student(
                "a12_late", setupID: setupID, submittedAt: t0.addingTimeInterval(3600), on: app)

            // Neither solved it under the old suite.
            for sub in [early, late] {
                try await ingest(
                    collection(try sub.requireID(), setupID: setupID, passed: false), for: sub,
                    receivedAt: t0.addingTimeInterval(7200), on: app)
            }
            #expect(try await holder("trailblazer", setupID: setupID, on: app) == nil)

            // A retest-all: the later submitter's result arrives first.
            for sub in [late, early] {
                try await markRetested(sub, on: app)
                try await ingest(
                    collection(try sub.requireID(), setupID: setupID, passed: true), for: sub,
                    receivedAt: t0.addingTimeInterval(9000), on: app)
            }
            let record = try #require(try await holder("trailblazer", setupID: setupID, on: app))
            #expect(record.userID == early.userID)
            #expect(record.submissionID == early.id)
        }
    }

    @Test func fastestFollowsEachSubmissionsLatestResult() async throws {
        try await withTestApp { app in
            let setupID = "a12_fast_setup"
            _ = try await arInsertSetup(id: setupID, on: app)
            let quick = try await student("a12_quick", setupID: setupID, submittedAt: t0, on: app)
            let steady = try await student(
                "a12_steady", setupID: setupID, submittedAt: t0.addingTimeInterval(60), on: app)
            try await ingest(
                collection(try quick.requireID(), setupID: setupID, passed: true, executionTimeMs: 50),
                for: quick, receivedAt: t0, on: app)
            try await ingest(
                collection(try steady.requireID(), setupID: setupID, passed: true, executionTimeMs: 80),
                for: steady, receivedAt: t0.addingTimeInterval(60), on: app)
            #expect(try await holder("speed_champion", setupID: setupID, on: app)?.userID == quick.userID)

            // The quick submission's retest is now the slower of the two.
            try await markRetested(quick, on: app)
            try await ingest(
                collection(try quick.requireID(), setupID: setupID, passed: true, executionTimeMs: 200),
                for: quick, receivedAt: t0.addingTimeInterval(600), on: app)
            let record = try #require(try await holder("speed_champion", setupID: setupID, on: app))
            #expect(record.userID == steady.userID)
            #expect(record.metricValue == 80)
            // First to solve stays with the earlier submitter, who still has 100%.
            #expect(try await holder("trailblazer", setupID: setupID, on: app)?.userID == quick.userID)
        }
    }

    /// A retest-all delivers its results at once. Each recompute waits for the
    /// one before it, so the last word sees every stored result.
    @Test func concurrentRetestResultsAgreeOnTheEarliestSubmitter() async throws {
        try await withTestApp { app in
            let setupID = "a12_conc_setup"
            _ = try await arInsertSetup(id: setupID, on: app)
            var subs: [APISubmission] = []
            for index in 0..<6 {
                let sub = try await student(
                    "a12_conc_\(index)", setupID: setupID,
                    submittedAt: t0.addingTimeInterval(Double(index) * 60), on: app)
                try await markRetested(sub, on: app)
                try await store(
                    collection(try sub.requireID(), setupID: setupID, passed: true), for: sub,
                    receivedAt: t0.addingTimeInterval(3600), on: app)
                subs.append(sub)
            }
            let ingest = effects(app)
            let pairs = try subs.reversed().map { sub in
                (sub, collection(try sub.requireID(), setupID: setupID, passed: true))
            }
            await withTaskGroup(of: Void.self) { group in
                for (sub, result) in pairs {
                    group.addTask { await ingest.apply(submission: sub, collection: result) }
                }
            }
            #expect(try await holder("trailblazer", setupID: setupID, on: app)?.userID == subs[0].userID)
        }
    }

    /// Two submissions made at the same moment: the smaller submission id wins,
    /// so the holder never depends on query order.
    @Test func aTieGoesToTheSmallerSubmissionID() async throws {
        try await withTestApp { app in
            let setupID = "a12_tie_setup"
            _ = try await arInsertSetup(id: setupID, on: app)
            let second = try await student("a12_tie_b", setupID: setupID, submittedAt: t0, on: app)
            let first = try await student("a12_tie_a", setupID: setupID, submittedAt: t0, on: app)
            for sub in [second, first] {
                try await markRetested(sub, on: app)
                try await ingest(
                    collection(try sub.requireID(), setupID: setupID, passed: true), for: sub,
                    receivedAt: t0, on: app)
            }
            #expect(try await holder("trailblazer", setupID: setupID, on: app)?.submissionID == "a12_tie_a_sub")
            #expect(try await holder("minimalist", setupID: setupID, on: app)?.submissionID == "a12_tie_a_sub")
        }
    }

    /// A retest whose build fails has no points, so it takes the record away
    /// too. The recompute runs before the build gate for exactly this case.
    @Test func aRetestWithAFailedBuildTakesTheRecordAway() async throws {
        try await withTestApp { app in
            let setupID = "a12_build_setup"
            _ = try await arInsertSetup(id: setupID, on: app)
            let sub = try await student("a12_build", setupID: setupID, submittedAt: t0, on: app)
            let id = try sub.requireID()
            try await ingest(collection(id, setupID: setupID, passed: true), for: sub, receivedAt: t0, on: app)
            #expect(try await holder("trailblazer", setupID: setupID, on: app) != nil)

            try await markRetested(sub, on: app)
            let failedBuild = TestOutcomeCollection(
                submissionID: id, testSetupID: setupID, attemptNumber: 1, buildStatus: .failed,
                compilerOutput: "error", outcomes: [], totalTests: 0, passCount: 0, failCount: 0,
                errorCount: 0, timeoutCount: 0, executionTimeMs: 10, runnerVersion: "test", timestamp: Date())
            try await ingest(failedBuild, for: sub, receivedAt: t0.addingTimeInterval(60), on: app)
            #expect(try await holder("trailblazer", setupID: setupID, on: app) == nil)
        }
    }

    /// A staff member's submission never holds a record, retest or not.
    @Test func aStaffSubmissionNeverHoldsARecord() async throws {
        try await withTestApp { app in
            let setupID = "a12_staff_setup"
            _ = try await arInsertSetup(id: setupID, on: app)
            let staff = try await arInsertUser(username: "a12_staff", role: "instructor", on: app)
            try await arEnrollStudentInTestCourse(staff, on: app)
            let sub = try await arInsertSubmission(
                id: "a12_staff_sub", testSetupID: setupID, userID: try staff.requireID(), on: app)
            try await markRetested(sub, on: app)
            try await ingest(
                collection(try sub.requireID(), setupID: setupID, passed: true), for: sub, receivedAt: t0,
                on: app)
            #expect(try await holder("trailblazer", setupID: setupID, on: app) == nil)
        }
    }

    /// Two results with the same time: the earlier submission is fastest. The
    /// later one has the smaller submission id, so only the submit time can
    /// decide.
    @Test func aTieOnTimeGivesFastestToTheEarlierSubmission() async throws {
        try await withTestApp { app in
            let setupID = "a12_ftie_setup"
            let setup = try await arInsertSetup(id: setupID, on: app)
            let early = try await student("a12_ftie_z", setupID: setupID, submittedAt: t0, on: app)
            let late = try await student(
                "a12_ftie_a", setupID: setupID, submittedAt: t0.addingTimeInterval(60), on: app)
            for sub in [late, early] {
                try await store(
                    collection(try sub.requireID(), setupID: setupID, passed: true, executionTimeMs: 50), for: sub,
                    receivedAt: t0, on: app)
            }
            try await recompute(setup, on: app)
            let record = try #require(try await holder("speed_champion", setupID: setupID, on: app))
            #expect(record.submissionID == early.id)
            #expect(record.metricValue == 50)
        }
    }

    /// Fewest attempts goes to the smaller attempt number, not to the earlier
    /// submission, and its metric is that attempt number.
    @Test func fewestAttemptsGoesToTheSmallerAttemptNumber() async throws {
        try await withTestApp { app in
            let setupID = "a12_few_setup"
            let setup = try await arInsertSetup(id: setupID, on: app)
            let many = try await student("a12_many", setupID: setupID, submittedAt: t0, attemptNumber: 3, on: app)
            let few = try await student(
                "a12_few", setupID: setupID, submittedAt: t0.addingTimeInterval(60), attemptNumber: 2, on: app)
            for sub in [many, few] {
                try await store(
                    collection(try sub.requireID(), setupID: setupID, passed: true), for: sub, receivedAt: t0, on: app)
            }
            try await recompute(setup, on: app)
            let record = try #require(try await holder("minimalist", setupID: setupID, on: app))
            #expect(record.submissionID == few.id)
            #expect(record.metricValue == 2)
        }
    }

    /// A submission with no submit time counts as the latest, so it is never
    /// first to solve ahead of a submission with a time.
    @Test func aSubmissionWithoutASubmitTimeIsNotFirstToSolve() async throws {
        try await withTestApp { app in
            let setupID = "a12_nsub_setup"
            let setup = try await arInsertSetup(id: setupID, on: app)
            let timed = try await student(
                "a12_nsub_timed", setupID: setupID, submittedAt: t0.addingTimeInterval(3600), on: app)
            let untimed = try await student("a12_nsub_none", setupID: setupID, submittedAt: t0, on: app)
            untimed.submittedAt = nil
            try await untimed.update(on: app.db)
            let stored = try #require(try await APISubmission.find(untimed.requireID(), on: app.db))
            try #require(stored.submittedAt == nil)
            for sub in [timed, untimed] {
                try await store(
                    collection(try sub.requireID(), setupID: setupID, passed: true), for: sub, receivedAt: t0, on: app)
            }
            try await recompute(setup, on: app)
            #expect(try await holder("trailblazer", setupID: setupID, on: app)?.submissionID == timed.id)
        }
    }

    /// A validation run by an enrolled student is not a student submission, so
    /// it holds no record, even when it is the earliest full mark.
    @Test func onlyAStudentSubmissionHoldsARecord() async throws {
        try await withTestApp { app in
            let setupID = "a12_kind_setup"
            let setup = try await arInsertSetup(id: setupID, on: app)
            let validation = try await student("a12_kind_val", setupID: setupID, submittedAt: t0, on: app)
            validation.kind = APISubmission.Kind.validation
            try await validation.update(on: app.db)
            let real = try await student(
                "a12_kind_real", setupID: setupID, submittedAt: t0.addingTimeInterval(60), on: app)
            for sub in [validation, real] {
                try await store(
                    collection(try sub.requireID(), setupID: setupID, passed: true), for: sub, receivedAt: t0, on: app)
            }
            try await recompute(setup, on: app)
            #expect(try await holder("trailblazer", setupID: setupID, on: app)?.submissionID == real.id)
        }
    }

    /// The recompute writes the metric when it makes the record, and updates
    /// it when the holder stays the same but its time changes.
    @Test func theHolderKeepsTheRecordAndItsMetricFollowsItsLatestResult() async throws {
        try await withTestApp { app in
            let setupID = "a12_metric_setup"
            let setup = try await arInsertSetup(id: setupID, on: app)
            let sub = try await student("a12_metric", setupID: setupID, submittedAt: t0, on: app)
            let id = try sub.requireID()
            try await store(
                collection(id, setupID: setupID, passed: true, executionTimeMs: 80), for: sub, receivedAt: t0, on: app)
            try await recompute(setup, on: app)
            #expect(try await holder("speed_champion", setupID: setupID, on: app)?.metricValue == 80)

            try await store(
                collection(id, setupID: setupID, passed: true, executionTimeMs: 50), for: sub,
                receivedAt: t0.addingTimeInterval(60), on: app)
            try await recompute(setup, on: app)
            let record = try #require(try await holder("speed_champion", setupID: setupID, on: app))
            #expect(record.submissionID == id)
            #expect(record.metricValue == 50)
        }
    }

    /// The record moves from one submission to a later submission of the same
    /// student when the first one no longer has full marks.
    @Test func aRecordMovesToTheSameStudentsOtherSubmission() async throws {
        try await withTestApp { app in
            let setupID = "a12_move_setup"
            let setup = try await arInsertSetup(id: setupID, on: app)
            let first = try await student("a12_move", setupID: setupID, submittedAt: t0, on: app)
            let userID = try #require(first.userID)
            try await store(
                collection(try first.requireID(), setupID: setupID, passed: true), for: first, receivedAt: t0, on: app)
            try await recompute(setup, on: app)
            #expect(try await holder("trailblazer", setupID: setupID, on: app)?.submissionID == first.id)

            let second = try await arInsertSubmission(
                id: "a12_move_sub2", testSetupID: setupID, userID: userID, attemptNumber: 2, on: app)
            second.submittedAt = t0.addingTimeInterval(60)
            try await second.update(on: app.db)
            try await store(
                collection(try second.requireID(), setupID: setupID, passed: true), for: second,
                receivedAt: t0.addingTimeInterval(60), on: app)
            try await store(
                collection(try first.requireID(), setupID: setupID, passed: false), for: first,
                receivedAt: t0.addingTimeInterval(120), on: app)
            try await recompute(setup, on: app)
            let record = try #require(try await holder("trailblazer", setupID: setupID, on: app))
            #expect(record.userID == userID)
            #expect(record.submissionID == "a12_move_sub2")
        }
    }

    /// A full mark whose stored collection cannot be read has no time. It
    /// never holds fastest, so a submission with a real time keeps it.
    @Test func aResultWithNoReadableTimeNeverHoldsFastest() async throws {
        try await withTestApp { app in
            let setupID = "a12_notime_setup"
            let setup = try await arInsertSetup(id: setupID, on: app)
            let unread = try await student("a12_notime", setupID: setupID, submittedAt: t0, on: app)
            let timed = try await student(
                "a12_timed", setupID: setupID, submittedAt: t0.addingTimeInterval(60), on: app)
            try await store(
                collection(try timed.requireID(), setupID: setupID, passed: true, executionTimeMs: 80), for: timed,
                receivedAt: t0, on: app)
            let result = APIResult(id: "res_a12_notime", submissionID: try unread.requireID())
            try await result.saveWithCollection(json: "{}", on: app.db)
            result.earnedPoints = 1
            result.totalPoints = 1
            result.receivedAt = t0
            try await result.update(on: app.db)

            try await recompute(setup, on: app)
            let record = try #require(try await holder("speed_champion", setupID: setupID, on: app))
            #expect(record.submissionID == timed.id)
            #expect(record.metricValue == 80)
        }
    }

    /// With first to solve and fewest attempts turned off, fastest is the only
    /// record left. The recompute still reads the run times for it.
    @Test func fastestAloneStillGetsItsHolder() async throws {
        try await withTestApp { app in
            let setupID = "a12_alone_setup"
            let setup = try await arInsertSetup(
                id: setupID,
                manifest: """
                    {"schemaVersion":1,"requiredFiles":[],"testSuites":[{"tier":"public","script":"test.sh"}],\
                    "timeLimitSeconds":10,"makefile":null,"disabledBuiltInAwardIDs":["trailblazer","minimalist"]}
                    """,
                on: app)
            let sub = try await student("a12_alone", setupID: setupID, submittedAt: t0, on: app)
            try await store(
                collection(try sub.requireID(), setupID: setupID, passed: true, executionTimeMs: 70), for: sub,
                receivedAt: t0, on: app)
            try await recompute(setup, on: app)
            let record = try #require(try await holder("speed_champion", setupID: setupID, on: app))
            #expect(record.submissionID == sub.id)
            #expect(record.metricValue == 70)
            #expect(try await holder("trailblazer", setupID: setupID, on: app) == nil)
        }
    }
}
