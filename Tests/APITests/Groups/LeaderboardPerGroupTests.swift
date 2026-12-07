// Tests/APITests/Groups/LeaderboardPerGroupTests.swift
//
// A leaderboard activity run once per lab group (docs/lab-groups.md, slice
// 3a): a ranked row goes to the group of the session the student had joined
// when they submitted; a submission made with no session open, or by a
// student who never joined, grades and does not rank; a student ranks in each
// lab they play, and an older course-wide row blocks nothing; each group reads
// its own board, on the page and on the projector, and a student reads only
// their own; and the kinds that do not rank per group yet refuse the flag.

import Core
import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import APIServer

@Suite(.serialized) final class LeaderboardPerGroupTests {

    let app: Application

    init() async throws {
        self.app = try await makeTestApp(prefix: "chickadee-leaderboard-groups")
    }

    private typealias Fixture = PerGroupActivityFixture

    private let setupID = "lbg_setup"

    /// A per-group best-metric activity with Lab 101 (ada) and Lab 102 (alan);
    /// grace is in no group.
    private func fixture(on app: Application) async throws -> Fixture {
        try await .make(
            on: app, code: "LBG1", setupID: setupID,
            activity: ClassActivity(kind: .bestMetric, leaderboardVisibility: .visible, runsPerGroup: true),
            students: [("lbg_ada", .a), ("lbg_alan", .b), ("lbg_grace", nil)])
    }

    private func outcome(metric: Double) -> TestOutcome {
        .stub(metric: metric)
    }

    /// Moves `userID` to `group`, as a TA does on the Groups tab: a member
    /// joins only their own lab's session.
    private func move(_ userID: UUID, to group: UUID) async throws {
        let groupRow = try #require(try await APICourseGroup.find(group, on: app.db))
        let set = try #require(try await APICourseGroupSet.find(groupRow.setID, on: app.db))
        try await CourseGroupStore.setMembership(userID: userID, groupID: group, in: set, on: app.db)
    }

    /// Makes a submission now and records its metric, as result ingest does.
    private func submit(_ userID: UUID, id: String, metric: Double) async throws {
        _ = try await makeTestSubmission(on: app, id: id, setupID: setupID, userID: userID)
        try await recordLeaderboardEntry(
            setup: try await requireTestSetup(setupID, on: app.db), userID: userID, submissionID: id,
            outcomes: [outcome(metric: metric)], reachedAt: Date(), on: app.db)
    }

    /// The student's row on one group's board.
    private func entry(_ userID: UUID, in group: UUID) async throws -> APIGroupLeaderboardEntry? {
        try await APIGroupLeaderboardEntry.query(on: app.db)
            .filter(\.$testSetupID == setupID)
            .filter(\.$groupID == group)
            .filter(\.$userID == userID)
            .first()
    }

    // MARK: - Ingest

    @Test func aRankedRowCarriesTheGroupOfTheSessionTheStudentJoined() async throws {
        try await withApp(app) { _ in
            let f = try await fixture(on: app)
            try await f.join(f.ada, to: f.labA, on: app.db)
            // grace is in no group and joins Lab 102's session by code.
            try await f.join(f.grace, to: f.labB, on: app.db)
            try await submit(f.ada, id: "lbg_s1", metric: 5)
            try await submit(f.grace, id: "lbg_s2", metric: 7)
            #expect(try await entry(f.ada, in: f.labA)?.metric == 5)
            #expect(try await entry(f.grace, in: f.labB)?.metric == 7)
            #expect(try await entry(f.ada, in: f.labB) == nil)
        }
    }

    @Test func aSubmissionWithNoSessionGradesAndDoesNotRank() async throws {
        try await withApp(app) { _ in
            let f = try await fixture(on: app)
            // alan is a member of Lab 102 but never joined its open session.
            try await ActivitySessionStore.open(assignmentID: f.assignmentID, groupID: f.labB, by: nil, on: app.db)
            try await submit(f.alan, id: "lbg_s3", metric: 9)
            #expect(try await entry(f.alan, in: f.labB) == nil, "membership alone does not rank")

            // ada joined, and the session closed before ada submitted.
            let session = try await f.join(f.ada, to: f.labA, on: app.db)
            try await ActivitySessionStore.close(session, now: Date().addingTimeInterval(-1), on: app.db)
            try await submit(f.ada, id: "lbg_s4", metric: 9)
            #expect(try await entry(f.ada, in: f.labA) == nil, "the board froze when the session closed")
        }
    }

    @Test func aStudentRanksInEachLabTheyPlayAndAnOlderRowBlocksNothing() async throws {
        try await withApp(app) { _ in
            let f = try await fixture(on: app)
            // A best from before the activity ran per group.
            try await APILeaderboardEntry(
                testSetupID: setupID, userID: f.ada, submissionID: "lbg_old", metric: 50, reachedAt: Date()
            ).save(on: app.db)
            try await f.join(f.ada, to: f.labA, on: app.db)
            try await submit(f.ada, id: "lbg_s7", metric: 5)
            try await move(f.ada, to: f.labB)
            try await f.join(f.ada, to: f.labB, on: app.db)
            try await submit(f.ada, id: "lbg_s8", metric: 3)
            #expect(try await entry(f.ada, in: f.labA)?.metric == 5, "the older, higher row does not block it")
            #expect(try await entry(f.ada, in: f.labB)?.metric == 3, "a second lab is a second board")
        }
    }

    @Test func aJoinAfterTheSubmissionDoesNotMoveIt() async throws {
        try await withApp(app) { _ in
            let f = try await fixture(on: app)
            try await f.join(f.ada, to: f.labA, on: app.db)
            _ = try await makeTestSubmission(on: app, id: "lbg_s9", setupID: setupID, userID: f.ada)
            try await move(f.ada, to: f.labB)
            // ada joins Lab 102 after submitting, before the result is graded.
            let labB = try await ActivitySessionStore.open(
                assignmentID: f.assignmentID, groupID: f.labB, by: nil, now: Date().addingTimeInterval(-60),
                on: app.db)
            let later = Date().addingTimeInterval(5)
            try await ActivitySessionStore.join(
                code: ActivitySessionCode.code(secret: labB.codeSecret, at: later), userID: f.ada, now: later,
                on: app.db)
            try await recordLeaderboardEntry(
                setup: try await requireTestSetup(setupID, on: app.db), userID: f.ada, submissionID: "lbg_s9",
                outcomes: [outcome(metric: 4)],
                reachedAt: Date(), on: app.db)
            #expect(try await entry(f.ada, in: f.labA)?.metric == 4, "ranked in the lab it was played in")
            #expect(try await entry(f.ada, in: f.labB) == nil)
        }
    }

    @Test func reEnteringTheSameCodeDuringGradingKeepsThePlace() async throws {
        try await withApp(app) { _ in
            let f = try await fixture(on: app)
            let labA = try await f.join(f.ada, to: f.labA, on: app.db)
            _ = try await makeTestSubmission(on: app, id: "lbg_s10", setupID: setupID, userID: f.ada)
            // ada types Lab 101's code again before the result is graded.
            let later = Date().addingTimeInterval(5)
            try await ActivitySessionStore.join(
                code: ActivitySessionCode.code(secret: labA.codeSecret, at: later), userID: f.ada, now: later,
                on: app.db)
            try await recordLeaderboardEntry(
                setup: try await requireTestSetup(setupID, on: app.db), userID: f.ada, submissionID: "lbg_s10",
                outcomes: [outcome(metric: 6)],
                reachedAt: Date(), on: app.db)
            #expect(try await entry(f.ada, in: f.labA)?.metric == 6)
        }
    }

    // MARK: - Reading

    @Test func eachGroupReadsItsOwnBoard() async throws {
        try await withApp(app) { app in
            let f = try await fixture(on: app)
            try await f.join(f.ada, to: f.labA, on: app.db)
            try await f.join(f.alan, to: f.labB, on: app.db)
            try await submit(f.ada, id: "lbg_s5", metric: 5)
            try await submit(f.alan, id: "lbg_s6", metric: 7)

            let setup = try #require(try await APITestSetup.find(setupID, on: app.db))
            let staff = try await makeTestUser(on: app, username: "lbg_ta", role: "student")
            try await APICourseEnrollment(userID: staff.requireID(), courseID: f.courseID, role: .ta).save(on: app.db)
            let reader = LeaderboardReader.page(user: staff, isStaff: true)
            let labA = try await buildLeaderboard(
                setup: setup, reader: reader, showAll: true, groupID: f.labA, on: app.db)
            let labB = try await buildLeaderboard(
                setup: setup, reader: reader, showAll: true, groupID: f.labB, on: app.db)
            #expect(labA.rows.map(\.username) == ["lbg_ada"])
            #expect(labB.rows.map(\.username) == ["lbg_alan"])

            let taCookie = try await loginUser(username: "lbg_ta", password: "pw", role: "student", on: app)
            let pageB = try await getHTML(
                "/testsetups/\(setupID)/leaderboard?group=\(f.labB.uuidString)", cookie: taCookie, on: app)
            #expect(pageB.contains("lbg_alan") && !pageB.contains("lbg_ada"), "staff pick a group's board")
            #expect(pageB.contains("Lab group"), "staff read a group picker")

            let present = try await getHTML(
                "/testsetups/\(setupID)/leaderboard?present=1&group=\(f.labA.uuidString)", cookie: taCookie,
                on: app)
            #expect(present.contains("group=\(f.labA.uuidString)"), "the projector refreshes the same group")

            let adaCookie = try await loginUser(username: "lbg_ada", password: "pw", role: "student", on: app)
            let studentPage = try await getHTML("/testsetups/\(setupID)/leaderboard", cookie: adaCookie, on: app)
            #expect(studentPage.contains("Lab 101"), "a student reads their own group's board")
            let asked = try await getHTML(
                "/testsetups/\(setupID)/leaderboard?group=\(f.labB.uuidString)", cookie: adaCookie, on: app)
            #expect(!asked.contains("Lab 102"), "a student cannot read another group's board")
        }
    }

    /// A staff member who is a member of a lab, and who names no group of the
    /// set, lands on their own lab's board, not on the set's first group.
    @Test func staffWhoNameNoGroupOfTheSetLandOnTheirOwnLab() async throws {
        try await withApp(app) { app in
            let f = try await fixture(on: app)
            try await f.join(f.ada, to: f.labA, on: app.db)
            try await f.join(f.alan, to: f.labB, on: app.db)
            try await submit(f.ada, id: "lbg_s11", metric: 5)
            try await submit(f.alan, id: "lbg_s12", metric: 7)

            let staff = try await makeTestUser(on: app, username: "lbg_ta2", role: "student")
            let staffID = try staff.requireID()
            try await APICourseEnrollment(userID: staffID, courseID: f.courseID, role: .ta).save(on: app.db)
            try await move(staffID, to: f.labB)

            let taCookie = try await loginUser(username: "lbg_ta2", password: "pw", role: "student", on: app)
            let ownBoard = try await getHTML("/testsetups/\(setupID)/leaderboard", cookie: taCookie, on: app)
            #expect(ownBoard.contains("lbg_alan") && !ownBoard.contains("lbg_ada"), "staff land on their own lab")
            let unknown = try await getHTML(
                "/testsetups/\(setupID)/leaderboard?group=\(UUID().uuidString)", cookie: taCookie, on: app)
            #expect(
                unknown.contains("lbg_alan") && !unknown.contains("lbg_ada"),
                "a group outside the set falls back to their own lab")
        }
    }

    /// A student with no live attendance sees a group they ranked in before
    /// the group they are a member of, and their own group when they ranked
    /// in none (`LeaderboardGroupScope.studentGroup`).
    @Test func aStudentWhoJoinedNoSessionSeesARankedGroupBeforeTheirOwn() async throws {
        try await withApp(app) { app in
            let f = try await fixture(on: app)
            // A session exists, so the attendance read runs and finds no row
            // for alan.
            try await f.join(f.ada, to: f.labA, on: app.db)

            let alanCookie = try await loginUser(username: "lbg_alan", password: "pw", role: "student", on: app)
            let member = try await getHTML("/testsetups/\(setupID)/leaderboard", cookie: alanCookie, on: app)
            #expect(member.contains("Lab 102") && !member.contains("Lab 101"), "with no ranking, their own group")

            // A row from an earlier run of Lab 101, which alan played.
            _ = try await makeTestSubmission(on: app, id: "lbg_s13", setupID: setupID, userID: f.alan)
            let ranked = APIGroupLeaderboardEntry()
            ranked.testSetupID = setupID
            ranked.groupID = f.labA
            ranked.userID = f.alan
            ranked.submissionID = "lbg_s13"
            ranked.metric = 4
            ranked.reachedAt = Date()
            try await ranked.save(on: app.db)

            let rankedPage = try await getHTML("/testsetups/\(setupID)/leaderboard", cookie: alanCookie, on: app)
            #expect(
                rankedPage.contains("Lab 101") && !rankedPage.contains("Lab 102"),
                "a group they ranked in beats membership")
        }
    }

    // MARK: - Authoring

    @Test(arguments: [ActivityKind.testsVersusImplementations])
    func aKindThatDoesNotRankPerGroupRefusesTheFlag(kind: ActivityKind) async throws {
        try await withApp(app) { app in
            _ = try await fixture(on: app)
            let setup = try #require(try await APITestSetup.find(setupID, on: app.db))
            let error = await #expect(throws: AppError.self) {
                try await ActivityAuthoring.setActivity(
                    setup: setup, to: ClassActivity(kind: kind, runsPerGroup: true), on: app.db)
            }
            #expect(error?.reason == ActivityAuthoring.runsPerGroupKindMessage)
        }
    }
}

private extension PerGroupActivityFixture {
    var ada: UUID { students[0] }
    var alan: UUID { students[1] }
    var grace: UUID { students[2] }
}
