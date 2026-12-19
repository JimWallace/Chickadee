// Tests/APITests/Courses/EnsureSeededEnrollmentTests.swift

import Core
import Fluent
import Testing
import Vapor

@testable import APIServer

@Suite struct EnsureSeededEnrollmentTests {
    @Test func enrollsOnceAndIsIdempotent() async throws {
        try await withTestApp { app in
            let course = try await makeTestCourse(on: app, code: "CS136", name: "Systems")
            let user = try await makeTestUser(on: app, username: "student1")
            let userID = try user.requireID()
            let courseID = try course.requireID()

            let created = try await ensureSeededEnrollment(userID: userID, courseID: courseID, on: app.db)
            let repeated = try await ensureSeededEnrollment(userID: userID, courseID: courseID, on: app.db)
            #expect(created == true)
            #expect(repeated == false)

            let rows = try await APICourseEnrollment.query(on: app.db)
                .filter(\.$userID == userID)
                .filter(\.$course.$id == courseID)
                .count()
            #expect(rows == 1)
        }
    }

    /// Only a row for the same user in the same course stops the enrollment.
    /// A row of the same user in another course, or of another user in this
    /// course, does not. The new row takes its role from the deployment role.
    @Test func onlyTheSameUserAndCourseCountAsEnrolled() async throws {
        try await withTestApp { app in
            let course = try await makeTestCourse(on: app, code: "CS136", name: "Systems")
            let other = try await makeTestCourse(on: app, code: "CS246", name: "Other")
            let user = try await makeTestUser(on: app, username: "student1")
            let classmate = try await makeTestUser(on: app, username: "student2")
            let admin = try await makeTestUser(on: app, username: "boss", role: "admin")
            let courseID = try course.requireID()
            try await makeTestEnrollment(on: app, userID: user.requireID(), courseID: other.requireID())
            try await makeTestEnrollment(on: app, userID: classmate.requireID(), courseID: courseID)

            #expect(try await ensureSeededEnrollment(userID: user.requireID(), courseID: courseID, on: app.db))
            #expect(try await ensureSeededEnrollment(userID: admin.requireID(), courseID: courseID, on: app.db))

            #expect(try await courseRole(of: user.requireID(), inCourse: courseID, db: app.db) == .student)
            #expect(try await courseRole(of: admin.requireID(), inCourse: courseID, db: app.db) == .instructor)
        }
    }
}
