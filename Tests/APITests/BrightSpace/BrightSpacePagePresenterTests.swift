// Tests/APITests/BrightSpace/BrightSpacePagePresenterTests.swift
//
// The pure half of the LEARN page presenter: what the facts card says for a
// given connection state. The database-backed half is covered through the
// page by `InstructorLearnPageTests` and `BrightSpacePanelTests`; the tests
// under "Database-backed context" call the presenter directly for the states
// the page tests do not reach. No test here calls LEARN.

import Core
import Fluent
import Foundation
import Testing
import Vapor

@testable import APIServer

@Suite(.serialized, .timeLimit(.minutes(2)))
struct BrightSpacePagePresenterTests {

    private func facts(
        syncEnabled: Bool = true,
        identity: BrightSpacePagePresenter.SyncIdentity = .init(name: "Prof Lee", connected: true, isMe: true),
        needsReconnect: Bool = false,
        usesServiceAccount: Bool = false,
        accountConnected: Bool = true,
        isArchived: Bool = false,
        newestAttempt: Date? = nil,
        unreachableCount: Int = 0
    ) -> BrightSpacePagePresenter.LearnPageFacts {
        BrightSpacePagePresenter.learnPageFacts(
            BrightSpacePagePresenter.LearnFactsInput(
                usesServiceAccount: usesServiceAccount,
                syncEnabled: syncEnabled,
                syncIdentity: InstructorBrightspaceContext.SyncIdentityPanel(
                    name: identity.name, isMe: identity.isMe,
                    connected: identity.connected, needsReconnect: needsReconnect),
                identity: identity,
                accountConnected: accountConnected,
                isArchived: isArchived,
                newestAttempt: newestAttempt,
                unreachableCount: unreachableCount,
                lastCheckedText: "Sep 3, 2:10 PM"),
            fmt: waterlooDateTimeFormatter())
    }

    @Test func theSyncIsHealthyOnlyWhileTheIdentityCanReachLEARN() {
        #expect(facts().syncHealthy)
        #expect(!facts(syncEnabled: false).syncHealthy)
        #expect(!facts(needsReconnect: true).syncHealthy)
        #expect(!facts(identity: .init(name: "Prof Lee", connected: false, isMe: false)).syncHealthy)
    }

    @Test func theLastSyncIsNeverUntilAnAttemptExists() {
        #expect(facts().lastSyncText == "Never")
        #expect(facts().lastSyncISO == nil)
        let attempt = Date(timeIntervalSince1970: 1_700_000_000)
        let withAttempt = facts(newestAttempt: attempt)
        #expect(withAttempt.lastSyncISO == ISO8601DateFormatter().string(from: attempt))
        #expect(withAttempt.lastSyncText != "Never")
    }

    @Test func theOrgUnitCanBeChangedByAServiceAccountOrAConnectedViewer() {
        #expect(facts(usesServiceAccount: true, accountConnected: false).canBindOrgUnit)
        #expect(facts(usesServiceAccount: false, accountConnected: true).canBindOrgUnit)
        #expect(!facts(usesServiceAccount: false, accountConnected: false).canBindOrgUnit)
        #expect(!facts(usesServiceAccount: true, isArchived: true).canBindOrgUnit)
    }

    @Test func theReadinessSummaryCountsStudentsInTheRightNumber() {
        #expect(
            facts(unreachableCount: 1).readinessSummary == "1 student can't receive grades · checked Sep 3, 2:10 PM")
        #expect(facts(unreachableCount: 3).readinessSummary.hasPrefix("3 students can't receive grades"))
        #expect(facts(unreachableCount: 0).readinessSummary.hasPrefix("0 students"))
    }

    // MARK: - Database-backed context

    /// A saved instructor with a stored LEARN connection of their own.
    private func connectedInstructor(on app: Application) async throws -> APIUser {
        let user = APIUser(username: "presenter-instructor", passwordHash: "", role: UserRole.user.rawValue)
        try await user.save(on: app.db)
        try await BrightSpaceCredentialStore.save(
            valenceUserID: "vu", valenceUserKey: "vk", identityName: "Prof Lee (plee)",
            capturedByUserID: user.id, userID: user.id, on: app.db)
        return user
    }

    @Test func aViewerWithNoActiveCourseSeesTheirAccountAndTheFlashesOnly() async throws {
        try await withTestApp { app in
            app.brightSpaceAppCredentials = BrightSpaceAppCredentials(
                baseURL: "https://learn.test", appID: "a", appKey: "k", debounceSecs: 90)
            let user = try await connectedInstructor(on: app)

            let context = try await BrightSpacePagePresenter.context(
                user: user,
                courseState: ResolvedCourseState(active: nil, all: [], activeCourseUUID: nil),
                flashes: .init(success: "Connected", error: "Earlier failure"),
                on: app.db, application: app)

            #expect(!context.hasActiveCourse)
            #expect(context.brightspaceSyncEnabled)
            #expect(context.account.connected)
            #expect(context.account.identity == "Prof Lee (plee)")
            #expect(context.flashSuccess == "Connected")
            #expect(context.flashError == "Earlier failure")
            // Everything course-scoped is empty or off.
            #expect(!context.courseLinked)
            #expect(context.orgUnitDisplay == nil)
            #expect(context.orgUnitFieldValue.isEmpty)
            #expect(!context.showConnectForm)
            #expect(!context.showIdentityActions)
            #expect(!context.showUseMyIdentity)
            #expect(!context.canSyncNow)
            #expect(!context.canReconcile)
            #expect(context.assignmentRows.isEmpty)
            #expect(context.unreachableStudents.isEmpty)
        }
    }

    @Test func anActiveCourseThatNoLongerExistsRendersTheNoCourseState() async throws {
        try await withTestApp { app in
            let user = try await connectedInstructor(on: app)
            let missingID = UUID()
            let active = CourseContext(
                id: missingID.uuidString, code: "GONE101", name: "Deleted Course", isActive: true,
                role: .instructor, urlKey: "GONE101")

            let context = try await BrightSpacePagePresenter.context(
                user: user,
                courseState: ResolvedCourseState(active: active, all: [active], activeCourseUUID: missingID),
                flashes: .init(success: nil, error: nil),
                on: app.db, application: app)

            // A course is still selected, so the page does not ask for one,
            // but nothing course-scoped renders for a row that is gone.
            #expect(context.hasActiveCourse)
            #expect(!context.courseIsArchived)
            #expect(!context.courseLinked)
            #expect(!context.showIdentityActions)
            #expect(!context.canReconcile)
            #expect(context.assignmentRows.isEmpty)
            #expect(context.account.connected)
        }
    }

    @Test func eachGradeItemRowShowsTheNewestSyncAttemptForItsSetup() async throws {
        try await withTestApp { app in
            let courseID = try await app.testCourseID()
            let setupID = "setup_presenter_latest"
            try await APITestSetup(
                id: setupID, manifest: TestManifests.workerOnePythonSuite,
                zipPath: app.testSetupsDirectory + "\(setupID).zip", courseID: courseID
            ).save(on: app.db)
            try await APIAssignment(
                testSetupID: setupID, title: "Presenter Lab", dueAt: nil, visibility: .open, courseID: courseID
            ).save(on: app.db)

            let older = Date(timeIntervalSince1970: 1_700_000_000)
            let newer = Date(timeIntervalSince1970: 1_700_000_600)
            // Saved newest first, so insertion order cannot pick the answer.
            for (status, detail, attempted) in [
                (APIBrightSpaceSyncLog.Status.success, nil, newer),
                (.error, "LEARN refused the grade", older),
            ] as [(APIBrightSpaceSyncLog.Status, String?, Date)] {
                let log = APIBrightSpaceSyncLog(
                    courseID: courseID, testSetupID: setupID, assignmentTitle: "Presenter Lab",
                    userID: nil, username: "student", orgUnitID: "ou-1", gradeObjectID: "go-1",
                    points: 1, status: status, detail: detail)
                try await log.create(on: app.db)
                // `attemptedAt` is stamped on create; an update keeps the set value.
                log.attemptedAt = attempted
                try await log.update(on: app.db)
            }

            let fmt = waterlooDateTimeFormatter()
            let (rows, newestAttempt) = try await BrightSpacePagePresenter.assignmentData(
                courseUUID: courseID, on: app.db, fmt: fmt)

            let row = try #require(rows.first)
            #expect(rows.count == 1)
            #expect(row.lastSyncStatus == "success")
            #expect(row.lastSyncDetail == nil)
            #expect(!row.hasSyncError)
            #expect(row.lastSyncText == fmt.string(from: newer))
            #expect(row.syncDetailText == "Last synced \(fmt.string(from: newer))")
            #expect(newestAttempt == newer)
        }
    }
}
