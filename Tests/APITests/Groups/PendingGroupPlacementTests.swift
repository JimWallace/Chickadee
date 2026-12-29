// Tests/APITests/Groups/PendingGroupPlacementTests.swift
//
// The LEARN lab of a student who has not signed in yet (docs/lab-groups.md,
// "Pending students"), against an in-memory LEARN: the sync records each
// matched pre-enrolment's lab and never makes it a member; a later sync
// moves or drops it; the first sign-in (and the Register button) puts the
// student in the stored lab; a removed pre-enrolment, a removed group and a
// change of source leave no row; the Groups tab counts and lists enrolled
// and pending students; the Students tab shows a pending row's lab; and a
// student cannot read the Groups tab.

import Core
import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import APIServer

/// LEARN as the sync reads it: the classlist and the course's Sections.
private struct PendingFakeLearn: BrightSpaceGrading {
    var classlist: [BrightSpaceClasslistEntry] = []
    var sections: [BrightSpaceGroup] = []

    func lookupUserID(orgDefinedId: String, on application: Application) async throws -> String? { nil }
    func fetchClasslist(
        orgUnitID: String, on application: Application
    ) async throws -> [BrightSpaceClasslistEntry] { classlist }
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
    func fetchGroups(
        orgUnitID: String, categoryID: String, on application: Application
    ) async throws -> [BrightSpaceGroup] { [] }
    func fetchSections(
        orgUnitID: String, on application: Application
    ) async throws -> [BrightSpaceGroup] { sections }
}

@Suite(.serialized) final class PendingGroupPlacementTests {

    let app: Application

    init() async throws {
        self.app = try await makeTestApp(prefix: "chickadee-pending-labs")
    }

    private struct Fixture {
        let courseID: UUID
        let set: APICourseGroupSet
        /// Enrolled, D2L 501.
        let ada: UUID
        /// Pending, D2L 601.
        let pendingBea: UUID
        /// Pending, D2L 602.
        let pendingCal: UUID
        /// Pending, not on the classlist.
        let pendingDee: UUID
    }

    /// A course bound to LEARN org unit 900 with a Sections set, one enrolled
    /// student and three pre-enrolments. `code` keeps usernames apart across
    /// tests, which share nothing but the pool.
    private func fixture(_ code: String) async throws -> Fixture {
        let course = try await makeTestCourse(on: app, code: code, mode: .closed)
        course.brightspaceOrgUnitID = "900"
        try await course.save(on: app.db)
        let courseID = try course.requireID()
        let set = APICourseGroupSet(courseID: courseID, name: "Labs", source: .learnSections)
        try await set.save(on: app.db)
        let ada = try await makeTestStudent(on: app, username: "\(code)_ada").requireID()
        try await makeTestEnrollment(on: app, userID: ada, courseID: courseID)
        var pending: [UUID] = []
        for name in ["bea", "cal", "dee"] {
            let row = APIPreEnrollment(courseID: courseID, username: "\(code)_\(name)")
            try await row.save(on: app.db)
            pending.append(try row.requireID())
        }
        return Fixture(
            courseID: courseID, set: set, ada: ada, pendingBea: pending[0], pendingCal: pending[1],
            pendingDee: pending[2])
    }

    /// The classlist as LEARN sends it: Bea's username with stray case and
    /// whitespace, which the match normalises.
    private func learn(_ code: String, _ sections: [BrightSpaceGroup]) -> PendingFakeLearn {
        PendingFakeLearn(
            classlist: [
                BrightSpaceClasslistEntry(orgDefinedID: "20000001", username: "\(code)_ada", userID: "501"),
                BrightSpaceClasslistEntry(
                    orgDefinedID: "20000002", username: " \(code.uppercased())_BEA ", userID: "601"),
                BrightSpaceClasslistEntry(orgDefinedID: nil, username: "\(code)_cal", userID: "602"),
            ],
            sections: sections)
    }

    private func labs(_ lab101: [String], _ lab102: [String]) -> [BrightSpaceGroup] {
        [
            BrightSpaceGroup(groupID: "70", name: "Lab 101", enrollments: lab101),
            BrightSpaceGroup(groupID: "71", name: "Lab 102", enrollments: lab102),
        ]
    }

    @discardableResult
    private func sync(
        _ f: Fixture, _ client: PendingFakeLearn
    ) async throws -> CourseGroupStore.SyncResult? {
        try await syncLearnGroupSet(f.set, orgUnitID: "900", client: client, on: app.db, application: app)
    }

    private func groupID(_ f: Fixture, external: String) async throws -> UUID {
        let rows = try await CourseGroupStore.groups(inSet: try f.set.requireID(), includingRemoved: true, on: app.db)
        return try #require(rows.first { $0.externalID == external }?.id)
    }

    private func pending(_ f: Fixture) async throws -> [UUID: UUID] {
        try await CourseGroupStore.pendingGroupIDsByPreEnrollment(inSet: try f.set.requireID(), on: app.db)
    }

    // MARK: - The sync

    @Test func theSyncRecordsEachPendingStudentsLabAndMakesNoMember() async throws {
        try await withApp(app) { _ in
            let f = try await fixture("PND1")
            let result = try await sync(f, learn("pnd1", labs(["501", "601"], ["602"])))
            #expect(result?.placed == 1)
            #expect(result?.pendingPlaced == 2)

            let lab101 = try await groupID(f, external: "70")
            let lab102 = try await groupID(f, external: "71")
            let placements = try await pending(f)
            #expect(placements[f.pendingBea] == lab101, "matched despite case and whitespace")
            #expect(placements[f.pendingCal] == lab102)
            #expect(placements[f.pendingDee] == nil, "not on the classlist")

            let members = try await CourseGroupStore.groupIDsByUser(inSet: try f.set.requireID(), on: app.db)
            #expect(members.count == 1, "a pending student is never a member")
            #expect(members[f.ada] == lab101)
        }
    }

    @Test func aLaterSyncMovesAndDropsPendingLabs() async throws {
        try await withApp(app) { _ in
            let f = try await fixture("PND2")
            try await sync(f, learn("pnd2", labs(["601"], ["602"])))
            try await sync(f, learn("pnd2", labs([], ["601"])))
            let placements = try await pending(f)
            #expect(placements[f.pendingBea] == (try await groupID(f, external: "71")))
            #expect(placements[f.pendingCal] == nil, "in no LEARN group now")
        }
    }

    // MARK: - The first sign-in

    @Test func aPendingStudentWhoSignsInLandsInTheStoredLab() async throws {
        try await withApp(app) { app in
            let f = try await fixture("PND3")
            try await sync(f, learn("pnd3", labs(["601"], ["602"])))
            let lab101 = try await groupID(f, external: "70")

            let bea = try await makeTestStudent(on: app, username: "PND3_bea")
            let claimed = await resolvePendingPreEnrollments(for: bea, db: app.db, logger: app.logger)
            #expect(claimed == [f.courseID])

            let beaID = try bea.requireID()
            #expect(
                try await CourseGroupStore.groupID(ofUser: beaID, inSet: try f.set.requireID(), on: app.db) == lab101)
            #expect(try await APIPreEnrollment.find(f.pendingBea, on: app.db) == nil)
            #expect(try await pending(f)[f.pendingBea] == nil, "the placement goes with its pre-enrolment")

            // The next sync still follows LEARN.
            try await sync(f, learn("pnd3", labs([], ["601", "602"])))
            #expect(
                try await CourseGroupStore.groupID(ofUser: beaID, inSet: try f.set.requireID(), on: app.db)
                    == (try await groupID(f, external: "71")))
        }
    }

    @Test func aStoredLabInARemovedGroupPlacesNobody() async throws {
        try await withApp(app) { app in
            let f = try await fixture("PND4")
            try await sync(f, learn("pnd4", labs(["601"], ["602"])))
            // LEARN drops Lab 101: the group is removed, and its placements go.
            try await sync(
                f,
                learn("pnd4", [BrightSpaceGroup(groupID: "71", name: "Lab 102", enrollments: ["602"])]))
            #expect(try await pending(f)[f.pendingBea] == nil)
            #expect(try await pending(f)[f.pendingCal] != nil)

            let bea = try await makeTestStudent(on: app, username: "PND4_bea")
            await resolvePendingPreEnrollments(for: bea, db: app.db, logger: app.logger)
            #expect(
                try await CourseGroupStore.groupID(
                    ofUser: try bea.requireID(), inSet: try f.set.requireID(), on: app.db)
                    == nil)
        }
    }

    /// A course with one set of `source` and one group, a pre-enrolment, and
    /// a pending placement of that pre-enrolment in the group, written by
    /// hand. A sync or a change of source deletes a placement that a sign-in
    /// must skip, so only a hand-written row reaches each refusal.
    private func handPlacement(
        _ code: String, source: CourseGroupSource, removed: Bool = false
    ) async throws -> (set: APICourseGroupSet, group: APICourseGroup, preEnrollmentID: UUID) {
        let courseID = try await makeTestCourse(on: app, code: code, mode: .closed).requireID()
        let set = APICourseGroupSet(courseID: courseID, name: "Labs", source: source)
        try await set.save(on: app.db)
        let setID = try set.requireID()
        let group = APICourseGroup(setID: setID, name: "Lab 101", sortOrder: 0, externalID: "70")
        group.removedAt = removed ? Date() : nil
        try await group.save(on: app.db)
        let pre = APIPreEnrollment(courseID: courseID, username: "\(code.lowercased())_bea")
        try await pre.save(on: app.db)
        let preEnrollmentID = try pre.requireID()
        try await APIPendingGroupPlacement(
            preEnrollmentID: preEnrollmentID, setID: setID, groupID: try group.requireID()
        ).save(on: app.db)
        return (set, group, preEnrollmentID)
    }

    @Test func aSignInJoinsOnlyAnActiveGroupOfASyncedSetWhereTheStudentHasNoGroup() async throws {
        try await withApp(app) { app in
            let synced = try await handPlacement("PND9A", source: .learnSections)
            let manual = try await handPlacement("PND9B", source: .manual)
            let removed = try await handPlacement("PND9C", source: .learnSections, removed: true)
            let already = try await handPlacement("PND9D", source: .learnSections)
            let bea = try await makeTestStudent(on: app, username: "pnd9_bea").requireID()

            let other = APICourseGroup(
                setID: try already.set.requireID(), name: "Lab 102", sortOrder: 1, externalID: "71")
            try await other.save(on: app.db)
            try await APICourseGroupMembership(
                setID: try already.set.requireID(), groupID: try other.requireID(), userID: bea
            ).save(on: app.db)

            let cases: [(name: String, placement: (APICourseGroupSet, APICourseGroup, UUID), joins: Int)] = [
                ("a synced set and an active group", synced, 1),
                ("a manual set", manual, 0),
                ("a removed group", removed, 0),
                ("a set where the student already has a group", already, 0),
            ]
            for item in cases {
                let (set, group, preEnrollmentID) = item.placement
                let joined = try await CourseGroupStore.placeClaimedStudent(
                    userID: bea, preEnrollmentID: preEnrollmentID, on: app.db)
                #expect(joined == item.joins, "\(item.name)")
                let member = try await CourseGroupStore.groupID(ofUser: bea, inSet: try set.requireID(), on: app.db)
                #expect((member == group.id) == (item.joins == 1), "\(item.name)")
            }
            #expect(
                try await CourseGroupStore.groupID(ofUser: bea, inSet: try already.set.requireID(), on: app.db)
                    == other.id,
                "the newer membership is kept")
        }
    }

    // MARK: - No dangling rows

    @Test func aRemovedPreEnrollmentOrAChangeOfSourceLeavesNoPlacement() async throws {
        try await withApp(app) { _ in
            let f = try await fixture("PND5")
            try await sync(f, learn("pnd5", labs(["601"], ["602"])))
            try await APIPreEnrollment.query(on: app.db).filter(\.$id == f.pendingBea).delete()
            #expect(try await pending(f).keys.sorted() == [f.pendingCal])

            try await CourseGroupStore.setSource(.manual, courseID: f.courseID, on: app.db)
            #expect(try await pending(f).isEmpty)
        }
    }

    // MARK: - The Groups and Students tabs

    private func signIn(_ username: String, role: CourseRole, courseID: UUID) async throws -> String {
        let cookie = try await loginUser(username: username, password: "pw", role: "student", on: app)
        let user = try #require(try await APIUser.query(on: app.db).filter(\.$username == username).first())
        try await APICourseEnrollment(userID: try user.requireID(), courseID: courseID, role: role).save(on: app.db)
        return cookie
    }

    @Test func theGroupsTabCountsAndListsEnrolledAndPendingStudents() async throws {
        try await withApp(app) { app in
            let f = try await fixture("PND6")
            try await sync(f, learn("pnd6", labs(["501", "601"], ["602"])))
            let ada = try #require(try await APIUser.find(f.ada, on: app.db))
            ada.studentID = "20000001"
            try await ada.save(on: app.db)
            let ta = try await signIn("pnd6_ta", role: .ta, courseID: f.courseID)

            let page = try await getHTML("/instructor/groups", cookie: ta, on: app)
            #expect(page.contains("1 student · 1 pending"), "Lab 101")
            #expect(page.contains("0 students · 1 pending"), "Lab 102")
            #expect(page.contains("Students in Lab 101"), "each lab opens its roster")
            #expect(page.contains("PND6_ada"))
            #expect(!page.contains("20000001"), "the lab roster shows no student number")
            #expect(page.contains("PND6_bea"))
            #expect(page.contains(">Pending<"), "a pending student is marked")
            #expect(!page.contains("PND6_dee"), "not on the classlist, so in no lab")

            let roster = try await getHTML("/instructor/students", cookie: ta, on: app)
            #expect(
                roster.contains(#"<span class="text-muted">Lab 101</span>"#), "a pending row shows its LEARN lab, muted"
            )
            #expect(roster.contains(#"<span class="text-muted">Lab 102</span>"#))
        }
    }

    @Test func aManualSetListsItsEnrolledMembersWithoutStudentNumbers() async throws {
        try await withApp(app) { app in
            let courseID = try await makeTestCourse(on: app, code: "PND7", mode: .closed).requireID()
            let set = try await CourseGroupStore.createSet(courseID: courseID, name: "Teams", on: app.db)
            let group = try await CourseGroupStore.addGroup(named: "Team A", to: set, on: app.db)
            let adaUser = try await makeTestStudent(on: app, username: "pnd7_ada")
            adaUser.studentID = "20000077"
            try await adaUser.save(on: app.db)
            let ada = try adaUser.requireID()
            try await makeTestEnrollment(on: app, userID: ada, courseID: courseID)
            try await CourseGroupStore.setMembership(userID: ada, groupID: group.id, in: set, on: app.db)
            let instructor = try await signIn("pnd7_inst", role: .instructor, courseID: courseID)

            let page = try await getHTML("/instructor/groups", cookie: instructor, on: app)
            #expect(page.contains("Students in Team A"))
            #expect(page.contains("pnd7_ada"))
            #expect(!page.contains("20000077"), "the lab roster shows no student number")
            #expect(!page.contains(">Pending<"))
        }
    }

    @Test func aStudentCannotReadTheLabRosters() async throws {
        try await withApp(app) { app in
            let f = try await fixture("PND8")
            try await sync(f, learn("pnd8", labs(["501", "601"], [])))
            let student = try await signIn("pnd8_stu", role: .student, courseID: f.courseID)
            let response = try await getResponse("/instructor/groups", cookie: student, on: app)
            #expect(response.status == .forbidden)
            #expect(!response.body.string.contains("PND8_bea"))
        }
    }
}
