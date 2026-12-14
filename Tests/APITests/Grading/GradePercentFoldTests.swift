// Tests/APITests/Grading/GradePercentFoldTests.swift
//
// The SQL grade folds (`GradePercentSQL`) must give the number that
// `bestGradePercent(of:)` gives over the same rows. That includes the rule of
// `GradePercent.of` that only a full mark reads 100: an aggregate that rounded
// the best raw fraction read 199 of 200 points as 100.

import Core
import Fluent
import Foundation
import Testing
import Vapor

@testable import APIServer

@Suite(.serialized) struct GradePercentFoldTests {

    @Test(arguments: [
        (199.0, 200.0), (200.0, 200.0), (87.5, 100.0), (0.0, 10.0), (1.0, 3.0), (2.0, 3.0), (999.0, 1000.0),
        (210.0, 200.0),
    ])
    func foldOfOneRowMatchesGradePercent(earned: Double, total: Double) throws {
        let raw = earned / total * 100
        let full = GradePercent.isFullMark(earned: earned, total: total)
        let folded = GradePercentSQL.percent(bestFull: full ? raw : nil, bestPartial: full ? nil : raw)
        #expect(folded == GradePercent.of(earned: earned, total: total))
    }

    @Test func foldTakesTheHigherOfFullAndPartial() {
        #expect(GradePercentSQL.percent(bestFull: 100, bestPartial: 99.6) == 100)
        #expect(GradePercentSQL.percent(bestFull: nil, bestPartial: 99.6) == 99)
        #expect(GradePercentSQL.percent(bestFull: nil, bestPartial: nil) == nil)
    }

    /// Sets a result's grade columns directly, after the write path stamped
    /// them from the collection.
    private func setGradeColumns(
        _ result: APIResult, earned: Double?, total: Double?, pass: Int?, tests: Int?, on app: Application
    ) async throws {
        result.earnedPoints = earned
        result.totalPoints = total
        result.passCount = pass
        result.totalTests = tests
        try await result.save(on: app.db)
    }

    @Test func everyAggregateAgreesWithTheSwiftFold() async throws {
        try await withTestApp { app in
            _ = try await wrInsertSetup(id: "fold_setup", on: app)
            let almost = try await makeTestUser(on: app, username: "fold_almost").requireID()
            let full = try await makeTestUser(on: app, username: "fold_full").requireID()
            let legacy = try await makeTestUser(on: app, username: "fold_legacy").requireID()

            // 199 of 200 points, twice: reads 99, not 100.
            for (index, id) in ["fold_a1", "fold_a2"].enumerated() {
                _ = try await wrInsertSubmission(
                    id: id, testSetupID: "fold_setup", userID: almost, attemptNumber: index + 1, on: app)
                let result = try await wrInsertResult(submissionID: id, on: app)
                try await setGradeColumns(result, earned: 199, total: 200, pass: nil, tests: nil, on: app)
            }
            // 87.5 % and a full mark: reads 100.
            _ = try await wrInsertSubmission(id: "fold_f1", testSetupID: "fold_setup", userID: full, on: app)
            let partial = try await wrInsertResult(submissionID: "fold_f1", on: app)
            try await setGradeColumns(partial, earned: 87.5, total: 100, pass: nil, tests: nil, on: app)
            let complete = try await wrInsertResult(submissionID: "fold_f1", source: "browser", on: app)
            try await setGradeColumns(complete, earned: 200, total: 200, pass: nil, tests: nil, on: app)
            // A result with no grade columns: graded from its collection, 1 of 2.
            _ = try await wrInsertSubmission(id: "fold_l1", testSetupID: "fold_setup", userID: legacy, on: app)
            let old = try await wrInsertResult(
                submissionID: "fold_l1",
                outcomes: [wrMakeOutcome(name: "t1", status: .pass), wrMakeOutcome(name: "t2", status: .fail)],
                on: app)
            try await setGradeColumns(old, earned: nil, total: nil, pass: nil, tests: nil, on: app)

            let students = [almost, full, legacy]
            let byPair = try await bestGradePercentByStudentAndSetup(
                setupIDs: ["fold_setup"], studentIDs: students, on: app.db)
            #expect(byPair[StudentSetupKey(userID: almost, setupID: "fold_setup")] == 99)
            #expect(byPair[StudentSetupKey(userID: full, setupID: "fold_setup")] == 100)
            #expect(byPair[StudentSetupKey(userID: legacy, setupID: "fold_setup")] == 50)

            // The reference: the Swift fold over the same rows.
            for student in students {
                let submissionIDs = try await APISubmission.query(on: app.db)
                    .filter(\.$userID == student).all().compactMap(\.id)
                let summaries = try await gradeSummariesBySubmissionID(for: submissionIDs, on: app.db)
                let reference = summaries.values.compactMap { bestGradePercent(of: $0) }.max()
                #expect(byPair[StudentSetupKey(userID: student, setupID: "fold_setup")] == reference)
            }

            // The roster and the dashboard use the same fold. Neither reads
            // a column-less row, as before.
            let roster = try await bestGradePercentByStudent(
                setupID: "fold_setup", studentIDs: students, on: app.db)
            #expect(roster[almost] == 99)
            #expect(roster[full] == 100)
            let dashboard = try await studentBestGradePercentBySetup(
                userID: almost, setupIDs: ["fold_setup"], on: app.db)
            #expect(dashboard["fold_setup"] == 99)
        }
    }

    /// Adds one submission with one result, and sets the result's grade
    /// columns. With all four columns nil, the result is a legacy row, graded
    /// from its collection of `outcomes`.
    private func addRun(
        _ id: String, setup: String, user: UUID, kind: String = APISubmission.Kind.student,
        earned: Double?, total: Double?, outcomes: [TestOutcome] = [], on app: Application
    ) async throws {
        let submission = APISubmission(
            id: id, testSetupID: setup, zipPath: app.submissionsDirectory + "\(id).py",
            attemptNumber: 1, status: "complete", userID: user, kind: kind)
        try await submission.save(on: app.db)
        let result = try await wrInsertResult(submissionID: id, outcomes: outcomes, on: app)
        try await setGradeColumns(result, earned: earned, total: total, pass: nil, tests: nil, on: app)
    }

    @Test func pairFoldTakesTheBestRowOfEachKind() async throws {
        try await withTestApp { app in
            _ = try await wrInsertSetup(id: "fold_best", on: app)
            let partials = try await makeTestUser(on: app, username: "fold_partials").requireID()
            let fulls = try await makeTestUser(on: app, username: "fold_fulls").requireID()

            // Two partial rows: the best is 75, not 50.
            try await addRun("fold_p1", setup: "fold_best", user: partials, earned: 50, total: 100, on: app)
            try await addRun("fold_p2", setup: "fold_best", user: partials, earned: 75, total: 100, on: app)
            // Two full-mark rows and one partial row: the best is 105, not 100.
            try await addRun("fold_x1", setup: "fold_best", user: fulls, earned: 200, total: 200, on: app)
            try await addRun("fold_x2", setup: "fold_best", user: fulls, earned: 210, total: 200, on: app)
            try await addRun("fold_x3", setup: "fold_best", user: fulls, earned: 150, total: 200, on: app)

            let byPair = try await bestGradePercentByStudentAndSetup(
                setupIDs: ["fold_best"], studentIDs: [partials, fulls], on: app.db)
            #expect(
                byPair == [
                    StudentSetupKey(userID: partials, setupID: "fold_best"): 75,
                    StudentSetupKey(userID: fulls, setupID: "fold_best"): 105,
                ])
        }
    }

    @Test func pairFoldReadsOnlyStudentRunsOfTheRequestedStudentsAndSetups() async throws {
        try await withTestApp { app in
            _ = try await wrInsertSetup(id: "fold_scope", on: app)
            _ = try await wrInsertSetup(id: "fold_scope_out", on: app)
            let student = try await makeTestUser(on: app, username: "fold_scope_student").requireID()
            let other = try await makeTestUser(on: app, username: "fold_scope_other").requireID()

            // The student's own run: 50%.
            try await addRun("fold_s1", setup: "fold_scope", user: student, earned: 1, total: 2, on: app)
            // Each piece of noise grades 100%, so a fold that admits any one
            // of them reports a higher best or an extra pair.
            try await addRun(
                "fold_s_validation", setup: "fold_scope", user: student,
                kind: APISubmission.Kind.validation, earned: 2, total: 2, on: app)
            try await addRun("fold_s_out", setup: "fold_scope_out", user: student, earned: 2, total: 2, on: app)
            try await addRun("fold_s_other", setup: "fold_scope", user: other, earned: 2, total: 2, on: app)

            let byPair = try await bestGradePercentByStudentAndSetup(
                setupIDs: ["fold_scope"], studentIDs: [student], on: app.db)
            #expect(byPair == [StudentSetupKey(userID: student, setupID: "fold_scope"): 50])

            // No setup or no student: an empty read, not a query error.
            let noSetups = try await bestGradePercentByStudentAndSetup(
                setupIDs: [], studentIDs: [student], on: app.db)
            #expect(noSetups.isEmpty)
            let noStudents = try await bestGradePercentByStudentAndSetup(
                setupIDs: ["fold_scope"], studentIDs: [], on: app.db)
            #expect(noStudents.isEmpty)
        }
    }

    @Test func legacyRowsJoinTheColumnFold() async throws {
        try await withTestApp { app in
            _ = try await wrInsertSetup(id: "fold_legacy", on: app)
            let mixed = try await makeTestUser(on: app, username: "fold_mixed").requireID()
            let zero = try await makeTestUser(on: app, username: "fold_zero").requireID()
            let staff = try await makeTestUser(on: app, username: "fold_staff_run").requireID()
            let halfPass = [wrMakeOutcome(name: "t1", status: .pass), wrMakeOutcome(name: "t2", status: .fail)]
            let allFail = [wrMakeOutcome(name: "t1", status: .fail), wrMakeOutcome(name: "t2", status: .fail)]

            // A full mark in the columns and a legacy row at 50% in one pair: 100.
            try await addRun("fold_m1", setup: "fold_legacy", user: mixed, earned: 200, total: 200, on: app)
            try await addRun(
                "fold_m2", setup: "fold_legacy", user: mixed, earned: nil, total: nil, outcomes: halfPass,
                on: app)
            // A legacy row with no test passed: a best of 0 is kept.
            try await addRun(
                "fold_z1", setup: "fold_legacy", user: zero, earned: nil, total: nil, outcomes: allFail,
                on: app)
            // A legacy row at 50%, and a validation run at 100% that the
            // legacy read must not count either.
            try await addRun(
                "fold_v1", setup: "fold_legacy", user: staff, earned: nil, total: nil, outcomes: halfPass,
                on: app)
            try await addRun(
                "fold_v_validation", setup: "fold_legacy", user: staff, kind: APISubmission.Kind.validation,
                earned: 2, total: 2, on: app)

            let byPair = try await bestGradePercentByStudentAndSetup(
                setupIDs: ["fold_legacy"], studentIDs: [mixed, zero, staff], on: app.db)
            #expect(
                byPair == [
                    StudentSetupKey(userID: mixed, setupID: "fold_legacy"): 100,
                    StudentSetupKey(userID: zero, setupID: "fold_legacy"): 0,
                    StudentSetupKey(userID: staff, setupID: "fold_legacy"): 50,
                ])
        }
    }
}
