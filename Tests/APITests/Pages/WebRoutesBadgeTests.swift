// Tests/APITests/Pages/WebRoutesBadgeTests.swift
//
// Split from WebRoutesTests.swift.  See WebRoutesHelpers.swift for the
// `withTestApp` lifecycle wrapper and free-function helpers.

import Core
import Fluent
import Foundation
import Testing
import VaporTesting

@testable import APIServer

@Suite struct WebRoutesBadgeTests {

    // MARK: - Class-wide badge award gating (v0.4.127)
    //
    // Class-wide badges (Pathfinder, Trailblazer, Speed Champion,
    // Minimalist) are class-LEVEL recognitions and only meaningful for
    // enrolled students.  Admin/instructor test submissions used to
    // earn — and lock in — these badges before any real student got
    // to attempt the assignment.  These tests pin down the fix at both
    // award sites:
    //   - Pathfinder: WebRoutes+Submission.swift, on submit
    //   - Trailblazer/Speed Champion/Minimalist: ClassAchievements.swift,
    //     on 100%-grade result post

    @Test func pathfinderNotAwardedToAdminSubmission() async throws {
        try await withTestApp { app in
            try await wrInsertSetup(id: "setup_pf_admin", on: app)
            try await wrInsertAssignment(
                testSetupID: "setup_pf_admin", title: "Pathfinder Test", isOpen: true, on: app
            )

            try await wrSubmitOnceAs(username: "admin_pf", role: "admin", setupID: "setup_pf_admin", on: app)

            let badges = try await APIClassAchievement.query(on: app.db)
                .filter(\.$testSetupID == "setup_pf_admin")
                .all()
            #expect(
                badges.isEmpty,
                "Admin submission must not earn Pathfinder. Found: \(badges.map(\.achievementID))")
        }
    }

    @Test func pathfinderAwardedToFirstStudentEvenAfterAdminSubmits() async throws {
        try await withTestApp { app in
            try await wrInsertSetup(id: "setup_pf_mixed", on: app)
            try await wrInsertAssignment(
                testSetupID: "setup_pf_mixed", title: "Pathfinder Test 2", isOpen: true, on: app
            )

            // Admin submits first — should NOT earn Pathfinder.
            try await wrSubmitOnceAs(username: "admin_pf2", role: "admin", setupID: "setup_pf_mixed", on: app)
            let afterAdmin = try await APIClassAchievement.query(on: app.db)
                .filter(\.$testSetupID == "setup_pf_mixed")
                .filter(\.$achievementID == "pathfinder")
                .first()
            #expect(afterAdmin == nil, "Admin submission should leave Pathfinder unawarded")

            // Real student submits next — should earn Pathfinder.
            try await wrSubmitOnceAs(username: "student_pf2", role: "student", setupID: "setup_pf_mixed", on: app)
            let badge = try #require(
                try await APIClassAchievement.query(on: app.db)
                    .filter(\.$testSetupID == "setup_pf_mixed")
                    .filter(\.$achievementID == "pathfinder")
                    .first(),
                "First STUDENT submission should earn Pathfinder, even when an admin submitted earlier"
            )
            let student = try await APIUser.query(on: app.db)
                .filter(\.$username == "student_pf2")
                .first()
            #expect(
                badge.userID == (try student?.requireID()),
                "Pathfinder must be held by the first-student submitter, not the admin")
        }
    }

    @Test func awardClassBadgesFor100PercentSkipsAdminAndInstructor() async throws {
        try await withTestApp { app in
            try await wrInsertSetup(id: "setup_100_gate", on: app)

            // Three users with distinct roles, all saved.
            let admin = APIUser(
                username: "admin_100", passwordHash: try testPasswordHash("pass"), role: "admin"
            )
            try await admin.save(on: app.db)
            let instructor = APIUser(
                username: "instructor_100", passwordHash: try testPasswordHash("pass"), role: "instructor"
            )
            try await instructor.save(on: app.db)
            let student = APIUser(
                username: "student_100", passwordHash: try testPasswordHash("pass"), role: "student"
            )
            try await student.save(on: app.db)

            // Class badges gate on the per-course enrollment role now (#417 Slice
            // G2): enrol each in the setup's course (CS101). The global role seeds
            // the per-course role — admin/instructor become staff (no badge), the
            // student becomes a per-course `.student` (earns badges).
            for user in [admin, instructor, student] { try await wrEnrollUser(user, on: app) }

            // Admin call — must persist no badges.
            try await awardClassBadgesFor100Percent(
                setup: try await requireTestSetup("setup_100_gate", on: app.db),
                userID: try admin.requireID(),
                submissionID: "sub_admin_100",
                executionTimeMs: 100,
                attemptNumber: 1,
                on: app.db
            )
            let afterAdmin = try await APIClassAchievement.query(on: app.db)
                .filter(\.$testSetupID == "setup_100_gate")
                .all()
            #expect(
                afterAdmin.isEmpty,
                "Admin's 100% submission must not earn class-wide badges. Found: \(afterAdmin.map(\.achievementID))"
            )

            // Instructor call — also must persist no badges.
            try await awardClassBadgesFor100Percent(
                setup: try await requireTestSetup("setup_100_gate", on: app.db),
                userID: try instructor.requireID(),
                submissionID: "sub_instr_100",
                executionTimeMs: 50,
                attemptNumber: 1,
                on: app.db
            )
            let afterInstructor = try await APIClassAchievement.query(on: app.db)
                .filter(\.$testSetupID == "setup_100_gate")
                .all()
            #expect(
                afterInstructor.isEmpty,
                "Instructor's 100% submission must not earn class-wide badges. Found: \(afterInstructor.map(\.achievementID))"
            )

            // Student call — should award all three (Trailblazer + Speed Champion + Minimalist).
            try await awardClassBadgesFor100Percent(
                setup: try await requireTestSetup("setup_100_gate", on: app.db),
                userID: try student.requireID(),
                submissionID: "sub_student_100",
                executionTimeMs: 200,
                attemptNumber: 2,
                on: app.db
            )
            let afterStudent = try await APIClassAchievement.query(on: app.db)
                .filter(\.$testSetupID == "setup_100_gate")
                .all()
            let earned = Set(afterStudent.map(\.achievementID))
            #expect(
                earned == ["trailblazer", "speed_champion", "minimalist"],
                "Student's 100% submission should earn all three class-wide badges. Got: \(earned)")
            for badge in afterStudent {
                #expect(
                    badge.userID == (try student.requireID()),
                    "Badge \(badge.achievementID) should belong to the student, not admin/instructor")
            }
        }
    }

    // MARK: - Class records: who holds each one, and in which setup

    // Mutation batch 33 (`ClassAchievements.swift`). Hand mutants survived the
    // tests above: the first-to-solve check without its setup filter or its
    // achievement filter, Minimalist ranked by run time, Speed Champion ranked
    // by attempt count, and a record that moves without its submission ID.
    // Each one gives a student a badge that is not theirs, or keeps a badge
    // from the student who earned it.
    @Test func classRecordsMoveOnlyOnABetterValueAndStayInTheirOwnSetup() async throws {
        try await withTestApp { app in
            try await wrInsertSetup(id: "setup_rec_a", on: app)
            try await wrInsertSetup(id: "setup_rec_b", on: app)
            let first = APIUser(username: "student_rec1", passwordHash: try testPasswordHash("pass"), role: "student")
            try await first.save(on: app.db)
            let second = APIUser(username: "student_rec2", passwordHash: try testPasswordHash("pass"), role: "student")
            try await second.save(on: app.db)
            for user in [first, second] { try await wrEnrollUser(user, on: app) }
            let firstID = try first.requireID()
            let secondID = try second.requireID()
            let setupA = try await requireTestSetup("setup_rec_a", on: app.db)
            let setupB = try await requireTestSetup("setup_rec_b", on: app.db)

            func holders(_ setupID: String) async throws -> [String: (UUID, String)] {
                let rows = try await APIClassAchievement.query(on: app.db)
                    .filter(\.$testSetupID == setupID)
                    .all()
                return Dictionary(uniqueKeysWithValues: rows.map { ($0.achievementID, ($0.userID, $0.submissionID)) })
            }

            // The first student submits, then reaches 100% in setup A. Pathfinder is
            // already held, and Trailblazer must still go to the first solver.
            try await awardFirstToSubmitRecords(
                setup: setupA, userID: firstID, submissionID: "sub_rec_a1", on: app.db)
            try await awardClassBadgesFor100Percent(
                setup: setupA, userID: firstID, submissionID: "sub_rec_a1",
                executionTimeMs: 200, attemptNumber: 3, on: app.db)
            let afterFirst = try await holders("setup_rec_a")
            #expect(
                Set(afterFirst.keys) == ["pathfinder", "trailblazer", "speed_champion", "minimalist"],
                "The first student holds every class record of setup A. Got: \(afterFirst.keys.sorted())")

            // The second student solves setup B first. Records of setup A must not
            // stop the second student from holding the records of setup B.
            try await awardClassBadgesFor100Percent(
                setup: setupB, userID: secondID, submissionID: "sub_rec_b2",
                executionTimeMs: 50, attemptNumber: 1, on: app.db)
            let inB = try await holders("setup_rec_b")
            #expect(inB["trailblazer"]?.0 == secondID, "Trailblazer of setup B goes to its first solver")
            #expect(inB["speed_champion"]?.0 == secondID)
            #expect(inB["minimalist"]?.0 == secondID)

            // The second student then solves setup A: faster (100 ms against 200 ms)
            // but in more attempts (5 against 3). Only Speed Champion moves, with
            // the new submission. Trailblazer never moves.
            try await awardClassBadgesFor100Percent(
                setup: setupA, userID: secondID, submissionID: "sub_rec_a2",
                executionTimeMs: 100, attemptNumber: 5, on: app.db)
            let inA = try await holders("setup_rec_a")
            #expect(inA["trailblazer"]?.0 == firstID, "Trailblazer stays with the first solver")
            #expect(inA["pathfinder"]?.0 == firstID)
            #expect(inA["speed_champion"]?.0 == secondID, "A faster run takes Speed Champion")
            #expect(inA["speed_champion"]?.1 == "sub_rec_a2", "The record points at the faster submission")
            #expect(inA["minimalist"]?.0 == firstID, "More attempts do not take Minimalist")
            #expect(inA["minimalist"]?.1 == "sub_rec_a1")
        }
    }

    // Mutation batch 33: `awardFirstToSubmitRecords` reads the disabled awards
    // from the manifest itself. A hand mutant that ignored them survived, and it
    // gave Pathfinder to a student in a setup whose author turned Pathfinder off.
    @Test func pathfinderNotAwardedWhenTheManifestDisablesIt() async throws {
        try await withTestApp { app in
            try await wrInsertSetup(
                id: "setup_pf_off",
                manifest: """
                    {"schemaVersion":1,"requiredFiles":[],"testSuites":[{"tier":"public","script":"test.sh"}],"timeLimitSeconds":10,"disabledBuiltInAwardIDs":["pathfinder"]}
                    """,
                on: app)
            let student = APIUser(
                username: "student_pf_off", passwordHash: try testPasswordHash("pass"), role: "student")
            try await student.save(on: app.db)
            try await wrEnrollUser(student, on: app)

            try await awardFirstToSubmitRecords(
                setup: try await requireTestSetup("setup_pf_off", on: app.db),
                userID: try student.requireID(), submissionID: "sub_pf_off", on: app.db)

            let badges = try await APIClassAchievement.query(on: app.db)
                .filter(\.$testSetupID == "setup_pf_off")
                .all()
            #expect(badges.isEmpty, "A disabled Pathfinder is not awarded. Found: \(badges.map(\.achievementID))")
        }
    }

    // Mutation batch 33: the `champion` and `tournamentWinner` records are
    // held, not ranked, so `setRecordHolder` moves the holder. Hand mutants
    // survived that dropped its setup filter (a new holder in one setup took
    // the record of another setup), dropped its achievement filter (the new
    // holder took the Pathfinder row instead), kept the old submission ID, or
    // ignored the manifest's disabled awards.
    @Test(arguments: [RecordDimension.champion, .tournamentWinner])
    func heldRecordsMoveInTheirOwnSetupAndHonorDisabledAwards(_ dimension: RecordDimension) async throws {
        try await withTestApp { app in
            let held = Achievement(
                id: "held_record", name: "Held", scope: .record,
                reward: AchievementReward(type: .title, label: "Held"),
                recordDimension: dimension)
            let pathfinder = Achievement(
                id: "first_in", name: "First in", scope: .record,
                reward: AchievementReward(type: .title, label: "First in"),
                recordDimension: .firstToSubmit)
            func manifest(disabled: [String]) throws -> String {
                let props = TestProperties(
                    testSuites: [TestSuiteEntry(tier: .pub, script: "test.sh")],
                    language: nil,
                    achievements: [pathfinder, held], disabledBuiltInAwardIDs: disabled)
                return try #require(String(data: JSONEncoder().encode(props), encoding: .utf8))
            }
            try await wrInsertSetup(id: "setup_held_a", manifest: try manifest(disabled: []), on: app)
            try await wrInsertSetup(id: "setup_held_b", manifest: try manifest(disabled: []), on: app)
            try await wrInsertSetup(id: "setup_held_off", manifest: try manifest(disabled: ["held_record"]), on: app)
            let first = APIUser(username: "student_held1", passwordHash: try testPasswordHash("pass"), role: "student")
            try await first.save(on: app.db)
            let second = APIUser(username: "student_held2", passwordHash: try testPasswordHash("pass"), role: "student")
            try await second.save(on: app.db)
            for user in [first, second] { try await wrEnrollUser(user, on: app) }
            let firstID = try first.requireID()
            let secondID = try second.requireID()

            func award(_ setupID: String, _ userID: UUID, _ submissionID: String) async throws {
                let setup = try await requireTestSetup(setupID, on: app.db)
                if dimension == .champion {
                    try await awardChampionRecords(setup: setup, userID: userID, submissionID: submissionID, on: app.db)
                } else {
                    try await awardTournamentWinnerRecords(
                        setup: setup, userID: userID, submissionID: submissionID, on: app.db)
                }
            }
            func holder(_ setupID: String, _ achievementID: String) async throws -> APIClassAchievement? {
                try await APIClassAchievement.query(on: app.db)
                    .filter(\.$testSetupID == setupID)
                    .filter(\.$achievementID == achievementID)
                    .first()
            }

            // The first student is first in, and then holds the record, in setup A.
            try await awardFirstToSubmitRecords(
                setup: try await requireTestSetup("setup_held_a", on: app.db),
                userID: firstID, submissionID: "sub_held_a1", on: app.db)
            try await award("setup_held_a", firstID, "sub_held_a1")
            // The second student holds the record of setup B.
            try await award("setup_held_b", secondID, "sub_held_b2")

            #expect(try await holder("setup_held_a", "first_in")?.userID == firstID, "Pathfinder does not move")
            #expect(try await holder("setup_held_a", "held_record")?.userID == firstID, "Setup A keeps its holder")
            #expect(try await holder("setup_held_b", "held_record")?.userID == secondID)

            // The second student takes the record of setup A, with the new submission.
            try await award("setup_held_a", secondID, "sub_held_a2")
            let taken = try #require(try await holder("setup_held_a", "held_record"))
            #expect(taken.userID == secondID)
            #expect(taken.submissionID == "sub_held_a2", "The record points at the new holder's submission")
            #expect(try await holder("setup_held_a", "first_in")?.userID == firstID)

            // A setup whose manifest disables the record awards nothing.
            try await award("setup_held_off", firstID, "sub_held_off1")
            #expect(try await holder("setup_held_off", "held_record") == nil, "A disabled record is not awarded")
        }
    }

    // MARK: - Mutation survivors

    /// A lower-wins record moves only on a strictly lower value. A second
    /// student who equals the run time and the attempt count of the holder
    /// does not take Speed Champion or Minimalist (`writeBestSoFar`).
    @Test func anEqualValueDoesNotMoveALowerWinsRecord() async throws {
        try await withTestApp { app in
            try await wrInsertSetup(id: "setup_rec_tie", on: app)
            let first = APIUser(username: "student_tie1", passwordHash: try testPasswordHash("pass"), role: "student")
            try await first.save(on: app.db)
            let second = APIUser(username: "student_tie2", passwordHash: try testPasswordHash("pass"), role: "student")
            try await second.save(on: app.db)
            for user in [first, second] { try await wrEnrollUser(user, on: app) }
            let firstID = try first.requireID()
            let setup = try await requireTestSetup("setup_rec_tie", on: app.db)

            try await awardClassBadgesFor100Percent(
                setup: setup, userID: firstID, submissionID: "sub_tie_1",
                executionTimeMs: 120, attemptNumber: 2, on: app.db)
            try await awardClassBadgesFor100Percent(
                setup: setup, userID: try second.requireID(), submissionID: "sub_tie_2",
                executionTimeMs: 120, attemptNumber: 2, on: app.db)

            let rows = try await APIClassAchievement.query(on: app.db)
                .filter(\.$testSetupID == "setup_rec_tie")
                .all()
            let holders = Dictionary(uniqueKeysWithValues: rows.map { ($0.achievementID, $0) })
            #expect(holders["speed_champion"]?.userID == firstID, "A tie keeps the first holder")
            #expect(holders["speed_champion"]?.submissionID == "sub_tie_1")
            #expect(holders["minimalist"]?.userID == firstID)
            #expect(holders["minimalist"]?.submissionID == "sub_tie_1")
        }
    }
}
