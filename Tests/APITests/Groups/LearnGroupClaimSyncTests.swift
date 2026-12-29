// Tests/APITests/Groups/LearnGroupClaimSyncTests.swift
//
// The LEARN group sync that a first sign-in starts (`LearnGroupClaimSync.swift`,
// docs/lab-groups.md "The LEARN sync"). When a pre-enrolment becomes an
// enrolment, the course's synced group sets are read once in the background, so
// the student is placed without waiting for the 10-minute sweep. A manual set
// or an unlinked course reads nothing from LEARN. A LEARN failure is logged and
// never fails the sign-in. The gate allows one run per course per window and
// covers the claims that arrive while a run waits.

import Core
import Fluent
import Foundation
import NIOConcurrencyHelpers
import Testing
import Vapor
import VaporTesting

@testable import APIServer

/// LEARN with one section (D2L user 501 in it), counting each read.
private struct CountingLearn: BrightSpaceGrading {
    let reads: NIOLockedValueBox<Int>
    var fails = false

    struct Down: Error {}

    func lookupUserID(orgDefinedId: String, on application: Application) async throws -> String? { nil }
    func fetchClasslist(
        orgUnitID: String, on application: Application
    ) async throws -> [BrightSpaceClasslistEntry] {
        reads.withLockedValue { $0 += 1 }
        if fails { throw Down() }
        return [BrightSpaceClasslistEntry(orgDefinedID: nil, username: "claim_ada", userID: "501")]
    }
    func pushGrade(
        orgUnitID: String, gradeObjectID: String, bsUserID: String, earnedPoints: Double,
        on application: Application
    ) async throws {}
    func fetchGradeObject(
        orgUnitID: String, gradeObjectID: String, on application: Application
    ) async throws -> BrightSpaceGradeObject? { nil }
    func clearGrade(
        orgUnitID: String, gradeObjectID: String, bsUserID: String, on application: Application
    ) async throws {}
    func fetchSections(
        orgUnitID: String, on application: Application
    ) async throws -> [BrightSpaceGroup] {
        reads.withLockedValue { $0 += 1 }
        if fails { throw Down() }
        return [BrightSpaceGroup(groupID: "70", name: "Lab 101", enrollments: ["501"])]
    }
}

@Suite(.serialized, .timeLimit(.minutes(3))) struct LearnGroupClaimSyncTests {

    private struct Bound {
        let courseID: UUID
        let set: APICourseGroupSet
        let student: UUID
    }

    /// A course with a group set of `source`, bound to org unit 900 unless
    /// `orgUnitID` is nil, with claim_ada enrolled as a student.
    private func bound(
        _ code: String, source: CourseGroupSource = .learnSections, orgUnitID: String? = "900",
        on app: Application
    ) async throws -> Bound {
        let course = try await makeTestCourse(on: app, code: code, mode: .closed)
        course.brightspaceOrgUnitID = orgUnitID
        try await course.save(on: app.db)
        let courseID = try course.requireID()
        let set = APICourseGroupSet(courseID: courseID, name: "Labs", source: source)
        try await set.save(on: app.db)
        let student = try await makeTestStudent(on: app, username: "claim_ada").requireID()
        try await makeTestEnrollment(on: app, userID: student, courseID: courseID)
        return Bound(courseID: courseID, set: set, student: student)
    }

    private func run(
        _ b: Bound, client: CountingLearn, gate: LearnGroupClaimSyncGate = LearnGroupClaimSyncGate(),
        on app: Application
    ) async -> Int {
        await runLearnGroupSyncAfterClaim(
            courseID: b.courseID, application: app, gate: gate, window: 45,
            resolveClient: { _ in client })
    }

    private func placed(_ b: Bound, on app: Application) async throws -> Bool {
        try await CourseGroupStore.groupIDsByUser(inSet: try b.set.requireID(), on: app.db)[b.student] != nil
    }

    // MARK: - Which courses sync

    @Test func aClaimSyncsASyncedSetAndPlacesTheStudent() async throws {
        try await withTestApp { app in
            let b = try await bound("CLM1", on: app)
            let reads = NIOLockedValueBox(0)
            #expect(await run(b, client: CountingLearn(reads: reads), on: app) == 1)
            #expect(try await placed(b, on: app))
        }
    }

    @Test func aManualSetReadsNothingFromLearn() async throws {
        try await withTestApp { app in
            let b = try await bound("CLM2", source: .manual, on: app)
            let reads = NIOLockedValueBox(0)
            #expect(await run(b, client: CountingLearn(reads: reads), on: app) == 0)
            #expect(reads.withLockedValue { $0 } == 0)
        }
    }

    @Test func anUnlinkedCourseReadsNothingFromLearn() async throws {
        try await withTestApp { app in
            let b = try await bound("CLM3", orgUnitID: nil, on: app)
            let reads = NIOLockedValueBox(0)
            #expect(await run(b, client: CountingLearn(reads: reads), on: app) == 0)
            #expect(reads.withLockedValue { $0 } == 0)
        }
    }

    @Test func aLearnFailureIsSwallowed() async throws {
        try await withTestApp { app in
            let b = try await bound("CLM4", on: app)
            let reads = NIOLockedValueBox(0)
            #expect(await run(b, client: CountingLearn(reads: reads, fails: true), on: app) == 0)
            #expect(reads.withLockedValue { $0 } > 0)
            #expect(try await !placed(b, on: app))
        }
    }

    /// An archived course reads nothing and does not hold the gate: the
    /// check comes before the reservation.
    @Test func anArchivedCourseReadsNothingAndHoldsNoGate() async throws {
        try await withTestApp { app in
            let b = try await bound("CLM5", on: app)
            let course = try #require(try await APICourse.find(b.courseID, on: app.db))
            course.isArchived = true
            try await course.save(on: app.db)
            let reads = NIOLockedValueBox(0)
            let gate = LearnGroupClaimSyncGate()
            #expect(await run(b, client: CountingLearn(reads: reads), gate: gate, on: app) == 0)
            #expect(reads.withLockedValue { $0 } == 0)
            #expect(await gate.reserve(b.courseID, now: Date(), window: 45) == 0, "no run started the window")
        }
    }

    @Test func anEmptyOrgUnitReadsNothingFromLearn() async throws {
        try await withTestApp { app in
            let b = try await bound("CLM6", orgUnitID: "", on: app)
            let reads = NIOLockedValueBox(0)
            #expect(await run(b, client: CountingLearn(reads: reads), on: app) == 0)
            #expect(reads.withLockedValue { $0 } == 0)
        }
    }

    /// A change that lands after the first read of the course and its sets.
    enum LateChange: CaseIterable, Sendable {
        case archived, relinked, madeManual
    }

    /// The run reads the course and its sets again when it starts, because
    /// the gate's wait may outlast an archive, an unlink or a source change.
    /// The client resolver runs after the first read, so the change lands
    /// between the two reads.
    @Test(arguments: LateChange.allCases)
    func aChangeBeforeTheRunStartsStopsIt(_ change: LateChange) async throws {
        try await withTestApp { app in
            let b = try await bound("CLM7", on: app)
            let reads = NIOLockedValueBox(0)
            let synced = await runLearnGroupSyncAfterClaim(
                courseID: b.courseID, application: app, gate: LearnGroupClaimSyncGate(), window: 45,
                resolveClient: { course in
                    switch change {
                    case .archived:
                        course.isArchived = true
                        try await course.save(on: app.db)
                    case .relinked:
                        course.brightspaceOrgUnitID = "901"
                        try await course.save(on: app.db)
                    case .madeManual:
                        b.set.sourceRaw = CourseGroupSource.manual.rawValue
                        try await b.set.save(on: app.db)
                    }
                    return CountingLearn(reads: reads)
                })
            #expect(synced == 0)
            #expect(reads.withLockedValue { $0 } == 0)
        }
    }

    // MARK: - The gate

    /// A run marks its start on the gate, so the next claim waits for the
    /// window instead of being covered by a run that already happened.
    @Test func aRunStartsTheWindowOnTheGate() async throws {
        try await withTestApp { app in
            let b = try await bound("CLM8", on: app)
            let gate = LearnGroupClaimSyncGate()
            #expect(await run(b, client: CountingLearn(reads: NIOLockedValueBox(0)), gate: gate, on: app) == 1)
            let delay = try #require(
                await gate.reserve(b.courseID, now: Date(), window: 45), "the run released its reservation")
            #expect(delay > 0, "the next claim waits for the window that the run started")
        }
    }

    /// A claim inside the window waits for the end of the window before it
    /// reads LEARN.
    @Test func aClaimInsideTheWindowWaitsForTheWindow() async throws {
        try await withTestApp { app in
            let b = try await bound("CLM9", on: app)
            let gate = LearnGroupClaimSyncGate()
            await gate.started(b.courseID, at: Date())
            let reads = NIOLockedValueBox(0)
            let clock = ContinuousClock()
            let start = clock.now
            let synced = await runLearnGroupSyncAfterClaim(
                courseID: b.courseID, application: app, gate: gate, window: 1,
                resolveClient: { _ in CountingLearn(reads: reads) })
            #expect(synced == 1)
            #expect(clock.now - start >= .milliseconds(500), "the run waited for the window")
        }
    }

    /// A run that is cancelled while it waits reads nothing and releases its
    /// reservation, so a later claim is not covered by a run that never
    /// starts.
    @Test func aCancelledWaitReadsNothingAndReleasesTheGate() async throws {
        try await withTestApp { app in
            let b = try await bound("CLM10", on: app)
            let courseID = b.courseID
            let gate = LearnGroupClaimSyncGate()
            await gate.started(courseID, at: Date())
            let reads = NIOLockedValueBox(0)
            let (resolved, resolvedNow) = AsyncStream<Void>.makeStream()
            let task = Task {
                await runLearnGroupSyncAfterClaim(
                    courseID: courseID, application: app, gate: gate, window: 60,
                    resolveClient: { _ in
                        resolvedNow.yield()
                        return CountingLearn(reads: reads)
                    })
            }
            // The resolver runs after the database reads; from there to the
            // wait, nothing but the gate is awaited.
            var events = resolved.makeAsyncIterator()
            _ = await events.next()
            task.cancel()
            #expect(await task.value == 0)
            #expect(reads.withLockedValue { $0 } == 0)
            #expect(await gate.reserve(courseID, now: Date(), window: 60) != nil, "the reservation was released")
        }
    }

    @Test func theGateAllowsOneRunPerWindowAndCoversWaitingClaims() async {
        let gate = LearnGroupClaimSyncGate()
        let course = UUID()
        let now = Date()
        #expect(await gate.reserve(course, now: now, window: 45) == 0, "the first claim runs at once")
        #expect(await gate.reserve(course, now: now, window: 45) == nil, "a waiting run covers this claim")
        await gate.started(course, at: now)
        let delay = await gate.reserve(course, now: now.addingTimeInterval(5), window: 45)
        #expect(delay == 40, "a claim after the start waits for the end of the window")
        #expect(await gate.reserve(UUID(), now: now, window: 45) == 0, "courses are gated apart")
        await gate.abandon(course)
        #expect(await gate.reserve(course, now: now.addingTimeInterval(50), window: 45) == 0)
    }

    // MARK: - The sign-in

    /// TEST101 bound to org unit 900 with a connected sync identity and a
    /// Sections set, and a pending pre-enrolment for `username`.
    private func claimFixture(
        _ username: String, sections: ScriptedValenceReply, on app: Application
    ) async throws -> (tab: ScriptedLearnTab, set: APICourseGroupSet) {
        let tab = try await openScriptedLearnTab(
            app,
            script: scriptedLearn([
                "/sections/": sections,
                "/classlist/": ScriptedValenceReply(
                    .ok,
                    #"{"Items": [{"Identifier": "501", "Username": "\#(username)"}], "PagingInfo": {"Bookmark": "", "HasMoreItems": false}}"#
                ),
            ]))
        let set = APICourseGroupSet(courseID: tab.courseID, name: "Labs", source: .learnSections)
        try await set.save(on: app.db)
        try await APIPreEnrollment(courseID: tab.courseID, username: username).save(on: app.db)
        return (tab, set)
    }

    private func enrolled(_ username: String, courseID: UUID, on app: Application) async throws -> UUID? {
        guard let user = try await APIUser.query(on: app.db).filter(\.$username == username).first() else {
            return nil
        }
        let id = try user.requireID()
        let row = try await APICourseEnrollment.query(on: app.db)
            .filter(\.$course.$id == courseID).filter(\.$userID == id).first()
        return row == nil ? nil : id
    }

    @Test func theFirstSignInPlacesTheStudentInTheirLearnSection() async throws {
        try await withTestApp { app in
            let (tab, set) = try await claimFixture(
                "claim_first",
                sections: ScriptedValenceReply(.ok, #"[{"SectionId": 70, "Name": "Lab 101", "Enrollments": [501]}]"#),
                on: app)
            _ = try await loginUser(username: "claim_first", password: "pw", role: "user", on: app)
            let student = try #require(try await enrolled("claim_first", courseID: tab.courseID, on: app))
            await app.backgroundWork.drain()
            let groups = try await CourseGroupStore.groupIDsByUser(inSet: try set.requireID(), on: app.db)
            #expect(groups[student] != nil, "the sign-in placed the student without the sweep")
        }
    }

    @Test func aLearnFailureDoesNotBreakTheSignIn() async throws {
        try await withTestApp { app in
            let (tab, set) = try await claimFixture(
                "claim_down", sections: ScriptedValenceReply(.serviceUnavailable), on: app)
            let cookie = try await loginUser(username: "claim_down", password: "pw", role: "user", on: app)
            #expect(!cookie.isEmpty)
            let student = try #require(try await enrolled("claim_down", courseID: tab.courseID, on: app))
            await app.backgroundWork.drain()
            #expect(tab.calls.contains { $0.contains("/900/sections/") }, "the sign-in did try LEARN")
            let groups = try await CourseGroupStore.groupIDsByUser(inSet: try set.requireID(), on: app.db)
            #expect(groups[student] == nil)
        }
    }
}
