// Tests/APITests/Grading/GradeSummaryLoaderTests.swift
//
// #1157: the blob-free grade loader must agree exactly with the full-row
// loader's folds — including for legacy rows whose denormalized grade
// columns are all nil and whose grade only exists inside collection_json.

import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import APIServer
@testable import Core

@Suite(.serialized) final class GradeSummaryLoaderTests {

    let app: Application

    init() async throws {
        self.app = try await makeTestApp(prefix: "chickadee-gradesum")
    }

    private func seedSubmission(id: String) async throws {
        let setupID = "setup_gradesum"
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
            status: SubmissionStatus.complete.rawValue
        )
        try await sub.save(on: app.db)
    }

    private func collectionJSON(pass: Int, total: Int) -> String {
        """
        {"submissionID":"x","testSetupID":"setup_gradesum","attemptNumber":1,\
        "buildStatus":"passed","outcomes":[],"totalTests":\(total),"passCount":\(pass),\
        "failCount":\(total - pass),"errorCount":0,"timeoutCount":0,"executionTimeMs":10,\
        "runnerVersion":"shell-runner/1.0","timestamp":"2026-01-01T00:00:00Z"}
        """
    }

    @Test func summariesMatchFullRowFolds() async throws {
        try await withApp(app) { _ in
            try await seedSubmission(id: "sub_gs1")
            // Two results: browser 100 %, then a lower worker regrade.
            try await APIResult(
                id: "res_gs1a", submissionID: "sub_gs1", source: "browser"
            ).saveWithCollection(json: collectionJSON(pass: 4, total: 4), on: app.db)
            try await APIResult(
                id: "res_gs1b", submissionID: "sub_gs1", source: "worker"
            ).saveWithCollection(json: collectionJSON(pass: 3, total: 4), on: app.db)

            let viaSummaries = try await bestGradePercentBySubmissionID(
                for: ["sub_gs1"], on: app.db)
            let viaFullRows = try await allResultsBySubmissionID(for: ["sub_gs1"], on: app.db)
                .compactMapValues { bestGradePercent(of: $0) }

            #expect(viaSummaries["sub_gs1"] == 100)
            #expect(viaSummaries == viaFullRows)
        }
    }

    /// A row whose four grade columns are all nil but whose blob carries a
    /// grade (the pre-backfill shape) must still contribute its percent.
    @Test func legacyColumnlessRowFallsBackToBlob() async throws {
        try await withApp(app) { _ in
            try await seedSubmission(id: "sub_gs2")
            // Simulate the legacy shape: columns never populated, blob in
            // the side table (exactly what the #1173 backfill produces for a
            // pre-grade-columns row the historical grade-columns backfill
            // missed).
            let result = APIResult(
                id: "res_gs2", submissionID: "sub_gs2", source: "worker")
            try await result.save(on: app.db)
            try await APIResultCollection(
                resultID: "res_gs2", collectionJSON: collectionJSON(pass: 1, total: 2)
            ).save(on: app.db)

            let viaSummaries = try await bestGradePercentBySubmissionID(
                for: ["sub_gs2"], on: app.db)
            #expect(viaSummaries["sub_gs2"] == 50)
        }
    }

    /// A row with only SOME grade columns set is not a legacy row: its grade
    /// comes from its columns, and no blob is read. A points-only row (no
    /// test counts) and a counts-only row (no points) each keep their grade
    /// with no blob in the side table.
    @Test func aRowWithSomeGradeColumnsSetIsReadFromItsColumns() async throws {
        try await withApp(app) { _ in
            try await seedSubmission(id: "sub_gs4")
            let pointsOnly = APIResult(id: "res_gs4", submissionID: "sub_gs4", source: "worker")
            pointsOnly.earnedPoints = 3
            pointsOnly.totalPoints = 4
            try await pointsOnly.save(on: app.db)
            try await seedSubmission(id: "sub_gs5")
            let countsOnly = APIResult(id: "res_gs5", submissionID: "sub_gs5", source: "worker")
            countsOnly.passCount = 1
            countsOnly.totalTests = 4
            try await countsOnly.save(on: app.db)

            let viaSummaries = try await bestGradePercentBySubmissionID(
                for: ["sub_gs4", "sub_gs5"], on: app.db)
            #expect(viaSummaries == ["sub_gs4": 75, "sub_gs5": 25])

            // A row with a total but no earned points keeps its total.
            try await seedSubmission(id: "sub_gs6")
            let totalOnly = APIResult(id: "res_gs6", submissionID: "sub_gs6", source: "worker")
            totalOnly.totalPoints = 4
            totalOnly.passCount = 1
            totalOnly.totalTests = 4
            try await totalOnly.save(on: app.db)
            let summary = try #require(
                try await gradeSummariesBySubmissionID(for: ["sub_gs6"], on: app.db)["sub_gs6"]?.first)
            #expect(summary.gradeTotalPointsValue == 4)
            #expect(summary.gradePercentValue == 25)
        }
    }

    @Test func summariesCarryExactPointsForTheBrightSpaceFold() async throws {
        try await withApp(app) { _ in
            try await seedSubmission(id: "sub_gs3")
            let json = """
                {"submissionID":"x","testSetupID":"setup_gradesum","attemptNumber":1,\
                "buildStatus":"passed","outcomes":[],"totalTests":7,"passCount":6,\
                "failCount":1,"errorCount":0,"timeoutCount":0,"executionTimeMs":10,\
                "totalPoints":7,"earnedPoints":6.0,\
                "runnerVersion":"shell-runner/1.0","timestamp":"2026-01-01T00:00:00Z"}
                """
            try await APIResult(
                id: "res_gs3", submissionID: "sub_gs3", source: "worker"
            ).saveWithCollection(json: json, on: app.db)

            let summaries = try await gradeSummariesBySubmissionID(for: ["sub_gs3"], on: app.db)
            let best = try #require(bestGradeResult(of: Array(summaries.values.joined())))
            // Exact points, not the lossy 86 % round-trip.
            #expect(best.gradePointsValue == 6.0)
            #expect(best.gradeTotalPointsValue == 7.0)
        }
    }
}
