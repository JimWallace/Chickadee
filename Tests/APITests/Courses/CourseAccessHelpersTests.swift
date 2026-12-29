// Tests for the shared course-visibility/access helpers in
// CourseAccessHelpers.swift — the single resolver behind the dashboard tab
// strip (`resolveActiveCourse`) and the MCP listing surface (`list_courses`,
// `resources/list`), and the single enrollment predicate behind the web guard
// and the MCP tools' `authorizeCourseAccess`. These pin the policy: enrollment
// rows only, archived courses hidden from visibility, no role bypass inside
// the helpers themselves.

import Core
import Fluent
import Testing
import Vapor

@testable import APIServer

@Suite struct CourseAccessHelpersTests {
    @Test func enrolledCoursesReturnsOnlyEnrollmentRowsSortedByCode() async throws {
        try await withTestApp { app in
            let zz = try await makeTestCourse(on: app, code: "ZZ100", name: "Last")
            let aa = try await makeTestCourse(on: app, code: "AA100", name: "First")
            _ = try await makeTestCourse(on: app, code: "CS246", name: "Not enrolled")
            let user = try await makeTestUser(on: app, username: "prof", role: "instructor")
            try await makeTestEnrollment(on: app, userID: user.requireID(), courseID: zz.requireID())
            try await makeTestEnrollment(on: app, userID: user.requireID(), courseID: aa.requireID())

            let courses = try await enrolledCourses(for: user.requireID(), on: app.db)
            #expect(courses.map(\.code) == ["AA100", "ZZ100"])
        }
    }

    /// The visible set is the caller's own enrollments: a course that only
    /// another user is enrolled in does not appear, and neither does a second
    /// copy of a course that both users are enrolled in.
    @Test func enrolledCoursesLeavesOutOtherUsersEnrollments() async throws {
        try await withTestApp { app in
            let shared = try await makeTestCourse(on: app, code: "CS136", name: "Shared")
            let theirs = try await makeTestCourse(on: app, code: "CS246", name: "Theirs")
            let user = try await makeTestUser(on: app, username: "prof")
            let classmate = try await makeTestUser(on: app, username: "classmate")
            try await makeTestEnrollment(on: app, userID: user.requireID(), courseID: shared.requireID(), role: .ta)
            try await makeTestEnrollment(on: app, userID: classmate.requireID(), courseID: shared.requireID())
            try await makeTestEnrollment(on: app, userID: classmate.requireID(), courseID: theirs.requireID())

            let pairs = try await enrolledCoursesWithRoles(for: user.requireID(), on: app.db)
            #expect(pairs.map(\.course.code) == ["CS136"])
            #expect(pairs.map(\.role) == [.ta])
        }
    }

    @Test func enrolledCoursesHidesArchived() async throws {
        try await withTestApp { app in
            let live = try await makeTestCourse(on: app, code: "CS136", name: "Live")
            let old = try await makeTestCourse(on: app, code: "CS001", name: "Retired")
            old.isArchived = true
            try await old.save(on: app.db)
            let user = try await makeTestUser(on: app, username: "prof", role: "instructor")
            try await makeTestEnrollment(on: app, userID: user.requireID(), courseID: live.requireID())
            try await makeTestEnrollment(on: app, userID: user.requireID(), courseID: old.requireID())

            let courses = try await enrolledCourses(for: user.requireID(), on: app.db)
            #expect(courses.map(\.code) == ["CS136"])
        }
    }

    @Test func enrolledCoursesCarriesNoAdminBypass() async throws {
        try await withTestApp { app in
            _ = try await makeTestCourse(on: app, code: "CS136", name: "Systems")
            let boss = try await makeTestUser(on: app, username: "boss", role: "admin")

            let courses = try await enrolledCourses(for: boss.requireID(), on: app.db)
            #expect(courses.isEmpty)
        }
    }

    @Test func userIsEnrolledTracksTheEnrollmentRow() async throws {
        try await withTestApp { app in
            let course = try await makeTestCourse(on: app, code: "CS136", name: "Systems")
            let user = try await makeTestUser(on: app, username: "prof", role: "instructor")

            #expect(
                try await userIsEnrolled(
                    userID: user.requireID(), inCourse: course.requireID(), db: app.db) == false)
            try await makeTestEnrollment(on: app, userID: user.requireID(), courseID: course.requireID())
            #expect(
                try await userIsEnrolled(
                    userID: user.requireID(), inCourse: course.requireID(), db: app.db) == true)
        }
    }

    // MARK: - Staff visibility gates (#417 Slice G)

    /// `isCourseStaff` is true for an admin, and for a TA or an instructor of
    /// that course. A student, a user with no enrollment, and a user who is
    /// staff in a different course are not staff here.
    @Test func isCourseStaffNeedsATAOrHigherRoleInThatCourse() async throws {
        try await withTestApp { app in
            let course = try await makeTestCourse(on: app, code: "CS136", name: "Systems")
            let other = try await makeTestCourse(on: app, code: "CS246", name: "Other")
            let courseID = try course.requireID()
            let student = try await makeTestUser(on: app, username: "student")
            let ta = try await makeTestUser(on: app, username: "ta")
            let instructor = try await makeTestUser(on: app, username: "prof")
            let elsewhere = try await makeTestUser(on: app, username: "elsewhere")
            let outsider = try await makeTestUser(on: app, username: "outsider")
            let admin = try await makeTestUser(on: app, username: "boss", role: "admin")
            try await makeTestEnrollment(on: app, userID: student.requireID(), courseID: courseID, role: .student)
            try await makeTestEnrollment(on: app, userID: ta.requireID(), courseID: courseID, role: .ta)
            try await makeTestEnrollment(
                on: app, userID: instructor.requireID(), courseID: courseID, role: .instructor)
            try await makeTestEnrollment(
                on: app, userID: elsewhere.requireID(), courseID: other.requireID(), role: .instructor)

            #expect(try await isCourseStaff(student, inCourse: courseID, db: app.db) == false)
            #expect(try await isCourseStaff(ta, inCourse: courseID, db: app.db) == true)
            #expect(try await isCourseStaff(instructor, inCourse: courseID, db: app.db) == true)
            #expect(try await isCourseStaff(elsewhere, inCourse: courseID, db: app.db) == false)
            #expect(try await isCourseStaff(outsider, inCourse: courseID, db: app.db) == false)
            // The admin holds no enrollment and is still staff.
            #expect(try await isCourseStaff(admin, inCourse: courseID, db: app.db) == true)
            // A user that was never saved has no ID, so it is not staff.
            let unsaved = APIUser(username: "ghost", passwordHash: "x", role: "student")
            #expect(try await isCourseStaff(unsaved, inCourse: courseID, db: app.db) == false)
        }
    }

    /// `isSubmissionStaff` finds the course of the submission's own test setup
    /// and applies `isCourseStaff` there. A TA of one course is not staff for a
    /// submission to a setup of a different course. A setup ID that no setup
    /// has gives false, also for an admin.
    @Test func isSubmissionStaffUsesTheCourseOfTheSubmissionSetup() async throws {
        try await withTestApp { app in
            let mine = try await makeTestCourse(on: app, code: "CS136", name: "Systems")
            let theirs = try await makeTestCourse(on: app, code: "CS246", name: "Other")
            let ta = try await makeTestUser(on: app, username: "ta")
            let learner = try await makeTestUser(on: app, username: "learner")
            let admin = try await makeTestUser(on: app, username: "boss", role: "admin")
            try await makeTestEnrollment(on: app, userID: ta.requireID(), courseID: mine.requireID(), role: .ta)
            // The setup of the other course is saved first, so a read that
            // ignores the setup ID finds it before the setup of the TA's course.
            try await makeTestSetup(on: app, id: "setup-theirs", courseID: theirs.requireID())
            try await makeTestSetup(on: app, id: "setup-mine", courseID: mine.requireID())
            let mineSubmission = try await makeTestSubmission(
                on: app, id: "sub-mine", setupID: "setup-mine", userID: learner.requireID())
            let theirSubmission = try await makeTestSubmission(
                on: app, id: "sub-theirs", setupID: "setup-theirs", userID: learner.requireID())

            #expect(try await isSubmissionStaff(ta, submission: mineSubmission, on: app.db) == true)
            #expect(try await isSubmissionStaff(ta, submission: theirSubmission, on: app.db) == false)
            #expect(try await isSubmissionStaff(ta, testSetupID: "setup-mine", on: app.db) == true)
            #expect(try await isSubmissionStaff(ta, testSetupID: "setup-theirs", on: app.db) == false)
            #expect(try await isSubmissionStaff(learner, testSetupID: "setup-mine", on: app.db) == false)
            #expect(try await isSubmissionStaff(admin, testSetupID: "setup-theirs", on: app.db) == true)
            #expect(try await isSubmissionStaff(ta, testSetupID: "no-such-setup", on: app.db) == false)
            #expect(try await isSubmissionStaff(admin, testSetupID: "no-such-setup", on: app.db) == false)
        }
    }

    // MARK: - Per-request role memo (#1382 item 3)

    @Test func cachedCourseRoleIsMemoizedPerRequest() async throws {
        try await withTestApp { app in
            let course = try await makeTestCourse(on: app, code: "CS136", name: "Systems")
            let user = try await makeTestUser(on: app, username: "ta_user")
            let enrollment = APICourseEnrollment(
                userID: try user.requireID(), courseID: try course.requireID(), role: .ta)
            try await enrollment.save(on: app.db)

            let req = makeTestRequest(on: app)
            #expect(try await req.cachedIsCourseStaff(user, inCourse: course.requireID()))

            // Downgrade the enrollment behind the request's back: the memoized
            // answer holds for the rest of THIS request (that is the memo
            // working — one enrollment read per request)...
            enrollment.role = .student
            try await enrollment.save(on: app.db)
            #expect(try await req.cachedIsCourseStaff(user, inCourse: course.requireID()))

            // ...while a fresh request resolves the new role.
            let fresh = makeTestRequest(on: app)
            #expect(try await fresh.cachedIsCourseStaff(user, inCourse: course.requireID()) == false)
        }
    }

    @Test func cachedEnrollmentGuardMatchesTheFreeFunction() async throws {
        try await withTestApp { app in
            let course = try await makeTestCourse(on: app, code: "CS136", name: "Systems")
            let courseID = try course.requireID()
            let outsider = try await makeTestUser(on: app, username: "outsider")
            let member = try await makeTestUser(on: app, username: "member")
            try await makeTestEnrollment(on: app, userID: member.requireID(), courseID: courseID)
            let admin = try await makeTestUser(on: app, username: "boss", role: "admin")

            let req = makeTestRequest(on: app)
            await #expect(throws: AppError.self) {
                try await req.cachedRequireCourseEnrollment(caller: outsider, courseID: courseID)
            }
            try await req.cachedRequireCourseEnrollment(caller: member, courseID: courseID)
            // A nil role is memoized too — the denial repeats without a fresh
            // read, and stays a denial.
            await #expect(throws: AppError.self) {
                try await req.cachedRequireCourseEnrollment(caller: outsider, courseID: courseID)
            }
            // Admins bypass, as in `requireCourseEnrollment`.
            try await req.cachedRequireCourseEnrollment(caller: admin, courseID: courseID)
        }
    }

    @Test func mcpCourseAccessDeniesUnenrolledAdmin() async throws {
        // The MCP path: an admin token is enrollment-scoped — denied before
        // enrolling, allowed after, revoked again on unenroll.
        try await withTestApp { app in
            let course = try await makeTestCourse(on: app, code: "CS136", name: "Systems")
            let boss = try await makeTestUser(on: app, username: "boss", role: "admin")
            let context = mcpContext(app, subject: "boss")

            await #expect(throws: MCPToolError.self) {
                try await context.authorizeCourseAccess(course.requireID())
            }

            let enrollment = APICourseEnrollment(
                userID: try boss.requireID(), courseID: try course.requireID())
            try await enrollment.save(on: app.db)
            try await context.authorizeCourseAccess(course.requireID())

            try await enrollment.delete(on: app.db)
            await #expect(throws: MCPToolError.self) {
                try await context.authorizeCourseAccess(course.requireID())
            }
        }
    }
}
