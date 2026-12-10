// Tests/APITests/BrightSpace/BrightSpaceGradeSyncTests.swift
//
// Exercises the BrightSpace grade-sync sweep logic (best-grade selection,
// debounce filtering, D2L user-ID caching, skip/error paths) against an
// in-memory `BrightSpaceGrading` fake — no live D2L endpoint required.
// The seam these tests rely on is the `BrightSpaceGrading` protocol that
// `BrightSpaceAPIClient` conforms to.
//
// `BrightSpaceSyncSweepClientTests` covers the paths the fake does not reach: a
// classlist outage that falls back to the student-number lookup, a pending
// override whose student also has a pending result, and one tick of the
// 60-second monitor. Those tests drive the real `BrightSpaceAPIClient`
// against `ScriptedValenceClient`, so no request reaches the network.
// `BrightSpaceSyncSweepChunkingTests` covers the chunking of a large `IN`
// filter.

import Core
import Fluent
import Foundation
import Logging
import NIOConcurrencyHelpers
import Testing
import Vapor
import VaporTesting

@testable import APIServer

// MARK: - Fake grading client

/// In-memory `BrightSpaceGrading` conformer. Records grade pushes and serves
/// canned user-ID lookups so the sweep can be driven without HTTP.
private actor FakeBrightSpaceGrading: BrightSpaceGrading {
    struct RecordedPush: Sendable, Equatable {
        let orgUnitID: String
        let gradeObjectID: String
        let bsUserID: String
        let earnedPoints: Double
    }

    private let userIDsByOrgDefinedId: [String: String]
    private let classlist: [BrightSpaceClasslistEntry]
    private let lookupError: (any Error)?
    private let pushError: (any Error)?
    /// Grade-item metadata returned by `fetchGradeObject`. Default `nil` mimics
    /// "item not found", which the sweep treats as "no scaling, no type check"
    /// — so the pushed value equals Chickadee's raw points unless a test opts
    /// into a specific grade object (to exercise scaling / type refusal).
    private let gradeObject: BrightSpaceGradeObject?
    private let clearError: (any Error)?
    private(set) var pushes: [RecordedPush] = []
    private(set) var clears: [String] = []  // bsUserIDs whose grade was cleared
    private(set) var lookupCount = 0

    init(
        userIDsByOrgDefinedId: [String: String] = [:],
        classlist: [BrightSpaceClasslistEntry] = [],
        lookupError: (any Error)? = nil,
        pushError: (any Error)? = nil,
        gradeObject: BrightSpaceGradeObject? = nil,
        clearError: (any Error)? = nil
    ) {
        self.userIDsByOrgDefinedId = userIDsByOrgDefinedId
        self.classlist = classlist
        self.lookupError = lookupError
        self.pushError = pushError
        self.gradeObject = gradeObject
        self.clearError = clearError
    }

    func lookupUserID(orgDefinedId: String, on application: Application) async throws -> String? {
        lookupCount += 1
        if let lookupError { throw lookupError }
        return userIDsByOrgDefinedId[orgDefinedId]
    }

    func fetchClasslist(
        orgUnitID: String, on application: Application
    ) async throws -> [BrightSpaceClasslistEntry] {
        classlist
    }

    func fetchGradeObject(
        orgUnitID: String, gradeObjectID: String, on application: Application
    ) async throws -> BrightSpaceGradeObject? {
        gradeObject
    }

    func clearGrade(
        orgUnitID: String, gradeObjectID: String, bsUserID: String, on application: Application
    ) async throws {
        if let clearError { throw clearError }
        clears.append(bsUserID)
    }

    func pushGrade(
        orgUnitID: String,
        gradeObjectID: String,
        bsUserID: String,
        earnedPoints: Double,
        on application: Application
    ) async throws {
        if let pushError { throw pushError }
        pushes.append(
            RecordedPush(
                orgUnitID: orgUnitID,
                gradeObjectID: gradeObjectID,
                bsUserID: bsUserID,
                earnedPoints: earnedPoints
            )
        )
    }
}

// MARK: - Suite

@Suite(.serialized) final class BrightSpaceGradeSyncTests {

    let app: Application

    init() async throws {
        self.app = try await makeTestApp(prefix: "chickadee-brightspace")
    }

    // MARK: Fixture helpers

    private func pointsJSON(earned: Int, total: Int) -> String {
        #"{"earnedPoints":\#(earned),"totalPoints":\#(total)}"#
    }

    /// Builds a fully-wired course/setup/assignment/user/submission graph that
    /// the sweep will treat as eligible for grade sync.
    private func makeConfiguredScenario(
        orgUnitID: String = "ou-123",
        gradeObjectID: String = "go-456",
        studentID: String? = "stu-001",
        brightspaceUserID: String? = nil,
        submissionKind: String = APISubmission.Kind.student
    ) async throws -> (setupID: String, submissionID: String, userID: UUID) {
        let course = try await makeTestCourse(on: app, code: "BS101")
        course.brightspaceOrgUnitID = orgUnitID
        try await course.save(on: app.db)
        let courseID = try course.requireID()

        let setupID = "ts_\(UUID().uuidString.lowercased().prefix(8))"
        _ = try await makeTestSetup(on: app, id: setupID, courseID: courseID)

        let assignment = try await makeTestAssignment(
            on: app,
            testSetupID: setupID,
            courseID: courseID,
            title: "BrightSpace Lab"
        )
        assignment.brightspaceGradeObjectID = gradeObjectID
        try await assignment.save(on: app.db)

        let user = try await makeTestUser(on: app, username: "bs_\(UUID().uuidString.lowercased().prefix(6))")
        user.studentID = studentID
        user.brightspaceUserID = brightspaceUserID
        try await user.save(on: app.db)
        let userID = try user.requireID()

        let submissionID = "sub_\(UUID().uuidString.lowercased().prefix(8))"
        _ = try await makeTestSubmission(
            on: app,
            id: submissionID,
            setupID: setupID,
            userID: userID,
            kind: submissionKind
        )

        return (setupID, submissionID, userID)
    }

    @discardableResult
    private func makePendingResult(
        submissionID: String,
        json: String,
        source: String = "worker",
        pendingSince: Date
    ) async throws -> APIResult {
        let result = try await makeTestResult(
            on: app,
            submissionID: submissionID,
            collectionJSON: json,
            source: source
        )
        result.brightspaceSyncPending = true
        result.brightspacePendingSince = pendingSince
        try await result.save(on: app.db)
        return result
    }

    /// A manifest whose suite items sum to `total` points, so
    /// `suiteTotalPoints` (the override → points denominator) is non-zero.
    private func pointsManifest(total: Int) -> String {
        #"""
        {"schemaVersion":1,"requiredFiles":[],"testSuites":[{"tier":"public","script":"t1.sh","points":\#(total)}],"timeLimitSeconds":10,"makefile":null}
        """#
    }

    /// Builds a configured course/setup/assignment/user graph with NO
    /// submission — the "pending student manually registered for grade-sync
    /// testing" case. The setup's manifest sums to `suiteTotal` points so an
    /// override percent converts to points.
    private func makeOverrideOnlyScenario(
        suiteTotal: Int = 10,
        orgUnitID: String = "ou-ovr",
        gradeObjectID: String = "go-ovr",
        studentID: String? = "stu-ovr"
    ) async throws -> (setupID: String, userID: UUID) {
        let course = try await makeTestCourse(on: app, code: "BSOVR")
        course.brightspaceOrgUnitID = orgUnitID
        try await course.save(on: app.db)
        let courseID = try course.requireID()

        let setupID = "ts_\(UUID().uuidString.lowercased().prefix(8))"
        _ = try await makeTestSetup(
            on: app, id: setupID, courseID: courseID, manifest: pointsManifest(total: suiteTotal))

        let assignment = try await makeTestAssignment(
            on: app, testSetupID: setupID, courseID: courseID, title: "Override-only Lab")
        assignment.brightspaceGradeObjectID = gradeObjectID
        try await assignment.save(on: app.db)

        let user = try await makeTestUser(on: app, username: "ovr_\(UUID().uuidString.lowercased().prefix(6))")
        user.studentID = studentID
        try await user.save(on: app.db)
        return (setupID, try user.requireID())
    }

    /// Drives the sweep with a constant per-course identity (the fake), so the
    /// existing tests exercise grade selection / debounce / caching unchanged.
    private func sweep(client: any BrightSpaceGrading, debounceSecs: TimeInterval = 90) async throws -> Int {
        try await sweepBrightSpaceGradeSync(
            on: app.db,
            debounceSecs: debounceSecs,
            resolveClient: { _ in client },
            logger: app.logger,
            application: app
        )
    }

    /// Drives the sweep with a resolver that returns no identity for any course,
    /// modelling a course whose designated instructor hasn't connected yet.
    private func sweepWithNoIdentity(debounceSecs: TimeInterval = 90) async throws -> Int {
        try await sweepBrightSpaceGradeSync(
            on: app.db,
            debounceSecs: debounceSecs,
            resolveClient: { _ in nil },
            logger: app.logger,
            application: app
        )
    }

    // MARK: Tests

    @Test func happyPathPushesGradeAndCachesUserID() async throws {
        try await withApp(app) { _ in
            let scenario = try await makeConfiguredScenario(studentID: "stu-001")
            try await makePendingResult(
                submissionID: scenario.submissionID,
                json: pointsJSON(earned: 8, total: 10),
                pendingSince: Date().addingTimeInterval(-3600)
            )
            let fake = FakeBrightSpaceGrading(userIDsByOrgDefinedId: ["stu-001": "d2l-999"])

            let processed = try await sweep(client: fake)

            #expect(processed == 1)
            let pushes = await fake.pushes
            #expect(pushes.count == 1)
            #expect(pushes.first?.orgUnitID == "ou-123")
            #expect(pushes.first?.gradeObjectID == "go-456")
            #expect(pushes.first?.bsUserID == "d2l-999")
            #expect(pushes.first?.earnedPoints == 8)

            let result = try #require(try await APIResult.query(on: app.db).first())
            #expect(result.brightspaceSyncPending == false)
            #expect(result.brightspaceSyncedAt != nil)
            #expect(result.brightspaceSyncError == nil)

            // D2L user ID resolved once and cached on the user.
            let user = try await APIUser.find(scenario.userID, on: app.db)
            #expect(user?.brightspaceUserID == "d2l-999")
            let lookupCount = await fake.lookupCount
            #expect(lookupCount == 1)
        }
    }

    @Test func resolvesByUsernameFromClasslistWhenNoStudentID() async throws {
        try await withApp(app) { _ in
            // SSO-typical: the student has a username but no student number.
            let scenario = try await makeConfiguredScenario(studentID: nil)
            try await makePendingResult(
                submissionID: scenario.submissionID,
                json: pointsJSON(earned: 7, total: 10),
                pendingSince: Date().addingTimeInterval(-3600)
            )
            let user = try #require(try await APIUser.find(scenario.userID, on: app.db))
            // Classlist carries the username (UPPER-cased to prove case-insensitive
            // matching) + the D2L UserId; no OrgDefinedId, empty lookup table.
            let fake = FakeBrightSpaceGrading(
                classlist: [
                    BrightSpaceClasslistEntry(
                        orgDefinedID: nil, username: user.username.uppercased(), userID: "d2l-777")
                ])

            let processed = try await sweep(client: fake)

            #expect(processed == 1)
            let pushes = await fake.pushes
            #expect(pushes.first?.bsUserID == "d2l-777")
            // Resolved by username via the classlist — the org-level lookup never ran.
            let lookupCount = await fake.lookupCount
            #expect(lookupCount == 0)
            let reloaded = try await APIUser.find(scenario.userID, on: app.db)
            #expect(reloaded?.brightspaceUserID == "d2l-777")
        }
    }

    @Test func debounceWindowSkipsRecentResults() async throws {
        try await withApp(app) { _ in
            let scenario = try await makeConfiguredScenario()
            try await makePendingResult(
                submissionID: scenario.submissionID,
                json: pointsJSON(earned: 5, total: 10),
                pendingSince: Date()  // inside the 90s debounce window
            )
            let fake = FakeBrightSpaceGrading(userIDsByOrgDefinedId: ["stu-001": "d2l-1"])

            let processed = try await sweep(client: fake)

            #expect(processed == 0)
            let pushes = await fake.pushes
            #expect(pushes.isEmpty)
            let result = try #require(try await APIResult.query(on: app.db).first())
            #expect(result.brightspaceSyncPending == true)  // still waiting
        }
    }

    @Test func bestGradeWinsAcrossAllSourcesBrowserOrWorker() async throws {
        // "Highest grade wins" across every source (v0.4.567): a higher browser
        // result is NOT displaced by a lower worker re-grade, keeping the LEARN
        // push consistent with the grades CSV / dashboard / roster surfaces.
        try await withApp(app) { _ in
            let scenario = try await makeConfiguredScenario(brightspaceUserID: "d2l-cached")
            // A pending worker re-grade at 70 % triggers the sweep...
            try await makePendingResult(
                submissionID: scenario.submissionID,
                json: pointsJSON(earned: 7, total: 10),
                source: "worker",
                pendingSince: Date().addingTimeInterval(-3600)
            )
            // ...but an earlier browser result at 90 % is the best and must win.
            try await makeTestResult(
                on: app,
                submissionID: scenario.submissionID,
                collectionJSON: pointsJSON(earned: 9, total: 10),
                source: "browser"
            )
            let fake = FakeBrightSpaceGrading()

            let processed = try await sweep(client: fake)

            #expect(processed == 1)
            let pushes = await fake.pushes
            #expect(pushes.count == 1)
            #expect(pushes.first?.earnedPoints == 9)  // browser 90% beats worker 70%
            #expect(pushes.first?.bsUserID == "d2l-cached")
            // Cached D2L ID means no lookup call.
            let lookupCount = await fake.lookupCount
            #expect(lookupCount == 0)
        }
    }

    @Test func missingPointsRecordsErrorAndClearsFlag() async throws {
        try await withApp(app) { _ in
            let scenario = try await makeConfiguredScenario(brightspaceUserID: "d2l-1")
            try await makePendingResult(
                submissionID: scenario.submissionID,
                json: #"{"outcomes":[]}"#,
                pendingSince: Date().addingTimeInterval(-3600)
            )
            let fake = FakeBrightSpaceGrading()

            let processed = try await sweep(client: fake)

            #expect(processed == 0)  // threw → not counted as a successful push
            let pushes = await fake.pushes
            #expect(pushes.isEmpty)
            let result = try #require(try await APIResult.query(on: app.db).first())
            #expect(result.brightspaceSyncPending == false)
            #expect(result.brightspaceSyncError != nil)
        }
    }

    @Test func aGradeSelectionFailureIsRecordedAsMissingPoints() async throws {
        try await withApp(app) { _ in
            let scenario = try await makeConfiguredScenario(brightspaceUserID: "d2l-1")
            try await makePendingResult(
                submissionID: scenario.submissionID,
                json: #"{"outcomes":[]}"#,
                pendingSince: Date().addingTimeInterval(-3600)
            )

            _ = try await sweep(client: FakeBrightSpaceGrading())

            // The sweep maps a `GradeSelectionError` onto its own taxonomy, so
            // the row records the Valence sentence and stays terminal.
            let result = try #require(try await APIResult.query(on: app.db).first())
            #expect(result.brightspaceSyncError == BrightSpaceSyncError.missingPoints.localizedDescription)
            #expect(result.brightspaceSyncPending == false)
        }
    }

    @Test func noBrightSpaceAccountRecordsSkipMessage() async throws {
        try await withApp(app) { _ in
            let scenario = try await makeConfiguredScenario(studentID: "stu-unknown")
            try await makePendingResult(
                submissionID: scenario.submissionID,
                json: pointsJSON(earned: 9, total: 10),
                pendingSince: Date().addingTimeInterval(-3600)
            )
            // Fake has no D2L user for this orgDefinedId.
            let fake = FakeBrightSpaceGrading(userIDsByOrgDefinedId: [:])

            let processed = try await sweep(client: fake)

            #expect(processed == 1)  // skip is a normal return, not a failure
            let pushes = await fake.pushes
            #expect(pushes.isEmpty)
            let result = try #require(try await APIResult.query(on: app.db).first())
            #expect(result.brightspaceSyncPending == false)
            #expect(result.brightspaceSyncError?.contains("not on the LEARN classlist") == true)
        }
    }

    /// A populated classlist is authoritative: a student who isn't on it is not
    /// in this org unit, so the LMS-GLOBAL `users/?orgDefinedId=` lookup must not
    /// be used to manufacture a push target. It would return the student's
    /// account anyway, D2L would reject the grade with a bare HTTP 404, and the
    /// unusable id would be cached — making every later push for that student,
    /// on every assignment, fail identically forever.
    @Test func studentAbsentFromPopulatedClasslistIsSkippedNotPushed() async throws {
        try await withApp(app) { _ in
            let scenario = try await makeConfiguredScenario(studentID: "stu-001")
            try await makePendingResult(
                submissionID: scenario.submissionID,
                json: pointsJSON(earned: 8, total: 10),
                pendingSince: Date().addingTimeInterval(-3600)
            )
            // The classlist has members, but not this student. The global lookup
            // table *would* resolve them — proving we deliberately didn't ask.
            let fake = FakeBrightSpaceGrading(
                userIDsByOrgDefinedId: ["stu-001": "d2l-not-in-course"],
                classlist: [
                    BrightSpaceClasslistEntry(
                        orgDefinedID: "stu-999", username: "someone.else", userID: "d2l-111")
                ])

            let processed = try await sweep(client: fake)

            #expect(processed == 1)  // a skip is a normal terminal outcome
            let pushes = await fake.pushes
            #expect(pushes.isEmpty, "must not push a grade for a student who isn't in the org unit")
            let lookupCount = await fake.lookupCount
            #expect(lookupCount == 0, "the LMS-global lookup must not run behind a populated classlist")

            let result = try #require(try await APIResult.query(on: app.db).first())
            #expect(result.brightspaceSyncPending == false)
            #expect(result.brightspaceSyncError?.contains("not on the LEARN classlist") == true)
            let user = try await APIUser.find(scenario.userID, on: app.db)
            #expect(user?.brightspaceUserID == nil, "an unusable id must never be cached")
        }
    }

    /// A D2L 404 on the push is about the *user*, not the item — the grade
    /// object was fetched successfully moments earlier. Drop the cached D2L id
    /// so the next attempt re-resolves against the classlist; otherwise the
    /// stale id is replayed on every future push and the failure never heals.
    @Test func gradePush404ClearsCachedUserID() async throws {
        try await withApp(app) { _ in
            let scenario = try await makeConfiguredScenario(brightspaceUserID: "d2l-stale")
            try await makePendingResult(
                submissionID: scenario.submissionID,
                json: pointsJSON(earned: 8, total: 10),
                pendingSince: Date().addingTimeInterval(-3600)
            )
            let fake = FakeBrightSpaceGrading(
                pushError: BrightSpaceSyncError.gradePushFailed(status: 404, body: "Not Found"))

            _ = try await sweep(client: fake)

            let user = try await APIUser.find(scenario.userID, on: app.db)
            #expect(
                user?.brightspaceUserID == nil,
                "a 404 must invalidate the cached D2L user id so resolution retries")
            let result = try #require(try await APIResult.query(on: app.db).first())
            #expect(result.brightspaceSyncError?.contains("404") == true)
        }
    }

    /// The counterpart guard: a non-404 rejection says nothing about the
    /// identity, so the cached id must survive it.
    @Test func gradePush500LeavesCachedUserIDIntact() async throws {
        try await withApp(app) { _ in
            let scenario = try await makeConfiguredScenario(brightspaceUserID: "d2l-good")
            try await makePendingResult(
                submissionID: scenario.submissionID,
                json: pointsJSON(earned: 8, total: 10),
                pendingSince: Date().addingTimeInterval(-3600)
            )
            let fake = FakeBrightSpaceGrading(
                pushError: BrightSpaceSyncError.gradePushFailed(status: 500, body: "boom"))

            _ = try await sweep(client: fake)

            let user = try await APIUser.find(scenario.userID, on: app.db)
            #expect(user?.brightspaceUserID == "d2l-good")
            let result = try #require(try await APIResult.query(on: app.db).first())
            // 5xx is transient: the row stays pending so the next sweep retries.
            #expect(result.brightspaceSyncPending == true)
        }
    }

    @Test func validationSubmissionIsSkipped() async throws {
        try await withApp(app) { _ in
            let scenario = try await makeConfiguredScenario(submissionKind: APISubmission.Kind.validation)
            try await makePendingResult(
                submissionID: scenario.submissionID,
                json: pointsJSON(earned: 10, total: 10),
                pendingSince: Date().addingTimeInterval(-3600)
            )
            let fake = FakeBrightSpaceGrading(userIDsByOrgDefinedId: ["stu-001": "d2l-1"])

            let processed = try await sweep(client: fake)

            #expect(processed == 1)
            let pushes = await fake.pushes
            #expect(pushes.isEmpty)  // validation runs never sync grades
            let result = try #require(try await APIResult.query(on: app.db).first())
            #expect(result.brightspaceSyncPending == false)
        }
    }

    @Test func noConnectedIdentityDefersAndLeavesPending() async throws {
        // A course whose designated instructor hasn't connected (resolver → nil)
        // must NOT clear the flag — the grade should push once an identity
        // connects, so the row stays pending for a later sweep.
        try await withApp(app) { _ in
            let scenario = try await makeConfiguredScenario(brightspaceUserID: "d2l-1")
            try await makePendingResult(
                submissionID: scenario.submissionID,
                json: pointsJSON(earned: 6, total: 10),
                pendingSince: Date().addingTimeInterval(-3600)
            )

            let processed = try await sweepWithNoIdentity()

            #expect(processed == 0)
            let result = try #require(try await APIResult.query(on: app.db).first())
            #expect(result.brightspaceSyncPending == true)
            #expect(result.brightspaceSyncError == nil)
        }
    }

    @Test func overrideOnStudentWithNoSubmissionsPushesGrade() async throws {
        // A manually-registered pending student (no submissions) graded only by
        // an instructor override must still push: the override row carries the
        // pending flag, and the push converts percent → points against the
        // suite total.
        try await withApp(app) { _ in
            let scenario = try await makeOverrideOnlyScenario(suiteTotal: 10, studentID: "stu-ovr")
            try await applyGradeOverride(
                testSetupID: scenario.setupID,
                studentUserID: scenario.userID,
                percent: 50,
                note: "manual",
                grantedByUserID: nil,
                on: app.db
            )
            // applyGradeOverride flags the override row pending from "now";
            // backdate past the debounce window so the sweep picks it up.
            let override = try #require(try await APIGradeOverride.query(on: app.db).first())
            #expect(override.brightspaceSyncPending == true)
            override.brightspacePendingSince = Date().addingTimeInterval(-3600)
            try await override.save(on: app.db)

            let fake = FakeBrightSpaceGrading(userIDsByOrgDefinedId: ["stu-ovr": "d2l-ovr"])
            let processed = try await sweep(client: fake)

            #expect(processed == 1)
            let pushes = await fake.pushes
            #expect(pushes.count == 1)
            #expect(pushes.first?.bsUserID == "d2l-ovr")
            #expect(pushes.first?.earnedPoints == 5)  // 50% of 10
            // Override row marked synced, flag cleared.
            let reloaded = try #require(try await APIGradeOverride.query(on: app.db).first())
            #expect(reloaded.brightspaceSyncPending == false)
            #expect(reloaded.brightspaceSyncedAt != nil)
            #expect(reloaded.brightspaceSyncError == nil)
        }
    }

    @Test func clearingOverrideNeverSyncedQueuesNoRemoval() async throws {
        // Clearing an override on a no-submission student that Chickadee never
        // pushed (no success in the sync log) queues no removal — Chickadee only
        // ever touches grades it pushed.
        try await withApp(app) { _ in
            let scenario = try await makeOverrideOnlyScenario(studentID: "stu-ovr")
            try await applyGradeOverride(
                testSetupID: scenario.setupID, studentUserID: scenario.userID,
                percent: 75, note: nil, grantedByUserID: nil, on: app.db)
            _ = try await clearGradeOverride(
                testSetupID: scenario.setupID, studentUserID: scenario.userID, on: app.db)

            #expect(try await APIGradeOverride.query(on: app.db).count() == 0)
            #expect(try await APIBrightSpaceGradeClear.query(on: app.db).count() == 0)

            let fake = FakeBrightSpaceGrading(userIDsByOrgDefinedId: ["stu-ovr": "d2l-ovr"])
            let processed = try await sweep(client: fake)

            #expect(processed == 0)
            #expect(await fake.pushes.isEmpty)
            #expect(await fake.clears.isEmpty)
        }
    }

    @Test func clearingOverrideAfterSyncRemovesGradeInLearn() async throws {
        // Full bidirectional path: push a grade for a no-submission student, then
        // clear the override — the next sweep removes the grade in LEARN.
        try await withApp(app) { _ in
            let scenario = try await makeOverrideOnlyScenario(studentID: "stu-ovr")
            try await applyGradeOverride(
                testSetupID: scenario.setupID, studentUserID: scenario.userID,
                percent: 80, note: nil, grantedByUserID: nil, on: app.db)
            let override = try #require(try await APIGradeOverride.query(on: app.db).first())
            override.brightspacePendingSince = Date().addingTimeInterval(-3600)
            try await override.save(on: app.db)

            let fake = FakeBrightSpaceGrading(userIDsByOrgDefinedId: ["stu-ovr": "d2l-ovr"])
            _ = try await sweep(client: fake)  // pushes the grade + writes a success log
            #expect(await fake.pushes.count == 1)

            // Instructor clears the override → a removal is queued.
            _ = try await clearGradeOverride(
                testSetupID: scenario.setupID, studentUserID: scenario.userID, on: app.db)
            let clearRow = try #require(try await APIBrightSpaceGradeClear.query(on: app.db).first())
            #expect(clearRow.brightspaceSyncPending == true)
            clearRow.brightspacePendingSince = Date().addingTimeInterval(-3600)
            try await clearRow.save(on: app.db)

            let processed = try await sweep(client: fake)

            #expect(processed == 1)
            #expect(await fake.clears == ["d2l-ovr"])
            // Queue row consumed.
            #expect(try await APIBrightSpaceGradeClear.query(on: app.db).count() == 0)
        }
    }

    @Test func overrideOnlyPushDefersWhenNoIdentityConnected() async throws {
        // With no connected sync identity the override-only push must defer, not
        // clear — the grade pushes once an instructor connects.
        try await withApp(app) { _ in
            let scenario = try await makeOverrideOnlyScenario(studentID: "stu-ovr")
            try await applyGradeOverride(
                testSetupID: scenario.setupID, studentUserID: scenario.userID,
                percent: 40, note: nil, grantedByUserID: nil, on: app.db)
            let override = try #require(try await APIGradeOverride.query(on: app.db).first())
            override.brightspacePendingSince = Date().addingTimeInterval(-3600)
            try await override.save(on: app.db)

            let processed = try await sweepWithNoIdentity()

            #expect(processed == 0)
            let reloaded = try #require(try await APIGradeOverride.query(on: app.db).first())
            #expect(reloaded.brightspaceSyncPending == true)
            #expect(reloaded.brightspaceSyncError == nil)
        }
    }

    @Test func gradeIsScaledToD2LGradeItemMaxPoints() async throws {
        // Chickadee grades the lab out of 20; the LEARN item is out of 10.
        // A 100% override must land as 10/10, not 20 (which would exceed the
        // item's max and 400 on a "can't exceed" item).
        try await withApp(app) { _ in
            let scenario = try await makeOverrideOnlyScenario(suiteTotal: 20, studentID: "stu-ovr")
            try await applyGradeOverride(
                testSetupID: scenario.setupID, studentUserID: scenario.userID,
                percent: 100, note: nil, grantedByUserID: nil, on: app.db)
            let override = try #require(try await APIGradeOverride.query(on: app.db).first())
            override.brightspacePendingSince = Date().addingTimeInterval(-3600)
            try await override.save(on: app.db)

            let fake = FakeBrightSpaceGrading(
                userIDsByOrgDefinedId: ["stu-ovr": "d2l-ovr"],
                gradeObject: BrightSpaceGradeObject(
                    id: "go-ovr", name: "Lab", maxPoints: 10, gradeType: "Numeric", canExceed: false))

            let processed = try await sweep(client: fake)

            #expect(processed == 1)
            let pushes = await fake.pushes
            #expect(pushes.count == 1)
            #expect(pushes.first?.earnedPoints == 10)  // 100% of /20, scaled onto the /10 item
        }
    }

    @Test func nonNumericGradeItemIsSkippedWithClearMessage() async throws {
        // Mapping a non-Numeric item (e.g. a SelectBox) must be refused with an
        // explanatory message instead of a bare D2L 400.
        try await withApp(app) { _ in
            let scenario = try await makeOverrideOnlyScenario(studentID: "stu-ovr")
            try await applyGradeOverride(
                testSetupID: scenario.setupID, studentUserID: scenario.userID,
                percent: 80, note: nil, grantedByUserID: nil, on: app.db)
            let override = try #require(try await APIGradeOverride.query(on: app.db).first())
            override.brightspacePendingSince = Date().addingTimeInterval(-3600)
            try await override.save(on: app.db)

            let fake = FakeBrightSpaceGrading(
                userIDsByOrgDefinedId: ["stu-ovr": "d2l-ovr"],
                gradeObject: BrightSpaceGradeObject(
                    id: "go-ovr", name: "Participation", maxPoints: nil, gradeType: "SelectBox"))

            let processed = try await sweep(client: fake)

            #expect(processed == 1)  // a terminal skip is "processed", not a failure
            let pushes = await fake.pushes
            #expect(pushes.isEmpty)
            let reloaded = try #require(try await APIGradeOverride.query(on: app.db).first())
            #expect(reloaded.brightspaceSyncPending == false)
            #expect(reloaded.brightspaceSyncError?.contains("Numeric") == true)
        }
    }

    @Test func transientPushFailureKeepsRowPendingForAutoRetry() async throws {
        // A 503 is transient — the row stays pending so the next sweep retries
        // automatically, without a manual "Sync now".
        try await withApp(app) { _ in
            let scenario = try await makeConfiguredScenario(brightspaceUserID: "d2l-1")
            try await makePendingResult(
                submissionID: scenario.submissionID,
                json: pointsJSON(earned: 7, total: 10),
                pendingSince: Date().addingTimeInterval(-3600)
            )
            let fake = FakeBrightSpaceGrading(
                pushError: BrightSpaceSyncError.gradePushFailed(status: 503, body: "upstream down")
            )

            let processed = try await sweep(client: fake)

            #expect(processed == 0)
            let result = try #require(try await APIResult.query(on: app.db).first())
            #expect(result.brightspaceSyncPending == true)  // stays queued for retry
            #expect(result.brightspaceSyncError != nil)
            #expect(result.brightspaceSyncedAt == nil)
        }
    }

    @Test func terminalPushFailureClearsPendingFlag() async throws {
        // A 400 is terminal — retrying won't help, so the flag clears and the
        // row waits for a manual "Sync now" (the hard reset) after the cause is fixed.
        try await withApp(app) { _ in
            let scenario = try await makeConfiguredScenario(brightspaceUserID: "d2l-1")
            try await makePendingResult(
                submissionID: scenario.submissionID,
                json: pointsJSON(earned: 7, total: 10),
                pendingSince: Date().addingTimeInterval(-3600)
            )
            let fake = FakeBrightSpaceGrading(
                pushError: BrightSpaceSyncError.gradePushFailed(status: 400, body: "bad request")
            )

            let processed = try await sweep(client: fake)

            #expect(processed == 0)
            let result = try #require(try await APIResult.query(on: app.db).first())
            #expect(result.brightspaceSyncPending == false)  // not retried automatically
            #expect(result.brightspaceSyncError != nil)
        }
    }

    @Test func excludedAssignmentIsSkippedBySweep() async throws {
        // "Do not sync": an explicitly-excluded assignment is a deliberate no-op.
        // The sweep consumes the pending row (clears its flag) but pushes nothing
        // and records no error — it simply drops out of the queue.
        try await withApp(app) { _ in
            let scenario = try await makeConfiguredScenario(brightspaceUserID: "d2l-1")
            let assignment = try #require(
                try await APIAssignment.query(on: app.db)
                    .filter(\.$testSetupID == scenario.setupID).first())
            assignment.brightspaceSyncExcluded = true
            try await assignment.save(on: app.db)

            try await makePendingResult(
                submissionID: scenario.submissionID,
                json: pointsJSON(earned: 7, total: 10),
                pendingSince: Date().addingTimeInterval(-3600)
            )
            let fake = FakeBrightSpaceGrading()

            let processed = try await sweep(client: fake)

            #expect(processed == 1)
            let pushes = await fake.pushes
            #expect(pushes.isEmpty)
            let result = try #require(try await APIResult.query(on: app.db).first())
            #expect(result.brightspaceSyncPending == false)
            #expect((result.brightspaceSyncError ?? "").isEmpty)
            #expect(result.brightspaceSyncedAt == nil)
        }
    }

    // MARK: Class-goal bonus (true extra credit, so a push may exceed the max)

    /// A suite worth `total` points carrying one fully-met class goal awarding
    /// `bonusPoints`, plus the snapshot that makes the bonus live.
    private func seedClassGoalBonus(
        setupID: String, total: Int, bonusPoints: Int, progress: Double = 1.0
    ) async throws {
        let props = TestProperties(
            testSuites: try JSONDecoder().decode(
                [TestSuiteEntry].self,
                from: Data(#"[{"tier":"public","script":"t1.sh","points":\#(total)}]"#.utf8)),
            language: nil,
            achievements: [
                Achievement(
                    id: "cg", name: "Class Goal", scope: .classWide,
                    conditions: [
                        AchievementCondition(signal: .grade, comparator: .atLeast, value: 100)
                    ],
                    reward: AchievementReward(type: .points, label: "Met", points: bonusPoints),
                    classFraction: 0.8)
            ])
        let setup = try #require(try await APITestSetup.find(setupID, on: app.db))
        setup.manifest = try #require(
            String(bytes: try JSONEncoder().encode(props), encoding: .utf8))
        try await setup.save(on: app.db)

        try await APIAchievementResult(
            testSetupID: setupID, achievementID: "cg",
            studentsMeeting: 8, denominator: 10, progress: progress, locked: true,
            evaluatedAt: Date()
        ).save(on: app.db)
    }

    @Test func aMetClassGoalPushesAboveTheGradeItemMaximum() async throws {
        // 4/4 of a 4-point suite + a fully-met +1 class goal = 5/4, which onto a
        // /10 item is 12.5. A student at full marks is exactly who a class goal
        // needs to visibly reward, so the cap that used to hold this at 10 is gone.
        try await withApp(app) { _ in
            let scenario = try await makeConfiguredScenario(brightspaceUserID: "d2l-cg")
            try await seedClassGoalBonus(setupID: scenario.setupID, total: 4, bonusPoints: 1)
            try await makePendingResult(
                submissionID: scenario.submissionID,
                json: pointsJSON(earned: 4, total: 4),
                pendingSince: Date().addingTimeInterval(-3600)
            )
            let fake = FakeBrightSpaceGrading(
                gradeObject: BrightSpaceGradeObject(
                    id: "go-456", name: "Lab", maxPoints: 10, gradeType: "Numeric", canExceed: true))

            #expect(try await sweep(client: fake) == 1)

            let pushed = try #require(await fake.pushes.first?.earnedPoints)
            #expect(abs(pushed - 12.5) < 0.0001)
        }
    }

    @Test func anAboveMaxPushOnANonExceedingItemIsWarnedInTheSyncLog() async throws {
        // The one way the bonus can be computed correctly and still not appear in
        // LEARN: D2L may clamp or reject a value above an item that isn't set to
        // exceed its maximum. The push still goes out — a clamped grade beats no
        // grade — but the success row has to say so, or the instructor is back to
        // "the bonus isn't counting" with nothing to look at.
        try await withApp(app) { _ in
            let scenario = try await makeConfiguredScenario(brightspaceUserID: "d2l-cgx")
            try await seedClassGoalBonus(setupID: scenario.setupID, total: 4, bonusPoints: 1)
            try await makePendingResult(
                submissionID: scenario.submissionID,
                json: pointsJSON(earned: 4, total: 4),
                pendingSince: Date().addingTimeInterval(-3600)
            )
            let fake = FakeBrightSpaceGrading(
                gradeObject: BrightSpaceGradeObject(
                    id: "go-456", name: "Lab", maxPoints: 10, gradeType: "Numeric", canExceed: false))

            #expect(try await sweep(client: fake) == 1)
            #expect(await fake.pushes.count == 1, "the push still goes out")

            let logs = try await APIBrightSpaceSyncLog.query(on: app.db).all()
            let row = try #require(logs.first(where: { $0.status == APIBrightSpaceSyncLog.Status.success.rawValue }))
            let detail = try #require(row.detail)
            #expect(detail.contains("above its maximum"))
            #expect(detail.contains("Can Exceed"))
        }
    }

    @Test func anAtMaxPushCarriesNoWarning() async throws {
        // The warning must be specific to exceeding the max, not fire on every
        // push to an item that happens to be flagged non-exceeding.
        try await withApp(app) { _ in
            let scenario = try await makeConfiguredScenario(brightspaceUserID: "d2l-cgn")
            try await makePendingResult(
                submissionID: scenario.submissionID,
                json: pointsJSON(earned: 4, total: 4),
                pendingSince: Date().addingTimeInterval(-3600)
            )
            let fake = FakeBrightSpaceGrading(
                gradeObject: BrightSpaceGradeObject(
                    id: "go-456", name: "Lab", maxPoints: 10, gradeType: "Numeric", canExceed: false))

            #expect(try await sweep(client: fake) == 1)

            let logs = try await APIBrightSpaceSyncLog.query(on: app.db).all()
            let row = try #require(logs.first(where: { $0.status == APIBrightSpaceSyncLog.Status.success.rawValue }))
            #expect(row.detail == nil)
        }
    }

    @Test func scaledGradeIsRoundedToTwoDecimals() async throws {
        // 6/7 of a /7 suite onto a /10 item = 8.571428…, which must land as 8.57.
        try await withApp(app) { _ in
            let scenario = try await makeConfiguredScenario(brightspaceUserID: "d2l-1")
            try await makePendingResult(
                submissionID: scenario.submissionID,
                json: pointsJSON(earned: 6, total: 7),
                pendingSince: Date().addingTimeInterval(-3600)
            )
            let fake = FakeBrightSpaceGrading(
                gradeObject: BrightSpaceGradeObject(
                    id: "go-456", name: "Lab", maxPoints: 10, gradeType: "Numeric", canExceed: false))

            let processed = try await sweep(client: fake)

            #expect(processed == 1)
            let pushes = await fake.pushes
            let pushed = try #require(pushes.first?.earnedPoints)
            #expect(abs(pushed - 8.57) < 0.0001)
        }
    }

    // MARK: Grade selection

    private func overrideToHalf(_ scenario: (setupID: String, submissionID: String, userID: UUID)) async throws {
        try await applyGradeOverride(
            testSetupID: scenario.setupID, studentUserID: scenario.userID, percent: 50,
            note: nil, grantedByUserID: nil, on: app.db)
    }

    /// An override stores a percent, so it needs a points total. When the
    /// manifest gives no points, the total is the largest total that any of
    /// the student's results records.
    @Test func anOverrideWithNoManifestTotalUsesTheLargestResultTotal() async throws {
        try await withApp(app) { _ in
            let scenario = try await makeConfiguredScenario()
            try await makeTestResult(
                on: app, submissionID: scenario.submissionID, collectionJSON: pointsJSON(earned: 3, total: 8))
            try await makeTestResult(
                on: app, submissionID: scenario.submissionID, collectionJSON: pointsJSON(earned: 1, total: 20))
            try await overrideToHalf(scenario)

            let grade = try #require(
                try await bestGradeForStudent(
                    userID: scenario.userID, testSetupID: scenario.setupID, db: app.db))
            #expect(grade.total == 20)
            #expect(grade.points == 10)
        }
    }

    /// With no total in the manifest and none in any result, an override has
    /// nothing to scale onto, and the selection refuses.
    @Test func anOverrideWithNoTotalAnywhereIsMissingPoints() async throws {
        try await withApp(app) { _ in
            let scenario = try await makeConfiguredScenario()
            try await makeTestResult(on: app, submissionID: scenario.submissionID)
            try await overrideToHalf(scenario)

            await #expect(throws: GradeSelectionError.missingPoints) {
                _ = try await bestGradeForStudent(
                    userID: scenario.userID, testSetupID: scenario.setupID, db: app.db)
            }
        }
    }

    /// A result that records a pass count and no points total gives its pass
    /// count as the earned points, on the manifest total.
    @Test func aPassCountResultIsTakenOnTheManifestTotal() async throws {
        try await withApp(app) { _ in
            let scenario = try await makeConfiguredScenario()
            let setup = try #require(try await APITestSetup.find(scenario.setupID, on: app.db))
            setup.manifest = pointsManifest(total: 4)
            try await setup.save(on: app.db)
            try await makeTestResult(
                on: app, submissionID: scenario.submissionID,
                collectionJSON: #"{"outcomes":[],"passCount":3,"totalTests":4}"#)

            let grade = try #require(
                try await bestGradeForStudent(
                    userID: scenario.userID, testSetupID: scenario.setupID, db: app.db))
            #expect(grade.points == 3)
            #expect(grade.total == 4)
        }
    }

    /// The same pass-count result with no manifest total has no denominator,
    /// so the selection refuses instead of pushing a bare count.
    @Test func aPassCountResultWithNoTotalAnywhereIsMissingPoints() async throws {
        try await withApp(app) { _ in
            let scenario = try await makeConfiguredScenario()
            try await makeTestResult(
                on: app, submissionID: scenario.submissionID,
                collectionJSON: #"{"outcomes":[],"passCount":3,"totalTests":4}"#)

            await #expect(throws: GradeSelectionError.missingPoints) {
                _ = try await bestGradeForStudent(
                    userID: scenario.userID, testSetupID: scenario.setupID, db: app.db)
            }
        }
    }
}

/// `isRetryableSyncError` is a pure function, so this test needs no app.
@Suite struct BrightSpaceSyncErrorClassificationTests {
    @Test func isRetryableSyncErrorClassification() {
        #expect(isRetryableSyncError(BrightSpaceSyncError.gradePushFailed(status: 503, body: "")))
        #expect(isRetryableSyncError(BrightSpaceSyncError.gradePushFailed(status: 429, body: "")))
        #expect(isRetryableSyncError(BrightSpaceSyncError.gradePushFailed(status: 500, body: "")))
        #expect(!isRetryableSyncError(BrightSpaceSyncError.gradePushFailed(status: 400, body: "")))
        #expect(!isRetryableSyncError(BrightSpaceSyncError.gradePushFailed(status: 403, body: "")))
        #expect(!isRetryableSyncError(BrightSpaceSyncError.missingPoints))
        // A non-BrightSpace error (transport/timeout) is treated as transient.
        struct TransportError: Error {}
        #expect(isRetryableSyncError(TransportError()))
    }
}

// MARK: - Sweep paths through the real client: fixture

/// A course bound to an org unit, a setup whose suite is worth 10 points, an
/// assignment linked to a LEARN grade item, and one student.
private struct SweepGapFixture {
    let setupID: String
    let userID: UUID

    static let orgUnitID = "ou-gap"
    static let gradeObjectID = "go-gap"

    static func make(on app: Application, studentID: String?) async throws -> SweepGapFixture {
        let course = try await makeTestCourse(on: app, code: "BSGAP")
        course.brightspaceOrgUnitID = orgUnitID
        try await course.save(on: app.db)
        let courseID = try course.requireID()

        let setupID = "ts_\(UUID().uuidString.lowercased().prefix(8))"
        let manifest = #"""
            {"schemaVersion":1,"requiredFiles":[],"testSuites":[{"tier":"public","script":"t1.sh","points":10}],"timeLimitSeconds":10,"makefile":null}
            """#
        _ = try await makeTestSetup(on: app, id: setupID, courseID: courseID, manifest: manifest)
        let assignment = try await makeTestAssignment(
            on: app, testSetupID: setupID, courseID: courseID, title: "Gap Lab")
        assignment.brightspaceGradeObjectID = gradeObjectID
        try await assignment.save(on: app.db)

        let user = try await makeTestUser(on: app, username: "gap_\(UUID().uuidString.lowercased().prefix(6))")
        user.studentID = studentID
        try await user.save(on: app.db)
        return SweepGapFixture(setupID: setupID, userID: try user.requireID())
    }

    /// A student submission with one result pending since an hour ago.
    @discardableResult
    func pendingResult(
        on app: Application, earned: Int, kind: String = APISubmission.Kind.student
    )
        async throws -> APIResult
    {
        let submissionID = "sub_\(UUID().uuidString.lowercased().prefix(8))"
        _ = try await makeTestSubmission(
            on: app, id: submissionID, setupID: setupID, userID: userID, kind: kind)
        let result = try await makeTestResult(
            on: app, submissionID: submissionID,
            collectionJSON: #"{"earnedPoints":\#(earned),"totalPoints":10}"#)
        result.brightspaceSyncPending = true
        result.brightspacePendingSince = Date().addingTimeInterval(-3600)
        try await result.save(on: app.db)
        return result
    }
}

/// Answers the version discovery with 404 (the fallback versions apply) and
/// hands every other request to `rest`.
private func sweepGapScript(
    _ rest: @escaping @Sendable (HTTPMethod, String) -> ScriptedValenceReply
) -> ScriptedValenceClient.Script {
    { method, url, _ in
        url.contains("/versions/") ? ScriptedValenceReply(.notFound) : rest(method, url)
    }
}

private func sweepGapCalls(_ sent: NIOLockedValueBox<[ScriptedValenceRequest]>) -> [ScriptedValenceRequest] {
    sent.withLockedValue { $0 }.filter { !$0.url.contains("/versions/") }
}

// MARK: - Sweep paths

@Suite(.serialized, .timeLimit(.minutes(3))) struct BrightSpaceSyncSweepClientTests {

    /// A classlist read that fails is not an authoritative "not enrolled":
    /// the sweep logs it and resolves the student through the org-level
    /// student-number lookup, then pushes and caches the resolved id.
    @Test func aClasslistOutageFallsBackToTheStudentNumberLookup() async throws {
        try await withTestApp(prefix: "chickadee-bs-gap") { app in
            let capture = CapturedLog(minimumLevel: .warning)
            app.logger = capture.logger
            let fixture = try await SweepGapFixture.make(on: app, studentID: "stu-gap")
            let result = try await fixture.pendingResult(on: app, earned: 7)
            let sent = app.useScriptedValence(
                sweepGapScript { method, url in
                    if url.contains("/classlist/") { return ScriptedValenceReply(.internalServerError) }
                    if url.contains("/users/?orgDefinedId=") {
                        return ScriptedValenceReply(.ok, #"{"Items":[{"UserId":777}],"PagingInfo":null}"#)
                    }
                    if method == .PUT { return ScriptedValenceReply(.ok) }
                    // The grade-object read: 404 means no scaling and no type check.
                    return ScriptedValenceReply(.notFound)
                })
            let client = BrightSpaceAPIClient(config: .scriptedTest)

            let processed = try await sweepBrightSpaceGradeSync(
                on: app.db, debounceSecs: 90, resolveClient: { _ in client },
                logger: app.logger, application: app)

            #expect(processed == 1)
            let calls = sweepGapCalls(sent)
            #expect(calls.contains { $0.url.contains("/users/?orgDefinedId=stu-gap") })
            let puts = calls.filter { $0.method == .PUT }
            #expect(puts.count == 1)
            #expect(puts.first?.url.contains("/grades/\(SweepGapFixture.gradeObjectID)/values/777") == true)
            #expect(!capture.messages(containing: "BrightSpace classlist resolve failed for org unit ou-gap").isEmpty)

            let user = try #require(try await APIUser.find(fixture.userID, on: app.db))
            #expect(user.brightspaceUserID == "777")
            let reloaded = try #require(try await APIResult.find(result.id, on: app.db))
            #expect(reloaded.brightspaceSyncPending == false)
            #expect(reloaded.brightspaceSyncedAt != nil)
            #expect(reloaded.brightspaceSyncError == nil)
        }
    }

    /// An override set while the student had no submissions flags the
    /// override row; a submission before the next sweep flags a result for
    /// the same (student, setup). The sweep pushes once, through the result,
    /// and clears the override row's redundant flag without marking it synced.
    @Test func aPendingOverrideWhoseStudentHasAPendingResultIsPushedOnce() async throws {
        try await withTestApp(prefix: "chickadee-bs-gap") { app in
            let fixture = try await SweepGapFixture.make(on: app, studentID: "stu-both")
            try await applyGradeOverride(
                testSetupID: fixture.setupID, studentUserID: fixture.userID, percent: 50,
                note: nil, grantedByUserID: nil, on: app.db)
            let override = try #require(try await APIGradeOverride.query(on: app.db).first())
            #expect(override.brightspaceSyncPending == true)
            override.brightspacePendingSince = Date().addingTimeInterval(-3600)
            try await override.save(on: app.db)
            let result = try await fixture.pendingResult(on: app, earned: 9)

            let classlist =
                #"{"Objects":[{"Identifier":"d2l-both","OrgDefinedId":"stu-both","Username":"x"}],"Next":null}"#
            let sent = app.useScriptedValence(
                sweepGapScript { method, url in
                    if url.contains("/classlist/") { return ScriptedValenceReply(.ok, classlist) }
                    if method == .PUT { return ScriptedValenceReply(.ok) }
                    return ScriptedValenceReply(.notFound)
                })
            let client = BrightSpaceAPIClient(config: .scriptedTest)

            let processed = try await sweepBrightSpaceGradeSync(
                on: app.db, debounceSecs: 90, resolveClient: { _ in client },
                logger: app.logger, application: app)

            #expect(processed == 1, "the result row only; the override row is not a second push")
            let puts = sweepGapCalls(sent).filter { $0.method == .PUT }
            #expect(puts.count == 1)
            #expect(puts.first?.url.contains("/values/d2l-both?") == true)

            let reloadedOverride = try #require(try await APIGradeOverride.find(override.id, on: app.db))
            #expect(reloadedOverride.brightspaceSyncPending == false)
            #expect(reloadedOverride.brightspaceSyncedAt == nil)
            let reloadedResult = try #require(try await APIResult.find(result.id, on: app.db))
            #expect(reloadedResult.brightspaceSyncPending == false)
            #expect(reloadedResult.brightspaceSyncedAt != nil)
        }
    }

    // MARK: Monitor

    /// One tick of the monitor runs the sweep, and the stored sync config's
    /// debounce wins over the app credentials' debounce. The row is a
    /// validation submission, so the tick needs no LEARN client: it clears
    /// the flag.
    @Test func theMonitorTickSweepsWithTheStoredConfigDebounce() async throws {
        try await withTestApp(prefix: "chickadee-bs-gap") { app in
            let monitor = app.brightSpaceGradeSyncMonitor
            #expect(monitor.name == "BrightSpace grade sync")
            #expect(monitor === app.brightSpaceGradeSyncMonitor)

            let fixture = try await SweepGapFixture.make(on: app, studentID: nil)
            let result = try await fixture.pendingResult(
                on: app, earned: 4, kind: APISubmission.Kind.validation)
            // An hour of credentials debounce would hold the row; the stored
            // config's 60 seconds releases it.
            app.brightSpaceAppCredentials = BrightSpaceAppCredentials(
                baseURL: "https://learn.example", appID: "app", appKey: "key", debounceSecs: 7200)
            app.brightSpaceSyncConfig = BrightSpaceSyncConfig(
                baseURL: "https://learn.example", appID: "app", appKey: "key",
                userID: "u", userKey: "k", debounceSecs: 60)
            defer {
                app.brightSpaceAppCredentials = nil
                app.brightSpaceSyncConfig = nil
            }

            await monitor.sweepOnce(application: app)
            let row = try await APIResult.find(result.id, on: app.db)
            let cleared = row?.brightspaceSyncPending == false

            #expect(cleared, "one tick clears the validation row")
        }
    }
}

// MARK: - IN-filter chunking

@Suite struct BrightSpaceSyncSweepChunkingTests {

    @Test func anEmptyListYieldsNoChunk() {
        let chunks: [[Int]] = chunkedForInFilter([])
        #expect(chunks.isEmpty)
    }

    @Test func aListAtTheLimitIsOneChunk() {
        let items = Array(0..<5000)
        #expect(chunkedForInFilter(items) == [items])
    }

    @Test func aListAboveTheLimitSplitsInOrderWithAShortTail() {
        let items = Array(0..<12_001)
        let chunks = chunkedForInFilter(items)
        #expect(chunks.map(\.count) == [5000, 5000, 2001])
        #expect(chunks.flatMap { $0 } == items)
    }
}
