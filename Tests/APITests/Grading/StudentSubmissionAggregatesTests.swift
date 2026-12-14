// Tests/APITests/Grading/StudentSubmissionAggregatesTests.swift
//
// Direct tests for the dashboard's SQL-side aggregation (#1382 item 2):
// latest-pick + count, the best-percent fold (both grade branches, the
// half-away-from-zero boundary, the nil-columns row), and the scoping rules
// (other users, validation runs, out-of-scope setups). These run the real
// SQL on Postgres.

import Core
import Fluent
import Foundation
import Testing
import VaporTesting

@testable import APIServer

@Suite struct StudentSubmissionAggregatesTests {

    @Test func summaryPicksLatestAndCountsPerSetup() async throws {
        try await withTestApp(prefix: "chickadee-agg") { app in
            _ = try await loginUser(username: "student1", password: "pass", role: "student", on: app)
            let user = try await wrStudentUser(on: app)
            let userID = try user.requireID()
            _ = try await loginUser(
                username: "student2", password: "pass", role: "student", on: app)
            let other = try #require(
                try await APIUser.query(on: app.db).filter(\.$username == "student2").first())
            let otherID = try other.requireID()

            try await wrInsertSetup(id: "agg_a", on: app)
            try await wrInsertSetup(id: "agg_b", on: app)
            try await wrInsertSubmission(
                id: "agg_a1", testSetupID: "agg_a", userID: userID, attemptNumber: 1, on: app)
            try await wrInsertSubmission(
                id: "agg_a2", testSetupID: "agg_a", userID: userID, attemptNumber: 2, on: app)
            try await wrInsertSubmission(
                id: "agg_b1", testSetupID: "agg_b", userID: userID, attemptNumber: 1, on: app)
            // Noise the aggregate must ignore: another user's attempt, a
            // validation run, and a setup outside the requested scope.
            try await wrInsertSubmission(
                id: "agg_other", testSetupID: "agg_a", userID: otherID, attemptNumber: 1, on: app)
            let validation = APISubmission(
                id: "agg_validation", testSetupID: "agg_a",
                zipPath: app.submissionsDirectory + "agg_validation.py",
                attemptNumber: 3, userID: userID, kind: APISubmission.Kind.validation)
            try await validation.save(on: app.db)
            try await wrInsertSetup(id: "agg_out", on: app)
            try await wrInsertSubmission(
                id: "agg_out1", testSetupID: "agg_out", userID: userID, attemptNumber: 1, on: app)

            let summary = try await studentSubmissionSummaryBySetup(
                userID: userID, setupIDs: ["agg_a", "agg_b"], on: app.db)

            #expect(summary.count == 2)
            #expect(summary["agg_a"]?.latestSubmissionID == "agg_a2")
            #expect(summary["agg_a"]?.submissionCount == 2)
            #expect(summary["agg_b"]?.latestSubmissionID == "agg_b1")
            #expect(summary["agg_b"]?.submissionCount == 1)
        }
    }

    @Test func summaryIsEmptyForNoSetupsOrNoSubmissions() async throws {
        try await withTestApp(prefix: "chickadee-agg") { app in
            _ = try await loginUser(username: "student1", password: "pass", role: "student", on: app)
            let user = try await wrStudentUser(on: app)
            let userID = try user.requireID()

            let empty = try await studentSubmissionSummaryBySetup(
                userID: userID, setupIDs: [], on: app.db)
            #expect(empty.isEmpty)

            try await wrInsertSetup(id: "agg_none", on: app)
            let none = try await studentSubmissionSummaryBySetup(
                userID: userID, setupIDs: ["agg_none"], on: app.db)
            #expect(none.isEmpty)
        }
    }

    @Test func bestPercentTakesMaxAcrossAttemptsAndSources() async throws {
        try await withTestApp(prefix: "chickadee-agg") { app in
            _ = try await loginUser(username: "student1", password: "pass", role: "student", on: app)
            let user = try await wrStudentUser(on: app)
            let userID = try user.requireID()

            try await wrInsertSetup(id: "agg_best", on: app)
            try await wrInsertSubmission(
                id: "agg_best1", testSetupID: "agg_best", userID: userID, attemptNumber: 1, on: app)
            // Browser result 3/4 = 75%, worker regrade 1/4 = 25%: best is 75.
            try await wrInsertResult(
                submissionID: "agg_best1",
                outcomes: [
                    wrMakeOutcome(name: "t1", status: .pass),
                    wrMakeOutcome(name: "t2", status: .pass),
                    wrMakeOutcome(name: "t3", status: .pass),
                    wrMakeOutcome(name: "t4", status: .fail),
                ],
                source: "browser", on: app)
            try await wrInsertResult(
                submissionID: "agg_best1",
                outcomes: [
                    wrMakeOutcome(name: "t1", status: .pass),
                    wrMakeOutcome(name: "t2", status: .fail),
                    wrMakeOutcome(name: "t3", status: .fail),
                    wrMakeOutcome(name: "t4", status: .fail),
                ],
                source: "worker", on: app)
            // A second attempt at 2/4 = 50% must not displace attempt 1's 75.
            try await wrInsertSubmission(
                id: "agg_best2", testSetupID: "agg_best", userID: userID, attemptNumber: 2, on: app)
            try await wrInsertResult(
                submissionID: "agg_best2",
                outcomes: [
                    wrMakeOutcome(name: "t1", status: .pass),
                    wrMakeOutcome(name: "t2", status: .pass),
                    wrMakeOutcome(name: "t3", status: .fail),
                    wrMakeOutcome(name: "t4", status: .fail),
                ], on: app)

            let best = try await studentBestGradePercentBySetup(
                userID: userID, setupIDs: ["agg_best"], on: app.db)
            #expect(best == ["agg_best": 75])
        }
    }

    @Test func bestPercentPrefersWeightedBranchAndRoundsHalfAwayFromZero() async throws {
        try await withTestApp(prefix: "chickadee-agg") { app in
            _ = try await loginUser(username: "student1", password: "pass", role: "student", on: app)
            let user = try await wrStudentUser(on: app)
            let userID = try user.requireID()

            try await wrInsertSetup(id: "agg_weighted", on: app)
            try await wrInsertSubmission(
                id: "agg_w1", testSetupID: "agg_weighted", userID: userID, attemptNumber: 1, on: app)
            // Weighted 7/8 points = 87.5 → rounds to 88, and the weighted
            // branch wins over the row's own 1/4 pass count (25%).
            let weighted = APIResult(id: "agg_res_w", submissionID: "agg_w1", source: "worker")
            try await weighted.saveWithCollection(
                json: #"{"submissionID":"agg_w1","earnedPoints":7,"totalPoints":8,"passCount":1,"totalTests":4}"#,
                on: app.db)

            let best = try await studentBestGradePercentBySetup(
                userID: userID, setupIDs: ["agg_weighted"], on: app.db)
            #expect(best == ["agg_weighted": 88])
        }
    }

    @Test func bestPercentReadsOnlyThisStudentsOwnRunsOnTheRequestedSetups() async throws {
        try await withTestApp(prefix: "chickadee-agg") { app in
            _ = try await loginUser(username: "student1", password: "pass", role: "student", on: app)
            let userID = try await wrStudentUser(on: app).requireID()
            _ = try await loginUser(username: "student2", password: "pass", role: "student", on: app)
            let other = try #require(
                try await APIUser.query(on: app.db).filter(\.$username == "student2").first())
            let otherID = try other.requireID()

            // The student's own run: 1/2 = 50%.
            try await wrInsertSetup(id: "agg_scope", on: app)
            try await wrInsertSubmission(
                id: "agg_scope1", testSetupID: "agg_scope", userID: userID, attemptNumber: 1, on: app)
            try await wrInsertResult(submissionID: "agg_scope1", outcomes: passes(1, of: 2), on: app)
            // Each piece of noise grades 100%, so a fold that admits any one
            // of them reports a higher best or an extra setup.
            try await wrInsertSubmission(
                id: "agg_scope_other", testSetupID: "agg_scope", userID: otherID, attemptNumber: 1,
                on: app)
            try await wrInsertResult(submissionID: "agg_scope_other", outcomes: passes(2, of: 2), on: app)
            let validation = APISubmission(
                id: "agg_scope_validation", testSetupID: "agg_scope",
                zipPath: app.submissionsDirectory + "agg_scope_validation.py",
                attemptNumber: 2, userID: userID, kind: APISubmission.Kind.validation)
            try await validation.save(on: app.db)
            try await wrInsertResult(
                submissionID: "agg_scope_validation", outcomes: passes(2, of: 2), on: app)
            try await wrInsertSetup(id: "agg_scope_out", on: app)
            try await wrInsertSubmission(
                id: "agg_scope_out1", testSetupID: "agg_scope_out", userID: userID, attemptNumber: 1,
                on: app)
            try await wrInsertResult(submissionID: "agg_scope_out1", outcomes: passes(2, of: 2), on: app)

            let best = try await studentBestGradePercentBySetup(
                userID: userID, setupIDs: ["agg_scope"], on: app.db)
            #expect(best == ["agg_scope": 50])
        }
    }

    // MARK: - By-student variants (instructor roster, #1382 item 6)

    @Test func summaryByStudentPicksLatestAndCountsPerStudent() async throws {
        try await withTestApp(prefix: "chickadee-agg") { app in
            _ = try await loginUser(username: "student1", password: "pass", role: "student", on: app)
            let alice = try await wrStudentUser(on: app)
            let aliceID = try alice.requireID()
            _ = try await loginUser(username: "student2", password: "pass", role: "student", on: app)
            let bob = try #require(
                try await APIUser.query(on: app.db).filter(\.$username == "student2").first())
            let bobID = try bob.requireID()

            try await wrInsertSetup(id: "agg_roster", on: app)
            try await wrInsertSubmission(
                id: "agg_r_a1", testSetupID: "agg_roster", userID: aliceID, attemptNumber: 1, on: app)
            try await wrInsertSubmission(
                id: "agg_r_a2", testSetupID: "agg_roster", userID: aliceID, attemptNumber: 2, on: app)
            try await wrInsertSubmission(
                id: "agg_r_b1", testSetupID: "agg_roster", userID: bobID, attemptNumber: 1, on: app)
            // Noise: another setup's attempt must not leak into this roster.
            try await wrInsertSetup(id: "agg_roster_other", on: app)
            try await wrInsertSubmission(
                id: "agg_r_other", testSetupID: "agg_roster_other", userID: aliceID,
                attemptNumber: 3, on: app)

            let summary = try await submissionSummaryByStudent(
                setupID: "agg_roster", studentIDs: [aliceID, bobID], on: app.db)

            #expect(summary.count == 2)
            #expect(summary[aliceID]?.latestSubmissionID == "agg_r_a2")
            #expect(summary[aliceID]?.submissionCount == 2)
            #expect(summary[bobID]?.latestSubmissionID == "agg_r_b1")
            #expect(summary[bobID]?.submissionCount == 1)
        }
    }

    @Test func bestPercentByStudentReadsOnlyStudentRunsOnThisSetup() async throws {
        try await withTestApp(prefix: "chickadee-agg") { app in
            _ = try await loginUser(username: "student1", password: "pass", role: "student", on: app)
            let aliceID = try await wrStudentUser(on: app).requireID()

            // The student's own run on this setup: 1/2 = 50%.
            try await wrInsertSetup(id: "agg_roster_best", on: app)
            try await wrInsertSubmission(
                id: "agg_rb_a1", testSetupID: "agg_roster_best", userID: aliceID, attemptNumber: 1,
                on: app)
            try await wrInsertResult(submissionID: "agg_rb_a1", outcomes: passes(1, of: 2), on: app)
            // Noise at 100%: a validation run on this setup, and the same
            // student's run on another setup.
            let validation = APISubmission(
                id: "agg_rb_validation", testSetupID: "agg_roster_best",
                zipPath: app.submissionsDirectory + "agg_rb_validation.py",
                attemptNumber: 2, userID: aliceID, kind: APISubmission.Kind.validation)
            try await validation.save(on: app.db)
            try await wrInsertResult(
                submissionID: "agg_rb_validation", outcomes: passes(2, of: 2), on: app)
            try await wrInsertSetup(id: "agg_roster_best_other", on: app)
            try await wrInsertSubmission(
                id: "agg_rb_other", testSetupID: "agg_roster_best_other", userID: aliceID,
                attemptNumber: 1, on: app)
            try await wrInsertResult(submissionID: "agg_rb_other", outcomes: passes(2, of: 2), on: app)

            let best = try await bestGradePercentByStudent(
                setupID: "agg_roster_best", studentIDs: [aliceID], on: app.db)
            #expect(best == [aliceID: 50])
        }
    }

    @Test func bestPercentByStudentKeepsAnAllFailZero() async throws {
        try await withTestApp(prefix: "chickadee-agg") { app in
            _ = try await loginUser(username: "student1", password: "pass", role: "student", on: app)
            let user = try await wrStudentUser(on: app)
            let userID = try user.requireID()

            try await wrInsertSetup(id: "agg_roster_zero", on: app)
            try await wrInsertSubmission(
                id: "agg_rz1", testSetupID: "agg_roster_zero", userID: userID, attemptNumber: 1,
                on: app)
            try await wrInsertResult(
                submissionID: "agg_rz1",
                outcomes: [
                    wrMakeOutcome(name: "t1", status: .fail),
                    wrMakeOutcome(name: "t2", status: .fail),
                ], on: app)

            // Unlike the dashboard's by-setup fold (which hides a 0 behind its
            // sentinel), the roster fold admits 0 — an instructor sees "0%".
            let best = try await bestGradePercentByStudent(
                setupID: "agg_roster_zero", studentIDs: [userID], on: app.db)
            #expect(best == [userID: 0])
        }
    }

    @Test func bestPercentOmitsAnAllFailZero() async throws {
        try await withTestApp(prefix: "chickadee-agg") { app in
            _ = try await loginUser(username: "student1", password: "pass", role: "student", on: app)
            let user = try await wrStudentUser(on: app)
            let userID = try user.requireID()

            try await wrInsertSetup(id: "agg_zero", on: app)
            try await wrInsertSubmission(
                id: "agg_z1", testSetupID: "agg_zero", userID: userID, attemptNumber: 1, on: app)
            try await wrInsertResult(
                submissionID: "agg_z1",
                outcomes: [
                    wrMakeOutcome(name: "t1", status: .fail),
                    wrMakeOutcome(name: "t2", status: .fail),
                ], on: app)

            // A best of exactly 0 stays out of the map — the pre-aggregate
            // fold only admitted a grade above its 0 sentinel, so an all-fail
            // student shows no grade rather than "0%".
            let best = try await studentBestGradePercentBySetup(
                userID: userID, setupIDs: ["agg_zero"], on: app.db)
            #expect(best.isEmpty)
        }
    }

    @Test func bestPercentSkipsRowsWithNoGradeColumns() async throws {
        try await withTestApp(prefix: "chickadee-agg") { app in
            _ = try await loginUser(username: "student1", password: "pass", role: "student", on: app)
            let user = try await wrStudentUser(on: app)
            let userID = try user.requireID()

            try await wrInsertSetup(id: "agg_nograde", on: app)
            try await wrInsertSubmission(
                id: "agg_ng1", testSetupID: "agg_nograde", userID: userID, attemptNumber: 1, on: app)
            // A result whose blob carries no parseable grade leaves all four
            // columns nil; the fold reports no grade, matching
            // `APIResult.gradePercentValue`.
            let ungraded = APIResult(id: "agg_res_ng", submissionID: "agg_ng1", source: "worker")
            try await ungraded.saveWithCollection(json: "not json", on: app.db)

            let best = try await studentBestGradePercentBySetup(
                userID: userID, setupIDs: ["agg_nograde"], on: app.db)
            #expect(best.isEmpty)
        }
    }

    /// `total` outcomes, of which the first `passing` pass.
    private func passes(_ passing: Int, of total: Int) -> [TestOutcome] {
        (1...total).map { wrMakeOutcome(name: "t\($0)", status: $0 <= passing ? .pass : .fail) }
    }
}
