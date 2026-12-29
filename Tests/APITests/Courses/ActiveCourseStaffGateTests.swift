// Tests/APITests/Courses/ActiveCourseStaffGateTests.swift
//
// Phase 4b (docs/multi-course-roles.md): the /instructor group is gated on
// *per-course* staff authority (ActiveCourseStaffMiddleware) — it admits
// admins and a user who is staff (TA or instructor) in their active course,
// and turns away a student in the active course with 403. This is the
// access-control flip that makes per-course instructors able to author while
// keeping a per-course student out of instructor tools.

import Core
import Fluent
import Testing
import VaporTesting

@testable import APIServer

@Suite(.serialized) struct ActiveCourseStaffGateTests {

    /// Drives GET /instructor as `username` (global role `globalRole`) enrolled
    /// in the single course with `courseRole`, returning the response status.
    private func instructorGateStatus(
        username: String, globalRole: String, courseRole: CourseRole,
        courseID: UUID, on app: Application
    ) async throws -> HTTPStatus {
        let cookie = try await loginUser(username: username, password: "pass", role: globalRole, on: app)
        let user = try #require(
            try await APIUser.query(on: app.db).filter(\.$username == username).first())
        try await APICourseEnrollment(
            userID: try user.requireID(), courseID: courseID, role: courseRole
        ).save(on: app.db)

        var status: HTTPStatus = .ok
        try await app.asyncTest(
            .GET, "/instructor",
            beforeRequest: { req in req.headers.add(name: .cookie, value: cookie) },
            afterResponse: { res in status = res.status })
        return status
    }

    @Test func admitsPerCourseInstructorAndTurnsAwayPerCourseStudent() async throws {
        try await withTestApp { app in
            let course = APICourse(code: "CS500", name: "Lab", enrollmentMode: .closed)
            try await course.save(on: app.db)
            let courseID = try course.requireID()

            // A global *student* enrolled as a per-course instructor is admitted.
            let instructorStatus = try await instructorGateStatus(
                username: "pcinstructor", globalRole: "student", courseRole: .instructor,
                courseID: courseID, on: app)
            #expect(instructorStatus == .ok, "a per-course instructor (global student) may use /instructor")

            // A global *student* enrolled as a student is turned away (403).
            let studentStatus = try await instructorGateStatus(
                username: "pcstudent", globalRole: "student", courseRole: .student,
                courseID: courseID, on: app)
            #expect(studentStatus != .ok, "a per-course student must not reach /instructor")
        }
    }

    @Test func admitsAdminEvenWithoutInstructorRole() async throws {
        try await withTestApp { app in
            let course = APICourse(code: "CS500", name: "Lab", enrollmentMode: .closed)
            try await course.save(on: app.db)
            // Admin enrolled with a *student* per-course role still gets in.
            let status = try await instructorGateStatus(
                username: "adm", globalRole: "admin", courseRole: .student,
                courseID: try course.requireID(), on: app)
            #expect(status == .ok, "admin bypasses the per-course instructor gate")
        }
    }

    /// A TA is staff: the gate admits a per-course TA, the lowest staff role.
    @Test func admitsPerCourseTA() async throws {
        try await withTestApp { app in
            let course = APICourse(code: "CS500", name: "Lab", enrollmentMode: .closed)
            try await course.save(on: app.db)
            let status = try await instructorGateStatus(
                username: "pcta", globalRole: "student", courseRole: .ta,
                courseID: try course.requireID(), on: app)
            #expect(status == .ok, "a per-course TA may use /instructor")
        }
    }

    /// A signed-in student is refused with 403, not sent to sign in again.
    @Test func turnsAwayAPerCourseStudentWithForbidden() async throws {
        try await withTestApp { app in
            let course = APICourse(code: "CS500", name: "Lab", enrollmentMode: .closed)
            try await course.save(on: app.db)
            let status = try await instructorGateStatus(
                username: "pcstudent403", globalRole: "student", courseRole: .student,
                courseID: try course.requireID(), on: app)
            #expect(status == .forbidden)
        }
    }

    /// A signed-in user with no active course is not staff anywhere, so the
    /// gate refuses them.
    @Test func turnsAwayAUserWithNoActiveCourse() async throws {
        try await withTestApp { app in
            let course = APICourse(code: "CS500", name: "Lab", enrollmentMode: .closed)
            try await course.save(on: app.db)
            let cookie = try await loginUser(
                username: "nocourse", password: "pass", role: "student", on: app)
            try await app.asyncTest(
                .GET, "/instructor",
                beforeRequest: { req in req.headers.add(name: .cookie, value: cookie) },
                afterResponse: { res in #expect(res.status == .forbidden) })
        }
    }

    /// A page request with no session is sent to the sign-in page. An `/api/`
    /// request with no session gets a bare 401.
    @Test func aRequestWithNoSessionIsSentToSignInOrRefused() async throws {
        try await withTestApp { app in
            try await app.asyncTest(.GET, "/instructor") { res in
                #expect(res.status == .seeOther)
                #expect(res.headers.first(name: .location) == "/login")
            }
            try await app.asyncTest(.GET, "/api/v1/uw-dates") { res in
                #expect(res.status == .unauthorized)
                #expect(res.headers.first(name: .location) == nil)
            }
        }
    }
}
