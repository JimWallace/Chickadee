// Tests/APITests/Grading/StudentSubmissionAggregatesTests.swift
//
// Direct tests for the dashboard's SQL-side aggregation (#1382 item 2):
// latest-pick + count, the best-percent fold (both grade branches, the
// half-away-from-zero boundary, the nil-columns row), and the scoping rules
// (other users, validation runs, out-of-scope setups). These run the real
// SQL on Postgres.
//
// The edge cases at the end came from the tests of the removed non-SQL
// fallbacks (#3165): newest time beats a higher attempt, a tie on time goes
// to the higher attempt, a partial mark of 199.5 of 200 reads 99, and an
// empty scope gives an empty map.

import Core
import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import APIServer

@Suite(.serialized) struct StudentSubmissionAggregatesTests {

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
            try await validationRun(
                "agg_validation", setup: "agg_a", user: userID, attempt: 3, on: app)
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
            try await validationRun(
                "agg_scope_validation", setup: "agg_scope", user: userID, attempt: 2, on: app)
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
            try await validationRun(
                "agg_rb_validation", setup: "agg_roster_best", user: aliceID, attempt: 2, on: app)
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

    /// A validation run (a staff run of the suite, not a student attempt).
    private func validationRun(
        _ id: String, setup: String, user: UUID, attempt: Int, on app: Application
    ) async throws {
        let run = APISubmission(
            id: id, testSetupID: setup, zipPath: app.submissionsDirectory + "\(id).py",
            attemptNumber: attempt, userID: user, kind: APISubmission.Kind.validation)
        try await run.save(on: app.db)
    }

    // MARK: - Edge cases (from the removed non-SQL fallbacks, #3165)

    /// Two students, "student1" and "student2".
    private func twoStudents(_ app: Application) async throws -> (UUID, UUID) {
        _ = try await loginUser(username: "student1", password: "pass", role: "student", on: app)
        _ = try await loginUser(username: "student2", password: "pass", role: "student", on: app)
        let first = try await wrStudentUser(on: app).requireID()
        let second = try #require(
            try await APIUser.query(on: app.db).filter(\.$username == "student2").first()
        ).requireID()
        return (first, second)
    }

    /// A student submission with a fixed `submitted_at`. The create
    /// timestamp is set on save, so the test writes its own time after.
    private func submission(
        _ id: String, setup: String, user: UUID, attempt: Int, at seconds: Double,
        kind: String = APISubmission.Kind.student, on app: Application
    ) async throws {
        let sub = APISubmission(
            id: id, testSetupID: setup, zipPath: app.submissionsDirectory + "\(id).py",
            attemptNumber: attempt, userID: user, kind: kind)
        try await sub.save(on: app.db)
        sub.submittedAt = Date(timeIntervalSince1970: seconds)
        try await sub.save(on: app.db)
    }

    private func outcomes(pass: Int, fail: Int) -> [TestOutcome] {
        (0..<pass).map { wrMakeOutcome(name: "p\($0)", status: .pass) }
            + (0..<fail).map { wrMakeOutcome(name: "f\($0)", status: .fail) }
    }

    // MARK: - Submission summaries

    /// The by-setup summary picks the newest `submitted_at`, breaks a tie on
    /// the higher attempt number, counts every student attempt, and ignores
    /// other students, validation runs and setups outside the scope.
    @Test func summaryBySetupPrefersTimeThenAttempt() async throws {
        try await withTestApp(prefix: "chickadee-agg") { app in
            let (me, other) = try await twoStudents(app)
            for setup in ["fb_a", "fb_b", "fb_out"] { try await wrInsertSetup(id: setup, on: app) }
            // fb_a: attempt 1 is newer than attempt 2, so time wins over attempt.
            try await submission("fb_a1", setup: "fb_a", user: me, attempt: 1, at: 2000, on: app)
            try await submission("fb_a2", setup: "fb_a", user: me, attempt: 2, at: 1000, on: app)
            // fb_b: two attempts at the same time; the higher attempt wins.
            try await submission("fb_b1", setup: "fb_b", user: me, attempt: 1, at: 3000, on: app)
            try await submission("fb_b2", setup: "fb_b", user: me, attempt: 2, at: 3000, on: app)
            // Noise: newer rows the summary must ignore.
            try await submission("fb_other", setup: "fb_a", user: other, attempt: 1, at: 9000, on: app)
            try await submission(
                "fb_val", setup: "fb_a", user: me, attempt: 3, at: 9000,
                kind: APISubmission.Kind.validation, on: app)
            try await submission("fb_out1", setup: "fb_out", user: me, attempt: 1, at: 9000, on: app)

            let loaded = try await studentSubmissionSummaryBySetup(
                userID: me, setupIDs: ["fb_a", "fb_b"], on: app.db)

            #expect(loaded.count == 2)
            #expect(loaded["fb_a"]?.latestSubmissionID == "fb_a1")
            #expect(loaded["fb_a"]?.submissionCount == 2)
            #expect(loaded["fb_b"]?.latestSubmissionID == "fb_b2")
            #expect(loaded["fb_b"]?.submissionCount == 2)
        }
    }

    /// The by-student summary picks each student's newest attempt, keeps
    /// that attempt's time, counts the attempts, and ignores other setups,
    /// validation runs and students outside the list.
    @Test func summaryByStudentPrefersTimeThenAttempt() async throws {
        try await withTestApp(prefix: "chickadee-agg") { app in
            let (alice, bob) = try await twoStudents(app)
            _ = try await loginUser(username: "student3", password: "pass", role: "student", on: app)
            let carol = try #require(
                try await APIUser.query(on: app.db).filter(\.$username == "student3").first()
            ).requireID()
            try await wrInsertSetup(id: "fb_roster", on: app)
            try await wrInsertSetup(id: "fb_roster_other", on: app)
            try await submission("fb_r_a1", setup: "fb_roster", user: alice, attempt: 1, at: 5000, on: app)
            try await submission("fb_r_a2", setup: "fb_roster", user: alice, attempt: 2, at: 4000, on: app)
            try await submission("fb_r_a3", setup: "fb_roster", user: alice, attempt: 3, at: 4500, on: app)
            try await submission("fb_r_b1", setup: "fb_roster", user: bob, attempt: 1, at: 1000, on: app)
            try await submission("fb_r_b2", setup: "fb_roster", user: bob, attempt: 2, at: 1000, on: app)
            // Noise: another setup, a validation run, a student not asked for.
            try await submission(
                "fb_r_x", setup: "fb_roster_other", user: alice, attempt: 4, at: 9000, on: app)
            try await submission(
                "fb_r_val", setup: "fb_roster", user: bob, attempt: 3, at: 9000,
                kind: APISubmission.Kind.validation, on: app)
            try await submission("fb_r_c1", setup: "fb_roster", user: carol, attempt: 1, at: 9000, on: app)

            let loaded = try await submissionSummaryByStudent(
                setupID: "fb_roster", studentIDs: [alice, bob], on: app.db)

            #expect(loaded.count == 2)
            #expect(loaded[alice]?.latestSubmissionID == "fb_r_a1")
            #expect(loaded[alice]?.latestSubmittedAt == Date(timeIntervalSince1970: 5000))
            #expect(loaded[alice]?.submissionCount == 3)
            #expect(loaded[bob]?.latestSubmissionID == "fb_r_b2")
            #expect(loaded[bob]?.latestSubmittedAt == Date(timeIntervalSince1970: 1000))
            #expect(loaded[bob]?.submissionCount == 2)
        }
    }

    // MARK: - Best grade percents

    /// The by-setup best grade keeps the best grade over every result of every
    /// attempt, drops a best of exactly 0, skips a result with no grade
    /// columns, and caps a partial mark at 99.
    @Test func bestBySetupCapsAPartialMarkAt99() async throws {
        try await withTestApp(prefix: "chickadee-agg") { app in
            let (me, other) = try await twoStudents(app)
            for setup in ["fb_best", "fb_zero", "fb_nograde", "fb_cap", "fb_none"] {
                try await wrInsertSetup(id: setup, on: app)
            }
            // fb_best: 1/4 then 3/4 on attempt 1, 2/4 on attempt 2. Best is 75.
            try await submission("fb_best1", setup: "fb_best", user: me, attempt: 1, at: 1000, on: app)
            try await wrInsertResult(submissionID: "fb_best1", outcomes: outcomes(pass: 1, fail: 3), on: app)
            try await wrInsertResult(
                submissionID: "fb_best1", outcomes: outcomes(pass: 3, fail: 1), source: "browser", on: app)
            try await submission("fb_best2", setup: "fb_best", user: me, attempt: 2, at: 2000, on: app)
            try await wrInsertResult(submissionID: "fb_best2", outcomes: outcomes(pass: 2, fail: 2), on: app)
            // Another student's 4/4 on the same setup must not count.
            try await submission("fb_best_o", setup: "fb_best", user: other, attempt: 1, at: 1000, on: app)
            try await wrInsertResult(submissionID: "fb_best_o", outcomes: outcomes(pass: 4, fail: 0), on: app)
            // fb_zero: an all-fail result. The dashboard shows no grade.
            try await submission("fb_zero1", setup: "fb_zero", user: me, attempt: 1, at: 1000, on: app)
            try await wrInsertResult(submissionID: "fb_zero1", outcomes: outcomes(pass: 0, fail: 2), on: app)
            // fb_nograde: a result with no parseable grade.
            try await submission("fb_ng1", setup: "fb_nograde", user: me, attempt: 1, at: 1000, on: app)
            try await APIResult(id: "fb_res_ng", submissionID: "fb_ng1", source: "worker")
                .saveWithCollection(json: "not json", on: app.db)
            // fb_cap: 199.5 of 200 points rounds to 100, but a partial mark reads 99.
            try await submission("fb_cap1", setup: "fb_cap", user: me, attempt: 1, at: 1000, on: app)
            try await APIResult(id: "fb_res_cap", submissionID: "fb_cap1", source: "worker")
                .saveWithCollection(
                    json:
                        #"{"submissionID":"fb_cap1","earnedPoints":199.5,"totalPoints":200,"passCount":3,"totalTests":4}"#,
                    on: app.db)
            // fb_none: no submission at all.

            let scope = ["fb_best", "fb_zero", "fb_nograde", "fb_cap", "fb_none"]
            let loaded = try await studentBestGradePercentBySetup(
                userID: me, setupIDs: scope, on: app.db)
            #expect(loaded == ["fb_best": 75, "fb_cap": 99])
        }
    }

    /// The by-student best grade keeps an all-fail 0, takes each student's best
    /// across attempts, and leaves out a student with no gradeable result.
    @Test func bestByStudentKeepsZeroAndSkipsNoResult() async throws {
        try await withTestApp(prefix: "chickadee-agg") { app in
            let (alice, bob) = try await twoStudents(app)
            _ = try await loginUser(username: "student3", password: "pass", role: "student", on: app)
            let carol = try #require(
                try await APIUser.query(on: app.db).filter(\.$username == "student3").first()
            ).requireID()
            try await wrInsertSetup(id: "fb_rbest", on: app)
            try await wrInsertSetup(id: "fb_rbest_other", on: app)
            // Alice: 1/2 then 2/2 across two attempts. Best is 100.
            try await submission("fb_rb_a1", setup: "fb_rbest", user: alice, attempt: 1, at: 1000, on: app)
            try await wrInsertResult(submissionID: "fb_rb_a1", outcomes: outcomes(pass: 1, fail: 1), on: app)
            try await submission("fb_rb_a2", setup: "fb_rbest", user: alice, attempt: 2, at: 2000, on: app)
            try await wrInsertResult(submissionID: "fb_rb_a2", outcomes: outcomes(pass: 2, fail: 0), on: app)
            // Bob: all fail. The roster shows 0.
            try await submission("fb_rb_b1", setup: "fb_rbest", user: bob, attempt: 1, at: 1000, on: app)
            try await wrInsertResult(submissionID: "fb_rb_b1", outcomes: outcomes(pass: 0, fail: 3), on: app)
            // Bob's 3/3 on another setup must not count here.
            try await submission(
                "fb_rb_bx", setup: "fb_rbest_other", user: bob, attempt: 1, at: 1000, on: app)
            try await wrInsertResult(submissionID: "fb_rb_bx", outcomes: outcomes(pass: 3, fail: 0), on: app)
            // Carol: a submission with no result. She is absent.
            try await submission("fb_rb_c1", setup: "fb_rbest", user: carol, attempt: 1, at: 1000, on: app)

            let students = [alice, bob, carol]
            let loaded = try await bestGradePercentByStudent(
                setupID: "fb_rbest", studentIDs: students, on: app.db)
            #expect(loaded == [alice: 100, bob: 0])
        }
    }

    /// With no submission in scope, all four loaders give an empty map.
    @Test func loadersAreEmptyWithNoSubmissions() async throws {
        try await withTestApp(prefix: "chickadee-agg") { app in
            let (me, _) = try await twoStudents(app)
            try await wrInsertSetup(id: "fb_empty", on: app)

            let bySetup = try await studentBestGradePercentBySetup(
                userID: me, setupIDs: ["fb_empty"], on: app.db)
            #expect(bySetup.isEmpty)
            let byStudent = try await bestGradePercentByStudent(
                setupID: "fb_empty", studentIDs: [me], on: app.db)
            #expect(byStudent.isEmpty)
            let summary = try await studentSubmissionSummaryBySetup(
                userID: me, setupIDs: ["fb_empty"], on: app.db)
            #expect(summary.isEmpty)
            let roster = try await submissionSummaryByStudent(
                setupID: "fb_empty", studentIDs: [me], on: app.db)
            #expect(roster.isEmpty)
        }
    }
}
