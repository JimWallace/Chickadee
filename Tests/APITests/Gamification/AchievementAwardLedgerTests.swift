// Tests/APITests/Gamification/AchievementAwardLedgerTests.swift
//
// The award ledger (docs/achievement-rewards.md, S1): a student's own result
// page and dashboard store the badges they show, once each, and a regrade
// does not take a stored badge back. A staff view stores nothing. The rows go
// with the assignment and are in the account export.

import Core
import Fluent
import Foundation
import Testing
import VaporTesting

@testable import APIServer

@Suite(.serialized) struct AchievementAwardLedgerTests {

    private static let badgeLabel = "Halfway Mark"
    private static let badgeDetail = "Passed half of the tests."

    /// An individual badge for a grade of at least 50%.
    private let halfwayBadge = Achievement(
        id: "halfway", name: "Halfway", detail: AchievementAwardLedgerTests.badgeDetail, scope: .individual,
        conditions: [AchievementCondition(signal: .grade, comparator: .atLeast, value: 50)],
        reward: AchievementReward(type: .badge, label: AchievementAwardLedgerTests.badgeLabel))

    private struct Seeded {
        let cookie: String
        let student: APIUser
        let assignment: APIAssignment
        let submissionID: String
    }

    /// One student, one submission that passes one of two tests (50%), on an
    /// assignment that authors the halfway badge.
    private func seedHalfPassingSubmission(setupID: String, on app: Application) async throws -> Seeded {
        let cookie = try await arLoginAsStudent(on: app)
        let student = try #require(
            try await APIUser.query(on: app.db).filter(\.$username == "teststudent").first())
        try await arEnrollStudentInTestCourse(student, on: app)

        let props = TestProperties(language: nil, achievements: [halfwayBadge])
        let manifest = try #require(String(bytes: try JSONEncoder().encode(props), encoding: .utf8))
        try await arInsertSetup(id: setupID, manifest: manifest, on: app)
        let assignment = try await arInsertAssignment(
            testSetupID: setupID, title: "Ledger Lab", isOpen: true, on: app)

        let submissionID = "\(setupID)_sub"
        _ = try await arInsertSubmission(
            id: submissionID, testSetupID: setupID, userID: try student.requireID(), on: app)
        _ = try await wrInsertResult(
            submissionID: submissionID,
            outcomes: [wrMakeOutcome(name: "t1", status: .pass), wrMakeOutcome(name: "t2", status: .fail)],
            on: app)
        return Seeded(cookie: cookie, student: student, assignment: assignment, submissionID: submissionID)
    }

    private func storedAwards(for student: APIUser, on app: Application) async throws -> [APIAchievementAward] {
        try await AchievementAwardStore.awards(for: student.requireID(), on: app.db)
    }

    // MARK: - The pages that write

    @Test func theStudentsOwnResultPageStoresTheBadgeItShows() async throws {
        try await withTestApp { app in
            let seeded = try await seedHalfPassingSubmission(setupID: "ledger_page", on: app)

            let html = try await getHTML("/submissions/\(seeded.submissionID)", cookie: seeded.cookie, on: app)
            #expect(html.contains(Self.badgeLabel))

            let awards = try await storedAwards(for: seeded.student, on: app)
            let award = try #require(awards.first)
            #expect(awards.count == 1)
            #expect(award.achievementLevel == .assignment)
            #expect(award.ownerID == "ledger_page")
            #expect(award.achievementID == "halfway")
            #expect(award.submissionID == seeded.submissionID)
            #expect(award.label == Self.badgeLabel)
            #expect(award.detail == Self.badgeDetail)
            #expect(award.earnedAt != nil)
        }
    }

    @Test func twoLoadsStoreTheBadgeOnce() async throws {
        try await withTestApp { app in
            let seeded = try await seedHalfPassingSubmission(setupID: "ledger_twice", on: app)

            _ = try await getHTML("/submissions/\(seeded.submissionID)", cookie: seeded.cookie, on: app)
            _ = try await getHTML("/submissions/\(seeded.submissionID)", cookie: seeded.cookie, on: app)
            _ = try await getHTML("/", cookie: seeded.cookie, on: app)

            #expect(try await storedAwards(for: seeded.student, on: app).count == 1)
        }
    }

    @Test func theStudentsDashboardStoresTheBadgeItShows() async throws {
        try await withTestApp { app in
            let seeded = try await seedHalfPassingSubmission(setupID: "ledger_dash", on: app)

            let html = try await getHTML("/", cookie: seeded.cookie, on: app)
            #expect(html.contains(Self.badgeLabel))

            let awards = try await storedAwards(for: seeded.student, on: app)
            #expect(awards.map(\.achievementID) == ["halfway"])
            #expect(awards.first?.submissionID == seeded.submissionID)
        }
    }

    @Test func aRegradeDoesNotTakeAStoredBadgeBack() async throws {
        try await withTestApp { app in
            let seeded = try await seedHalfPassingSubmission(setupID: "ledger_regrade", on: app)
            _ = try await getHTML("/submissions/\(seeded.submissionID)", cookie: seeded.cookie, on: app)

            // A suite edit regrades the submission, and it now passes nothing.
            try await APIResult.query(on: app.db).filter(\.$submissionID == seeded.submissionID).delete()
            _ = try await wrInsertResult(
                submissionID: seeded.submissionID,
                outcomes: [wrMakeOutcome(name: "t1", status: .fail), wrMakeOutcome(name: "t2", status: .fail)],
                on: app)

            // The page tells the truth about this run, and the ledger keeps
            // what the student earned.
            let html = try await getHTML("/submissions/\(seeded.submissionID)", cookie: seeded.cookie, on: app)
            #expect(!html.contains(Self.badgeLabel))
            #expect(try await storedAwards(for: seeded.student, on: app).map(\.achievementID) == ["halfway"])
        }
    }

    @Test func aStaffViewStoresNothing() async throws {
        try await withTestApp { app in
            let seeded = try await seedHalfPassingSubmission(setupID: "ledger_staff", on: app)
            let instructorCookie = try await arLoginAsInstructor(on: app)

            let html = try await getHTML(
                "/submissions/\(seeded.submissionID)", cookie: instructorCookie, on: app)
            #expect(html.contains(Self.badgeLabel))
            #expect(try await storedAwards(for: seeded.student, on: app).isEmpty)
        }
    }

    @Test func theInstructorsOwnDashboardStoresNothing() async throws {
        try await withTestApp { app in
            let seeded = try await seedHalfPassingSubmission(setupID: "ledger_staff_dash", on: app)
            let instructorCookie = try await arLoginAsInstructor(on: app)
            let instructor = try #require(
                try await APIUser.query(on: app.db).filter(\.$username == "testinstructor").first())
            // Staff try their own assignment as a student would.
            _ = try await arInsertSubmission(
                id: "ledger_staff_dash_own", testSetupID: "ledger_staff_dash", userID: try instructor.requireID(),
                on: app)
            _ = try await wrInsertResult(
                submissionID: "ledger_staff_dash_own",
                outcomes: [wrMakeOutcome(name: "t1", status: .pass), wrMakeOutcome(name: "t2", status: .fail)],
                on: app)

            _ = try await getHTML("/", cookie: instructorCookie, on: app)
            _ = try await getHTML("/submissions/ledger_staff_dash_own", cookie: instructorCookie, on: app)
            #expect(try await storedAwards(for: instructor, on: app).isEmpty)
            #expect(try await storedAwards(for: seeded.student, on: app).isEmpty)
        }
    }

    @Test func aValidationRunViewedByItsOwnerStoresNothing() async throws {
        try await withTestApp { app in
            let seeded = try await seedHalfPassingSubmission(setupID: "ledger_validation", on: app)
            let validation = APISubmission(
                id: "ledger_validation_run", testSetupID: "ledger_validation",
                zipPath: app.submissionsDirectory + "ledger_validation_run.zip", attemptNumber: 1,
                status: "complete", filename: nil, userID: try seeded.student.requireID(),
                kind: APISubmission.Kind.validation)
            try await validation.save(on: app.db)
            _ = try await wrInsertResult(
                submissionID: "ledger_validation_run",
                outcomes: [wrMakeOutcome(name: "t1", status: .pass), wrMakeOutcome(name: "t2", status: .fail)],
                on: app)

            let html = try await getHTML("/submissions/ledger_validation_run", cookie: seeded.cookie, on: app)
            #expect(html.contains(Self.badgeLabel))
            #expect(try await storedAwards(for: seeded.student, on: app).isEmpty)
        }
    }

    @Test func anotherStudentsSubmissionIsRefusedAndStoresNothing() async throws {
        try await withTestApp { app in
            let seeded = try await seedHalfPassingSubmission(setupID: "ledger_other", on: app)
            let otherCookie = try await loginUser(
                username: "otherstudent", password: "testpassword", role: "student", on: app)
            let other = try #require(
                try await APIUser.query(on: app.db).filter(\.$username == "otherstudent").first())

            _ = try await getHTML(
                "/submissions/\(seeded.submissionID)", cookie: otherCookie, on: app, expecting: .forbidden)
            #expect(try await storedAwards(for: other, on: app).isEmpty)
            #expect(try await storedAwards(for: seeded.student, on: app).isEmpty)
        }
    }

    @Test func anAwardStoredAlreadyLeavesThePageWorking() async throws {
        try await withTestApp { app in
            let seeded = try await seedHalfPassingSubmission(setupID: "ledger_stored", on: app)
            try await APIAchievementAward(
                userID: seeded.student.requireID(), level: .assignment, ownerID: "ledger_stored",
                achievementID: "halfway", submissionID: "an_earlier_run", label: "Earlier caption", detail: nil
            ).create(on: app.db)

            let html = try await getHTML("/submissions/\(seeded.submissionID)", cookie: seeded.cookie, on: app)
            #expect(html.contains(Self.badgeLabel))
            let awards = try await storedAwards(for: seeded.student, on: app)
            #expect(awards.count == 1)
            #expect(awards.first?.submissionID == "an_earlier_run")
            #expect(awards.first?.label == "Earlier caption")
        }
    }

    @Test func theUniqueIndexRefusesASecondRowForOneAward() async throws {
        try await withTestApp { app in
            let seeded = try await seedHalfPassingSubmission(setupID: "ledger_race", on: app)
            let userID = try seeded.student.requireID()
            // Two requests that both read before either writes would both try
            // to insert. The unique index is what keeps one row, and the store
            // treats its refusal as a lost race.
            try await APIAchievementAward(
                userID: userID, level: .assignment, ownerID: "ledger_race", achievementID: "halfway",
                submissionID: "the_other_request", label: Self.badgeLabel, detail: nil
            ).create(on: app.db)
            let duplicate = APIAchievementAward(
                userID: userID, level: .assignment, ownerID: "ledger_race", achievementID: "halfway",
                submissionID: "this_request", label: Self.badgeLabel, detail: nil)
            await #expect {
                try await duplicate.create(on: app.db)
            } throws: { error in
                isInsertConflict(error)
            }

            let badge = AchievementBadge(id: "other", label: "Other", tooltip: "Other tooltip")
            let written = try await AchievementAwardStore.record(
                [.init(testSetupID: "ledger_race", submissionID: "this_request", badges: [badge])],
                earnedBy: userID, on: app.db)
            #expect(written.map(\.achievementID) == ["other"])
            #expect(try await storedAwards(for: seeded.student, on: app).count == 2)
        }
    }

    @Test func deletingTheAccountDeletesItsAwards() async throws {
        try await withTestApp { app in
            let seeded = try await seedHalfPassingSubmission(setupID: "ledger_account", on: app)
            _ = try await getHTML("/submissions/\(seeded.submissionID)", cookie: seeded.cookie, on: app)
            let studentID = try seeded.student.requireID()
            #expect(try await storedAwards(for: seeded.student, on: app).count == 1)

            let adminCookie = try await loginAsAdmin("ledger_admin", on: app)
            let (token, boundCookie) = try await csrfFields(for: "/admin/users", cookie: adminCookie, on: app)
            try await app.asyncTest(
                .POST, "/admin/users/\(studentID.uuidString)/delete",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: boundCookie)
                    try req.content.encode(["_csrf": token], as: .urlEncodedForm)
                },
                afterResponse: { res in #expect(res.status == .seeOther) })

            #expect(try await APIUser.find(studentID, on: app.db) == nil)
            let remaining = try await APIAchievementAward.query(on: app.db).filter(\.$userID == studentID).count()
            #expect(remaining == 0)
        }
    }

    // MARK: - Where the rows go

    @Test func deletingTheAssignmentDeletesItsAwards() async throws {
        try await withTestApp { app in
            let seeded = try await seedHalfPassingSubmission(setupID: "ledger_delete", on: app)
            _ = try await getHTML("/submissions/\(seeded.submissionID)", cookie: seeded.cookie, on: app)
            #expect(try await storedAwards(for: seeded.student, on: app).count == 1)

            let instructorCookie = try await arLoginAsInstructor(on: app)
            let (csrf, sessionCookie) = try await csrfFields(for: "/instructor", cookie: instructorCookie, on: app)
            try await app.asyncTest(
                .POST, "/instructor/\(seeded.assignment.publicID)/delete",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: sessionCookie)
                    try req.content.encode(["_csrf": csrf], as: .urlEncodedForm)
                },
                afterResponse: { res in #expect(res.status == .seeOther) })

            #expect(try await storedAwards(for: seeded.student, on: app).isEmpty)
        }
    }

    @Test func deletingTheCourseDeletesItsAwards() async throws {
        try await withTestApp(prefix: "chickadee-delete-awards") { app in
            let cookie = try await loginAsAdmin("delete_awards_admin", on: app)
            let student = try await makeTestUser(on: app, username: "awards_student", role: "student")
            let course = try await makeTestCourse(on: app, code: "AWD101", name: "Awards", archived: true)
            // Past the 365-day retention window, so deletion is permitted.
            course.archivedAt = Date().addingTimeInterval(-400 * 86_400)
            try await course.save(on: app.db)
            let courseID = try course.requireID()
            try await makeTestSetup(on: app, id: "setup_awards_delete", courseID: courseID)
            try await makeTestAssignment(on: app, testSetupID: "setup_awards_delete", courseID: courseID)
            let badge = AchievementBadge(id: "halfway", label: Self.badgeLabel, tooltip: Self.badgeDetail)
            try await AchievementAwardStore.record(
                [.init(testSetupID: "setup_awards_delete", submissionID: "sub_a", badges: [badge])],
                earnedBy: student.requireID(), on: app.db)
            // An award on another course's setup stays.
            try await AchievementAwardStore.record(
                [.init(testSetupID: "setup_elsewhere", submissionID: "sub_b", badges: [badge])],
                earnedBy: student.requireID(), on: app.db)

            let path = "/admin/courses/\(courseID.uuidString)"
            let (token, boundCookie) = try await csrfFields(for: path, cookie: cookie, on: app)
            try await app.asyncTest(
                .POST, "\(path)/delete",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: boundCookie)
                    try req.content.encode(["_csrf": token], as: .urlEncodedForm)
                },
                afterResponse: { res in #expect(res.status == .seeOther) })

            #expect(try await APICourse.find(courseID, on: app.db) == nil)
            #expect(try await storedAwards(for: student, on: app).map(\.ownerID) == ["setup_elsewhere"])
        }
    }

    @Test func theExportCarriesTheAwards() async throws {
        try await withTestApp { app in
            let seeded = try await seedHalfPassingSubmission(setupID: "ledger_export", on: app)
            _ = try await getHTML("/submissions/\(seeded.submissionID)", cookie: seeded.cookie, on: app)

            let content = try await gatherDataExportContent(for: seeded.student, on: app.db)
            let award = try #require(content.profile.achievementAwards?.first)
            #expect(content.profile.achievementAwards?.count == 1)
            #expect(award.level == "assignment")
            #expect(award.owner == "ledger_export")
            #expect(award.achievementID == "halfway")
            #expect(award.submissionID == seeded.submissionID)
            #expect(award.label == Self.badgeLabel)
            #expect(
                dataExportReadme(username: "teststudent", generatedAt: Date()).contains("achievements you have earned"))
        }
    }

    // MARK: - The store

    @Test func theStoreKeepsTheFirstSubmissionAndCaption() async throws {
        try await withTestApp { app in
            let seeded = try await seedHalfPassingSubmission(setupID: "ledger_store", on: app)
            let userID = try seeded.student.requireID()
            let first = AchievementBadge(id: "halfway", label: "First caption", tooltip: "First tooltip")
            let renamed = AchievementBadge(id: "halfway", label: "Renamed", tooltip: "Renamed tooltip")
            let other = AchievementBadge(id: "other", label: "Other", tooltip: "Other tooltip")

            let written = try await AchievementAwardStore.record(
                [.init(testSetupID: "ledger_store", submissionID: "sub_a", badges: [first, first])], earnedBy: userID,
                on: app.db)
            #expect(written.count == 1)

            let again = try await AchievementAwardStore.record(
                [.init(testSetupID: "ledger_store", submissionID: "sub_b", badges: [renamed, other])], earnedBy: userID,
                on: app.db)
            #expect(again.map(\.achievementID) == ["other"])

            let stored = try await storedAwards(for: seeded.student, on: app)
            let halfway = try #require(stored.first { $0.achievementID == "halfway" })
            #expect(stored.count == 2)
            #expect(halfway.label == "First caption")
            #expect(halfway.submissionID == "sub_a")
        }
    }

    @Test func theSameBadgeOnTwoAssignmentsIsTwoAwards() async throws {
        try await withTestApp { app in
            let seeded = try await seedHalfPassingSubmission(setupID: "ledger_two_a", on: app)
            let userID = try seeded.student.requireID()
            let badge = AchievementBadge(id: "halfway", label: Self.badgeLabel, tooltip: Self.badgeDetail)

            try await AchievementAwardStore.record(
                [.init(testSetupID: "ledger_two_a", submissionID: "sub_a", badges: [badge])], earnedBy: userID,
                on: app.db)
            try await AchievementAwardStore.record(
                [.init(testSetupID: "ledger_two_b", submissionID: "sub_b", badges: [badge])], earnedBy: userID,
                on: app.db)
            #expect(try await storedAwards(for: seeded.student, on: app).count == 2)

            try await AchievementAwardStore.deleteAwards(forTestSetups: ["ledger_two_a"], on: app.db)
            #expect(try await storedAwards(for: seeded.student, on: app).map(\.ownerID) == ["ledger_two_b"])
        }
    }

    @Test func awardsReadsOnlyTheUsersOwnRowsOldestFirst() async throws {
        try await withTestApp { app in
            let seeded = try await seedHalfPassingSubmission(setupID: "ledger_order", on: app)
            let userID = try seeded.student.requireID()
            let other = try await makeTestUser(on: app, username: "ledger_order_other")
            let first = AchievementBadge(id: "first", label: "First", tooltip: "First tooltip")
            let second = AchievementBadge(id: "second", label: "Second", tooltip: "Second tooltip")

            try await AchievementAwardStore.record(
                [.init(testSetupID: "ledger_order", submissionID: "sub_a", badges: [first])], earnedBy: userID,
                on: app.db)
            try await AchievementAwardStore.record(
                [.init(testSetupID: "ledger_order", submissionID: "sub_b", badges: [second])], earnedBy: userID,
                on: app.db)
            try await AchievementAwardStore.record(
                [.init(testSetupID: "ledger_order", submissionID: "sub_c", badges: [first])],
                earnedBy: other.requireID(), on: app.db)

            #expect(try await storedAwards(for: seeded.student, on: app).map(\.achievementID) == ["first", "second"])

            // The order is the earned time, not the order of the writes.
            let firstRow = try #require(
                try await storedAwards(for: seeded.student, on: app).first { $0.achievementID == "first" })
            firstRow.earnedAt = Date().addingTimeInterval(3600)
            try await firstRow.save(on: app.db)
            #expect(try await storedAwards(for: seeded.student, on: app).map(\.achievementID) == ["second", "first"])
            #expect(try await storedAwards(for: other, on: app).map(\.submissionID) == ["sub_c"])
        }
    }

    @Test func anAwardOfAnotherUserOrAnotherLevelDoesNotStopTheWrite() async throws {
        try await withTestApp { app in
            let seeded = try await seedHalfPassingSubmission(setupID: "ledger_scope", on: app)
            let userID = try seeded.student.requireID()
            let other = try await makeTestUser(on: app, username: "ledger_scope_other")
            // The same owner and achievement IDs, but another user, and a
            // course-level row of this user. Neither is this award.
            try await APIAchievementAward(
                userID: other.requireID(), level: .assignment, ownerID: "ledger_scope", achievementID: "halfway",
                submissionID: "other_run", label: Self.badgeLabel, detail: nil
            ).create(on: app.db)
            try await APIAchievementAward(
                userID: userID, level: .course, ownerID: "ledger_scope", achievementID: "halfway",
                submissionID: nil, label: "Course caption", detail: nil
            ).create(on: app.db)

            let badge = AchievementBadge(id: "halfway", label: Self.badgeLabel, tooltip: Self.badgeDetail)
            let written = try await AchievementAwardStore.record(
                [.init(testSetupID: "ledger_scope", submissionID: "this_run", badges: [badge])],
                earnedBy: userID, on: app.db)
            #expect(written.map(\.submissionID) == ["this_run"])
            #expect(written.first?.achievementLevel == .assignment)
        }
    }

    @Test func deleteAwardsKeepsOtherLevelsAndAnEmptyListDeletesNothing() async throws {
        try await withTestApp { app in
            let seeded = try await seedHalfPassingSubmission(setupID: "ledger_levels", on: app)
            let userID = try seeded.student.requireID()
            try await APIAchievementAward(
                userID: userID, level: .course, ownerID: "ledger_levels", achievementID: "halfway",
                submissionID: nil, label: "Course caption", detail: nil
            ).create(on: app.db)
            let badge = AchievementBadge(id: "halfway", label: Self.badgeLabel, tooltip: Self.badgeDetail)
            try await AchievementAwardStore.record(
                [.init(testSetupID: "ledger_levels", submissionID: "sub_a", badges: [badge])], earnedBy: userID,
                on: app.db)

            try await AchievementAwardStore.deleteAwards(forTestSetups: [], on: app.db)
            #expect(try await storedAwards(for: seeded.student, on: app).count == 2)

            try await AchievementAwardStore.deleteAwards(forTestSetups: ["ledger_levels"], on: app.db)
            let left = try await storedAwards(for: seeded.student, on: app)
            #expect(left.map(\.achievementLevel) == [.course])
        }
    }

    /// A NUL character in a text value is a database error that is not a
    /// constraint failure, so the store must not treat it as a lost race.
    private static let unstorableBadge = AchievementBadge(id: "nul", label: "Bad\u{0}label", tooltip: "Tooltip")

    @Test func aWriteErrorThatIsNotAConflictIsThrown() async throws {
        try await withTestApp { app in
            let seeded = try await seedHalfPassingSubmission(setupID: "ledger_error", on: app)
            await #expect(throws: (any Error).self) {
                try await AchievementAwardStore.record(
                    [.init(testSetupID: "ledger_error", submissionID: "sub_a", badges: [Self.unstorableBadge])],
                    earnedBy: seeded.student.requireID(), on: app.db)
            }
        }
    }

    @Test func recordOrLogLogsAFailedWriteWithTheTestSetups() async throws {
        try await withTestApp { app in
            let seeded = try await seedHalfPassingSubmission(setupID: "ledger_log", on: app)
            let log = CapturedLog()
            let plainBadge = AchievementBadge(id: "plain", label: "Plain", tooltip: "Plain")
            await AchievementAwardStore.recordOrLog(
                [
                    .init(testSetupID: "ledger_log", submissionID: "sub_a", badges: [Self.unstorableBadge]),
                    .init(testSetupID: "ledger_log_b", submissionID: "sub_b", badges: [plainBadge]),
                ],
                earnedBy: try seeded.student.requireID(), on: app.db, logger: log.logger)

            let line = try #require(log.single(message: "achievement award write failed"))
            #expect(line.level == .warning)
            #expect(line.metadata["test_setup_ids"] == "ledger_log,ledger_log_b")
            #expect(line.error?.isEmpty == false)
        }
    }
}
