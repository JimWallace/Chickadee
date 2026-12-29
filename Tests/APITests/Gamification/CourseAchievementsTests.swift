// Tests/APITests/Gamification/CourseAchievementsTests.swift
//
// Course achievements (docs/achievement-rewards.md, slice S3): a row saves at
// the level that can evaluate it and nowhere else, a target must name what
// the course has, and the evaluator stores what a student earns, once, from
// the student's own pages only.

import Core
import Fluent
import Foundation
import Logging
import Testing
import VaporTesting

@testable import APIServer

@Suite(.serialized) struct CourseAchievementsTests {

    private static func row(_ conditions: [ConditionRow], scope: String = "individual") -> AchievementRow {
        AchievementRow(id: "course_badge", name: "Two labs", scope: scope, conditions: conditions)
    }

    private static func graded(_ value: Double = 2, comparator: String = "atLeast") -> ConditionRow {
        ConditionRow(signal: "assignmentsGraded", comparator: comparator, value: value)
    }

    // MARK: - Levels

    @Test func anAssignmentRefusesACourseSignal() {
        #expect(throws: AppError.self) {
            try AchievementsEditing.achievement(from: Self.row([Self.graded()]))
        }
    }

    @Test func aCourseRefusesAnAssignmentSignal() {
        let grade = ConditionRow(signal: "grade", comparator: "atLeast", value: 50)
        #expect(throws: AppError.self) {
            try AchievementsEditing.achievement(from: Self.row([grade]), at: .course)
        }
    }

    @Test func aCourseAchievementIsAnIndividualBadge() throws {
        let achievement = try AchievementsEditing.achievement(from: Self.row([Self.graded()]), at: .course)
        #expect(achievement.scope == .individual)
        #expect(achievement.reward.type == .badge)
        #expect(achievement.conditions.first?.signal == .assignmentsGraded)
        for scope in ["classWide", "record"] {
            #expect(throws: AppError.self) {
                try AchievementsEditing.achievement(from: Self.row([Self.graded()], scope: scope), at: .course)
            }
        }
    }

    @Test func aCourseConditionTakesAtLeastAWholeCountOfOneOrMore() {
        for bad in [
            Self.graded(comparator: "atMost"), Self.graded(comparator: "equals"), Self.graded(0), Self.graded(1.5),
        ] {
            #expect(throws: AppError.self) {
                try AchievementsEditing.achievement(from: Self.row([bad]), at: .course)
            }
        }
        #expect(throws: AppError.self) {
            try AchievementsEditing.achievement(from: Self.row([]), at: .course)
        }
    }

    @Test func assignmentsAtGradeNeedsAFloor() throws {
        let noFloor = ConditionRow(signal: "assignmentsAtGrade", comparator: "atLeast", value: 2)
        #expect(throws: AppError.self) {
            try AchievementsEditing.achievement(from: Self.row([noFloor]), at: .course)
        }
        var withFloor = noFloor
        withFloor.gradeFloor = 80
        let achievement = try AchievementsEditing.achievement(from: Self.row([withFloor]), at: .course)
        #expect(achievement.conditions.first?.gradeFloor == 80)
    }

    @Test func aTargetKindMustNameASetOfAssignments() {
        let section = ConditionRow(
            signal: "assignmentsGraded", comparator: "atLeast", value: 1, targetKind: "section", targetRef: "x")
        let blank = ConditionRow(
            signal: "assignmentsGraded", comparator: "atLeast", value: 1, targetKind: "concept", targetRef: " ")
        for bad in [section, blank] {
            #expect(throws: AppError.self) {
                try AchievementsEditing.achievement(from: Self.row([bad]), at: .course)
            }
        }
    }

    // MARK: - Targets against the course

    private static let sectionID = UUID().uuidString
    private static let context = CourseAchievementContext(
        sections: [(id: sectionID, name: "Unit 2")], assignmentPublicIDs: ["LAB001", "LAB002"])

    private static func targeted(_ kind: String, _ ref: String) throws -> Achievement {
        try AchievementsEditing.achievement(
            from: Self.row([
                ConditionRow(
                    signal: "assignmentsFullMarks", comparator: "atLeast", value: 1, targetKind: kind, targetRef: ref)
            ]), at: .course)
    }

    private static func storedTarget(_ kind: String, _ ref: String) throws -> AchievementTarget? {
        try AchievementsEditing.validate([try targeted(kind, ref)], againstCourse: context).first?.conditions.first?
            .target
    }

    @Test func aTargetIsStoredInItsNormalForm() throws {
        #expect(try Self.storedTarget("courseSection", "Unit 2")?.ref == Self.sectionID, "a name resolves to the id")
        #expect(try Self.storedTarget("courseSection", Self.sectionID.lowercased())?.ref == Self.sectionID)
        #expect(try Self.storedTarget("concept", "loops")?.ref == "loops")
        #expect(try Self.storedTarget("assignments", " LAB002 ,LAB001,")?.ref == "LAB002,LAB001")
    }

    @Test(arguments: [("courseSection", "Unit 9"), ("concept", "cooking"), ("assignments", "LAB001,LAB404")])
    func aTargetTheCourseDoesNotHaveIsRefused(kind: String, ref: String) throws {
        let achievement = try Self.targeted(kind, ref)
        #expect(throws: AppError.self) {
            try AchievementsEditing.validate([achievement], againstCourse: Self.context)
        }
    }

    /// A badge built straight from the model, past the row checks, so the
    /// course validator is the only guard that sees it.
    private static func badge(id: String = "course_badge", target: AchievementTarget) -> Achievement {
        Achievement(
            id: id, name: "Two labs", scope: .individual,
            conditions: [
                AchievementCondition(signal: .assignmentsFullMarks, comparator: .atLeast, value: 1, target: target)
            ],
            reward: AchievementReward(type: .badge, label: "Two labs"))
    }

    private static func refusal(_ achievements: [Achievement]) -> (name: String, reason: String)? {
        do {
            _ = try AchievementsEditing.validate(achievements, againstCourse: context)
            return nil
        } catch let AppError.invalidParameter(name, reason) {
            return (name, reason)
        } catch {
            return nil
        }
    }

    /// An assignment list that holds only separators names no assignment, so
    /// the rule could count nothing.
    @Test func anAssignmentListThatNamesNoneIsRefused() throws {
        let refused = try #require(
            Self.refusal([Self.badge(target: AchievementTarget(kind: .assignments, ref: " , "))]))
        #expect(refused.name == "targetRef")
        #expect(refused.reason == "'Two labs' counts a list of assignments that names none.")
    }

    /// A target kind of one assignment names no set of assignments, so a
    /// course rule cannot count over it.
    @Test(arguments: [TargetKind.assignmentGrade, .suiteItem, .section, .testPass])
    func aTargetKindOfOneAssignmentIsRefused(_ kind: TargetKind) throws {
        let refused = try #require(Self.refusal([Self.badge(target: AchievementTarget(kind: kind, ref: "x"))]))
        #expect(refused.name == "targetKind")
        #expect(refused.reason == "'Two labs' counts over a '\(kind.rawValue)', which names no set of assignments.")
    }

    @Test func aDuplicateAchievementIDIsRefused() throws {
        let target = AchievementTarget(kind: .assignments, ref: "LAB001")
        let refused = try #require(Self.refusal([Self.badge(target: target), Self.badge(target: target)]))
        #expect(refused.name == "id")
        #expect(refused.reason == "Duplicate achievement id 'course_badge'.")
    }

    @Test func rowsRoundTripThroughTheCourseColumn() async throws {
        try await withTestApp { app in
            let course = try #require(
                try await APICourse.find(try await app.testCourseID(enrollmentMode: .auto), on: app.db))
            var row = Self.row([
                ConditionRow(
                    signal: "achievementsEarned", comparator: "atLeast", value: 2, targetKind: "concept",
                    targetRef: "loops", achievementRef: "first_try_perfect")
            ])
            row.detail = "Earn two badges on loop labs."
            let saved = try await AchievementsEditing.apply(rows: [row], course: course, on: app.db)

            let reloaded = try #require(try await APICourse.find(course.requireID(), on: app.db))
            #expect(reloaded.courseAchievements.count == 1)
            let rows = AchievementsEditing.rows(fromCourse: reloaded)
            #expect(rows.count == 1)
            #expect(rows.first?.id == saved.first?.id)
            #expect(rows.first?.detail == "Earn two badges on loop labs.")
            let condition = try #require(rows.first?.conditions?.first)
            #expect(condition.targetKind == "concept")
            #expect(condition.targetRef == "loops")
            #expect(condition.achievementRef == "first_try_perfect")
            #expect(condition.testRef == nil)

            try await AchievementsEditing.apply(rows: [], course: reloaded, on: app.db)
            #expect(try await APICourse.find(course.requireID(), on: app.db)?.achievementsJSON == nil)
        }
    }

    // MARK: - The evaluator

    private struct Seeded {
        let cookie: String
        let student: APIUser
        let course: APICourse
        let submissionIDs: [String]
    }

    /// A student with one graded submission on each of `labs` open labs, and
    /// a course achievement for two graded labs.
    private func seedCourse(labs: Int, hiddenLabs: Int = 0, on app: Application) async throws -> Seeded {
        let cookie = try await arLoginAsStudent(on: app)
        let student = try #require(try await APIUser.query(on: app.db).filter(\.$username == "teststudent").first())
        try await arEnrollStudentInTestCourse(student, on: app)
        var submissionIDs: [String] = []
        for index in 0..<(labs + hiddenLabs) {
            let setupID = "course_ach_\(index)"
            try await arInsertSetup(id: setupID, on: app)
            try await arInsertAssignment(testSetupID: setupID, title: "Lab \(index)", isOpen: index < labs, on: app)
            let submissionID = "\(setupID)_sub"
            try await arInsertSubmission(
                id: submissionID, testSetupID: setupID, userID: try student.requireID(), on: app)
            try await wrInsertResult(
                submissionID: submissionID, outcomes: [wrMakeOutcome(name: "t1", status: .pass)], on: app)
            submissionIDs.append(submissionID)
        }
        let course = try #require(
            try await APICourse.find(try await app.testCourseID(enrollmentMode: .auto), on: app.db))
        try await AchievementsEditing.apply(rows: [Self.row([Self.graded()])], course: course, on: app.db)
        let saved = try #require(try await APICourse.find(course.requireID(), on: app.db))
        return Seeded(cookie: cookie, student: student, course: saved, submissionIDs: submissionIDs)
    }

    private func courseAwards(for student: APIUser, on app: Application) async throws -> [APIAchievementAward] {
        try await AchievementAwardStore.awards(for: student.requireID(), on: app.db).filter {
            $0.achievementLevel == .course
        }
    }

    @Test func aStudentWhoMeetsTheConditionsIsGrantedTheAchievementOnce() async throws {
        try await withTestApp { app in
            let seeded = try await seedCourse(labs: 2, on: app)
            let userID = try seeded.student.requireID()

            let first = try await AchievementAwardStore.grantCourseAchievements(
                for: userID, in: seeded.course, on: app.db)
            let second = try await AchievementAwardStore.grantCourseAchievements(
                for: userID, in: seeded.course, on: app.db)

            #expect(first.count == 1)
            #expect(second.isEmpty)
            let award = try #require(try await courseAwards(for: seeded.student, on: app).first)
            #expect(award.ownerID == (try seeded.course.requireID().uuidString))
            #expect(award.achievementID == "course_badge")
            #expect(award.label == "Two labs")
            #expect(award.submissionID == nil)
        }
    }

    @Test func aHiddenAssignmentCountsForNothing() async throws {
        try await withTestApp { app in
            let seeded = try await seedCourse(labs: 1, hiddenLabs: 1, on: app)
            let granted = try await AchievementAwardStore.grantCourseAchievements(
                for: try seeded.student.requireID(), in: seeded.course, on: app.db)
            #expect(granted.isEmpty)
        }
    }

    @Test func theStudentsOwnResultPageGrantsIt() async throws {
        try await withTestApp { app in
            let seeded = try await seedCourse(labs: 2, on: app)
            _ = try await getHTML("/submissions/\(seeded.submissionIDs[0])", cookie: seeded.cookie, on: app)
            #expect(try await courseAwards(for: seeded.student, on: app).map(\.achievementID) == ["course_badge"])
        }
    }

    @Test func theStudentsAccountPageGrantsIt() async throws {
        try await withTestApp { app in
            let seeded = try await seedCourse(labs: 2, on: app)
            _ = try await getHTML("/account", cookie: seeded.cookie, on: app)
            #expect(try await courseAwards(for: seeded.student, on: app).count == 1)
        }
    }

    @Test func aStaffViewGrantsNothing() async throws {
        try await withTestApp { app in
            let seeded = try await seedCourse(labs: 2, on: app)
            let instructorCookie = try await arLoginAsInstructor(on: app)
            _ = try await getHTML("/submissions/\(seeded.submissionIDs[0])", cookie: instructorCookie, on: app)
            #expect(try await courseAwards(for: seeded.student, on: app).isEmpty)
        }
    }

    @Test func achievementsEarnedCountsTheAssignmentBadgesInTheLedger() async throws {
        try await withTestApp { app in
            let seeded = try await seedCourse(labs: 2, on: app)
            let userID = try seeded.student.requireID()
            let earnsOne = Self.row([ConditionRow(signal: "achievementsEarned", comparator: "atLeast", value: 1)])
            try await AchievementsEditing.apply(rows: [earnsOne], course: seeded.course, on: app.db)
            let course = try #require(try await APICourse.find(seeded.course.requireID(), on: app.db))
            #expect(
                try await AchievementAwardStore.grantCourseAchievements(for: userID, in: course, on: app.db).isEmpty)

            let badge = AchievementBadge(id: "first_try_perfect", label: "Ace", tooltip: "First try.")
            try await AchievementAwardStore.record(
                [.init(testSetupID: "course_ach_0", submissionID: seeded.submissionIDs[0], badges: [badge])],
                earnedBy: userID, on: app.db)
            #expect(
                try await AchievementAwardStore.grantCourseAchievements(for: userID, in: course, on: app.db).count == 1)
        }
    }

    /// The staff Recompute reads the assignment-level ledger once for the
    /// whole roster, not through `grantCourseAchievements`, so it needs its
    /// own proof that an `achievementsEarned` condition sees the badges.
    @Test func theStaffRecomputeCountsTheAssignmentBadgesInTheLedger() async throws {
        try await withTestApp { app in
            let seeded = try await seedCourse(labs: 2, on: app)
            let userID = try seeded.student.requireID()
            let earnsOne = Self.row([ConditionRow(signal: "achievementsEarned", comparator: "atLeast", value: 1)])
            try await AchievementsEditing.apply(rows: [earnsOne], course: seeded.course, on: app.db)
            let course = try #require(try await APICourse.find(seeded.course.requireID(), on: app.db))
            let logger = Logger(label: "CourseAchievementsTests")

            await AchievementAwardStore.grantCourseAchievementsOrLog(
                forStudents: [userID], in: course, on: app.db, logger: logger)
            #expect(try await courseAwards(for: seeded.student, on: app).isEmpty)

            let badge = AchievementBadge(id: "first_try_perfect", label: "Ace", tooltip: "First try.")
            try await AchievementAwardStore.record(
                [.init(testSetupID: "course_ach_0", submissionID: seeded.submissionIDs[0], badges: [badge])],
                earnedBy: userID, on: app.db)
            await AchievementAwardStore.grantCourseAchievementsOrLog(
                forStudents: [userID], in: course, on: app.db, logger: logger)

            #expect(try await courseAwards(for: seeded.student, on: app).map(\.achievementID) == ["course_badge"])
        }
    }

    @Test func deletingTheCourseAwardsLeavesOtherCourses() async throws {
        try await withTestApp { app in
            let seeded = try await seedCourse(labs: 2, on: app)
            let userID = try seeded.student.requireID()
            try await AchievementAwardStore.grantCourseAchievements(for: userID, in: seeded.course, on: app.db)
            let other = APIAchievementAward(
                userID: userID, level: .course, ownerID: UUID().uuidString, achievementID: "x",
                submissionID: nil, label: "Other", detail: nil)
            try await other.create(on: app.db)

            try await AchievementAwardStore.deleteCourseAwards(forCourse: try seeded.course.requireID(), on: app.db)

            #expect(try await courseAwards(for: seeded.student, on: app).map(\.label) == ["Other"])
        }
    }

    // MARK: - What the evaluator reads

    /// A course badge for `signal` at `value` or more over `target`, built
    /// straight from the model.
    private static func courseBadge(
        _ id: String, _ signal: AchievementSignal, atLeast value: Double, target: AchievementTarget? = nil
    ) -> Achievement {
        Achievement(
            id: id, name: id, scope: .individual,
            conditions: [AchievementCondition(signal: signal, comparator: .atLeast, value: value, target: target)],
            reward: AchievementReward(type: .badge, label: id))
    }

    private static func assignment(_ testSetupID: String, on app: Application) async throws -> APIAssignment {
        try #require(try await APIAssignment.query(on: app.db).filter(\.$testSetupID == testSetupID).first())
    }

    /// The course-level awards of `userID` in `course`.
    private func courseAwardIDs(of userID: UUID, in course: APICourse, on app: Application) async throws -> [String] {
        let ownerID = try course.requireID().uuidString
        return try await AchievementAwardStore.awards(for: userID, on: app.db)
            .filter { $0.achievementLevel == .course && $0.ownerID == ownerID }
            .map(\.achievementID).sorted()
    }

    /// A target counts the assignments that it names and no other. Lab 0 is
    /// in the section, carries the concept and is in the list; lab 1 is in
    /// none of them. So one graded lab is in the count, and two are not.
    @Test(arguments: [TargetKind.courseSection, .concept, .assignments])
    func aTargetCountsOnlyTheAssignmentsItNames(_ kind: TargetKind) async throws {
        try await withTestApp { app in
            let seeded = try await seedCourse(labs: 2, on: app)
            let section = APICourseSection(name: "Unit 1", sortOrder: 0, courseID: try seeded.course.requireID())
            try await section.save(on: app.db)
            let sectionID = try section.requireID()
            let lab = try await Self.assignment("course_ach_0", on: app)
            lab.sectionID = sectionID
            lab.concept = .loops
            try await lab.save(on: app.db)
            let ref: String =
                switch kind {
                case .courseSection: sectionID.uuidString
                case .concept: AssignmentConcept.loops.rawValue
                default: lab.publicID
                }
            let target = AchievementTarget(kind: kind, ref: ref)
            seeded.course.courseAchievements = [
                Self.courseBadge("one_named", .assignmentsGraded, atLeast: 1, target: target),
                Self.courseBadge("two_named", .assignmentsGraded, atLeast: 2, target: target),
            ]

            let granted = try await AchievementAwardStore.grantCourseAchievements(
                for: try seeded.student.requireID(), in: seeded.course, on: app.db)

            #expect(granted.map(\.achievementID) == ["one_named"])
        }
    }

    /// An open assignment of another course is in no count of this course,
    /// although the same student has a graded submission to it.
    @Test func anAssignmentOfAnotherCourseCountsForNothing() async throws {
        try await withTestApp { app in
            let seeded = try await seedCourse(labs: 1, on: app)
            let otherCourseID = try await app.testCourseID(code: "OTHER101", name: "Other Course")
            try await makeTestSetup(
                on: app, id: "course_ach_other", courseID: otherCourseID, withNotebook: false, withZip: false)
            try await APIAssignment(testSetupID: "course_ach_other", title: "Other lab", courseID: otherCourseID)
                .save(on: app.db)
            try await arInsertSubmission(
                id: "course_ach_other_sub", testSetupID: "course_ach_other",
                userID: try seeded.student.requireID(), on: app)
            try await wrInsertResult(
                submissionID: "course_ach_other_sub", outcomes: [wrMakeOutcome(name: "t1", status: .pass)], on: app)

            let granted = try await AchievementAwardStore.grantCourseAchievements(
                for: try seeded.student.requireID(), in: seeded.course, on: app.db)

            #expect(granted.isEmpty)
        }
    }

    /// An `achievementsEarned` condition counts the student's own badges.
    /// Another student's badge on the same lab is not in the count.
    @Test func achievementsEarnedCountsOnlyTheStudentsOwnBadges() async throws {
        try await withTestApp { app in
            let seeded = try await seedCourse(labs: 2, on: app)
            let other = try await arInsertStudent(username: "course_ach_other", on: app)
            let otherID = try other.requireID()
            try await arInsertSubmission(
                id: "course_ach_0_other", testSetupID: "course_ach_0", userID: otherID, on: app)
            let badge = AchievementBadge(id: "first_try_perfect", label: "Ace", tooltip: "First try.")
            try await AchievementAwardStore.record(
                [.init(testSetupID: "course_ach_0", submissionID: "course_ach_0_other", badges: [badge])],
                earnedBy: otherID, on: app.db)
            seeded.course.courseAchievements = [Self.courseBadge("one_badge", .achievementsEarned, atLeast: 1)]

            #expect(
                try await AchievementAwardStore.grantCourseAchievements(
                    for: try seeded.student.requireID(), in: seeded.course, on: app.db
                ).isEmpty)
            #expect(
                try await AchievementAwardStore.grantCourseAchievements(for: otherID, in: seeded.course, on: app.db)
                    .map(\.achievementID) == ["one_badge"])
        }
    }

    /// Only the student's own course-level award in this course stops a
    /// grant. The same achievement ID held by another student, held in
    /// another course, or held at the assignment level does not.
    @Test func anAwardOfAnotherStudentCourseOrLevelDoesNotStopTheGrant() async throws {
        try await withTestApp { app in
            let seeded = try await seedCourse(labs: 2, on: app)
            let userID = try seeded.student.requireID()
            let courseID = try seeded.course.requireID().uuidString
            let otherID = try await arInsertStudent(username: "course_ach_other", on: app).requireID()
            for (owner, level, ownerID) in [
                (otherID, AchievementLevel.course, courseID),
                (userID, .course, UUID().uuidString),
                (userID, .assignment, courseID),
            ] {
                try await APIAchievementAward(
                    userID: owner, level: level, ownerID: ownerID, achievementID: "course_badge",
                    submissionID: nil, label: "Elsewhere", detail: nil
                ).create(on: app.db)
            }

            let granted = try await AchievementAwardStore.grantCourseAchievements(
                for: userID, in: seeded.course, on: app.db)

            #expect(granted.map(\.achievementID) == ["course_badge"])
        }
    }

    /// The staff Recompute reads the stored awards and the badges of the
    /// whole roster at once. Each student is still judged by the student's
    /// own stored awards and badges. Student A holds the course badge already
    /// and has one badge on a lab. Student B holds the course badge only in
    /// another course and at the assignment level, and has no badge on a lab.
    @Test func theStaffRecomputeReadsEachStudentsOwnRows() async throws {
        try await withTestApp { app in
            let seeded = try await seedCourse(labs: 2, on: app)
            let studentA = try seeded.student.requireID()
            let studentB = try await arInsertStudent(username: "course_ach_b", on: app).requireID()
            for index in 0..<2 {
                let submissionID = "course_ach_\(index)_b"
                try await arInsertSubmission(
                    id: submissionID, testSetupID: "course_ach_\(index)", userID: studentB, on: app)
                try await wrInsertResult(
                    submissionID: submissionID, outcomes: [wrMakeOutcome(name: "t1", status: .pass)], on: app)
            }
            let courseID = try seeded.course.requireID().uuidString
            for (owner, level, ownerID) in [
                (studentA, AchievementLevel.course, courseID),
                (studentB, .course, UUID().uuidString),
                (studentB, .assignment, courseID),
            ] {
                try await APIAchievementAward(
                    userID: owner, level: level, ownerID: ownerID, achievementID: "course_badge",
                    submissionID: nil, label: "Two labs", detail: nil
                ).create(on: app.db)
            }
            let badge = AchievementBadge(id: "first_try_perfect", label: "Ace", tooltip: "First try.")
            try await AchievementAwardStore.record(
                [.init(testSetupID: "course_ach_0", submissionID: seeded.submissionIDs[0], badges: [badge])],
                earnedBy: studentA, on: app.db)
            seeded.course.courseAchievements = [
                Self.courseBadge("course_badge", .assignmentsGraded, atLeast: 2),
                Self.courseBadge("one_badge", .achievementsEarned, atLeast: 1),
            ]
            let log = CapturedLog()

            await AchievementAwardStore.grantCourseAchievementsOrLog(
                forStudents: [studentA, studentB], in: seeded.course, on: app.db, logger: log.logger)

            #expect(
                try await courseAwardIDs(of: studentA, in: seeded.course, on: app) == ["course_badge", "one_badge"])
            #expect(try await courseAwardIDs(of: studentB, in: seeded.course, on: app) == ["course_badge"])
            #expect(log.messages(containing: "course achievement").isEmpty)
        }
    }

    /// The staff Recompute decides which assignments students can see at
    /// its `now`. A closed lab is visible once its due date has passed.
    @Test func theStaffRecomputeReadsVisibilityAtItsNow() async throws {
        try await withTestApp { app in
            let seeded = try await seedCourse(labs: 1, hiddenLabs: 1, on: app)
            let userID = try seeded.student.requireID()
            let closed = try await Self.assignment("course_ach_1", on: app)
            closed.dueAt = Date().addingTimeInterval(86_400)
            try await closed.save(on: app.db)
            let logger = Logger(label: "CourseAchievementsTests")

            await AchievementAwardStore.grantCourseAchievementsOrLog(
                forStudents: [userID], in: seeded.course, on: app.db, logger: logger)
            #expect(try await courseAwardIDs(of: userID, in: seeded.course, on: app).isEmpty)

            await AchievementAwardStore.grantCourseAchievementsOrLog(
                forStudents: [userID], in: seeded.course, on: app.db, logger: logger,
                now: Date().addingTimeInterval(2 * 86_400))
            #expect(try await courseAwardIDs(of: userID, in: seeded.course, on: app) == ["course_badge"])
        }
    }

    /// A row that another write stored first is skipped, and it is not a
    /// failure. A roster that names the student twice makes the second write
    /// meet the row of the first.
    @Test func aRowAnotherWriteStoredFirstIsSkippedWithoutAWarning() async throws {
        try await withTestApp { app in
            let seeded = try await seedCourse(labs: 2, on: app)
            let userID = try seeded.student.requireID()
            let log = CapturedLog()

            await AchievementAwardStore.grantCourseAchievementsOrLog(
                forStudents: [userID, userID], in: seeded.course, on: app.db, logger: log.logger)

            #expect(try await courseAwardIDs(of: userID, in: seeded.course, on: app) == ["course_badge"])
            #expect(log.messages(containing: "course achievement").isEmpty)
        }
    }

    /// Course deletion removes the course-level awards of the course only.
    /// An assignment-level row is never removed here, whatever its owner ID.
    @Test func deletingTheCourseAwardsLeavesAssignmentLevelRows() async throws {
        try await withTestApp { app in
            let seeded = try await seedCourse(labs: 2, on: app)
            let userID = try seeded.student.requireID()
            let courseID = try seeded.course.requireID()
            try await AchievementAwardStore.grantCourseAchievements(for: userID, in: seeded.course, on: app.db)
            try await APIAchievementAward(
                userID: userID, level: .assignment, ownerID: courseID.uuidString, achievementID: "x",
                submissionID: nil, label: "Assignment", detail: nil
            ).create(on: app.db)

            try await AchievementAwardStore.deleteCourseAwards(forCourse: courseID, on: app.db)

            #expect(try await AchievementAwardStore.awards(for: userID, on: app.db).map(\.label) == ["Assignment"])
        }
    }
}
