// Tests/APITests/Grading/ClaimCandidatePagingTests.swift
//
// The claim walk reads fresh student work in two pages: the first
// `ClaimCandidateLoader.firstPageSize` rows, then the rest of the scan cap
// only when nothing in the first page can be claimed. The second page starts
// from the first page's last time and leaves out the first page's rows, so
// equal submission times at the boundary are neither skipped nor read twice.
// The retest group fills only the part of the scan cap that both fresh pages
// left, and every group reads only its own kind of pending row, in the
// priority order of `ClaimCandidateGroup.allCases`.

import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import APIServer
@testable import Core

@Suite(.serialized) final class ClaimCandidatePagingTests {
    let app: Application

    init() async throws {
        app = try await makeTestApp(prefix: "chickadee-claim-paging")
    }

    /// `count` pending fresh student submissions on one setup. Every row from
    /// `tiedFrom` on shares one submission time, so the page boundary falls
    /// inside a run of equal times.
    private let setupID = "setup_paging"

    private func seedSetup(on app: Application) async throws {
        let courseID = try await app.testCourseID()
        try await APITestSetup(
            id: setupID, manifest: TestManifests.workerOnePythonSuite,
            zipPath: app.testSetupsDirectory + "\(setupID).zip", courseID: courseID
        ).save(on: app.db)
    }

    /// One submission on the paging setup, with an explicit submission time
    /// and, for a retest, a retest time.
    private func insert(
        _ id: String, kind: String = APISubmission.Kind.student,
        status: SubmissionStatus = .pending, submittedAt: Date, retested: Bool = false, on app: Application
    ) async throws {
        try await APISubmission(
            id: id, testSetupID: setupID, zipPath: app.submissionsDirectory + "\(id).zip",
            attemptNumber: 1, status: status.rawValue, kind: kind
        ).save(on: app.db)
        try await APISubmission.query(on: app.db).filter(\.$id == id)
            .set(\.$submittedAt, to: submittedAt)
            .set(\.$retestedAt, to: retested ? Date() : nil)
            .update()
    }

    /// `count` pending fresh student submissions on one setup. Every row from
    /// `tiedFrom` on shares one submission time, so the page boundary falls
    /// inside a run of equal times.
    private func seed(count: Int, tiedFrom: Int, on app: Application) async throws -> [String] {
        try await seedSetup(on: app)
        let base = Date().addingTimeInterval(-3600)
        var ids: [String] = []
        for index in 0..<count {
            let id = String(cFormat: "sub_paging_%02d", index)
            try await insert(id, submittedAt: base.addingTimeInterval(Double(min(index, tiedFrom))), on: app)
            ids.append(id)
        }
        return ids
    }

    @Test func bothPagesTogetherReadEveryPendingRowOnce() async throws {
        try await withApp(app) { app in
            let pageSize = ClaimCandidateLoader.firstPageSize
            // Ties start before the boundary and run past it.
            let ids = try await seed(count: pageSize + 6, tiedFrom: pageSize - 3, on: app)

            let candidates = try await collectClaimCandidates(on: app.db)
            let read = candidates.compactMap { $0.0.id }
            #expect(read.count == ids.count)
            #expect(Set(read) == Set(ids))
            #expect(read.prefix(pageSize - 3) == ids.prefix(pageSize - 3), "rows before the ties stay in time order")
        }
    }

    @Test func aShortFirstPageReadsNoSecondPage() async throws {
        try await withApp(app) { app in
            let ids = try await seed(count: ClaimCandidateLoader.firstPageSize - 2, tiedFrom: .max, on: app)
            var loader = ClaimCandidateLoader(db: app.db)
            let first = try await loader.load(.freshStudent)
            let rest = try await loader.load(.freshStudentRest)
            #expect(first.compactMap { $0.0.id } == ids)
            #expect(rest.isEmpty)
        }
    }

    @Test func theScanCapStillBoundsBothPages() async throws {
        try await withApp(app) { app in
            _ = try await seed(count: ClaimCandidateLoader.scanLimit + 5, tiedFrom: .max, on: app)
            var loader = ClaimCandidateLoader(db: app.db)
            let first = try await loader.load(.freshStudent)
            let rest = try await loader.load(.freshStudentRest)
            #expect(first.count == ClaimCandidateLoader.firstPageSize)
            #expect(first.count + rest.count == ClaimCandidateLoader.scanLimit)
        }
    }

    /// Fresh rows that fill both pages to `scanLimit - 3` leave the retest
    /// group 3 rows of the cap, whatever the first page alone left.
    @Test func theRetestGroupFillsOnlyWhatBothFreshPagesLeft() async throws {
        try await withApp(app) { app in
            let fresh = try await seed(count: ClaimCandidateLoader.scanLimit - 3, tiedFrom: .max, on: app)
            let base = Date().addingTimeInterval(-7200)
            for index in 0..<5 {
                try await insert(
                    "sub_retest_\(index)", submittedAt: base.addingTimeInterval(Double(index)), retested: true, on: app)
            }
            var loader = ClaimCandidateLoader(db: app.db)
            let first = try await loader.load(.freshStudent)
            let rest = try await loader.load(.freshStudentRest)
            let retests = try await loader.load(.retestStudent)
            #expect(first.count + rest.count == fresh.count)
            #expect(retests.compactMap { $0.0.id } == ["sub_retest_0", "sub_retest_1", "sub_retest_2"])
        }
    }

    /// One pending row of every kind, plus a retest and two student rows that
    /// are no longer pending. Each later group gets an OLDER submission time,
    /// so a group order that followed time alone would reverse the list.
    @Test func everyGroupReadsOnlyItsOwnPendingRowsInPriorityOrder() async throws {
        try await withApp(app) { app in
            try await seedSetup(on: app)
            let base = Date().addingTimeInterval(-3600)
            let ordered: [(id: String, kind: String, retested: Bool)] = [
                ("sub_fresh", APISubmission.Kind.student, false),
                ("sub_retest", APISubmission.Kind.student, true),
                ("sub_match", APISubmission.Kind.tournamentMatch, false),
                ("sub_validation", APISubmission.Kind.validation, false),
                ("sub_starter", APISubmission.Kind.starterValidation, false),
                ("sub_spare", APISubmission.Kind.compositeSpare, false),
                ("sub_aggregate", APISubmission.Kind.classAggregate, false),
                ("sub_reference", APISubmission.Kind.compositeReference, false),
            ]
            for (index, row) in ordered.enumerated() {
                try await insert(
                    row.id, kind: row.kind, submittedAt: base.addingTimeInterval(-Double(index)),
                    retested: row.retested, on: app)
            }
            // Older than every pending row, and not pending: never a candidate.
            try await insert("sub_complete", status: .complete, submittedAt: base.addingTimeInterval(-100), on: app)
            try await insert("sub_assigned", status: .assigned, submittedAt: base.addingTimeInterval(-100), on: app)

            let read = try await collectClaimCandidates(on: app.db).compactMap { $0.0.id }
            #expect(read == ordered.map(\.id))
        }
    }
}
