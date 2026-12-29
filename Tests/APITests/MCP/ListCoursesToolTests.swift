// Tests for ListCoursesTool, backed by a real test database.

import Fluent
import Testing
import Vapor

@testable import APIServer

@Suite struct ListCoursesToolTests {
    @Test func instructorSeesOnlyEnrolledCourses() async throws {
        try await withTestApp { app in
            let cs136 = try await makeTestCourse(on: app, code: "CS136", name: "Systems")
            _ = try await makeTestCourse(on: app, code: "CS246", name: "OOP")
            let tester = try await makeTestUser(on: app, username: "tester", role: "instructor")
            try await makeTestEnrollment(on: app, userID: tester.requireID(), courseID: try cs136.requireID())

            let output = try await ListCoursesTool().execute(
                ListCoursesTool.Input(), mcpContext(app, subject: "tester"))
            #expect(output.courses.map(\.code) == ["CS136"])
        }
    }

    @Test func studentSubjectIsDenied() async throws {
        try await withTestApp { app in
            let cs136 = try await makeTestCourse(on: app, code: "CS136", name: "Systems")
            let student = try await makeTestUser(on: app, username: "stud")
            try await makeTestEnrollment(on: app, userID: student.requireID(), courseID: try cs136.requireID())
            // Even enrolled, a student-role subject may not use MCP.
            await #expect(throws: MCPToolError.self) {
                _ = try await ListCoursesTool().execute(
                    ListCoursesTool.Input(), mcpContext(app, subject: "stud"))
            }
        }
    }

    @Test func adminSeesOnlyEnrolledCourses() async throws {
        // Admins are enrollment-scoped like everyone else: an agent token never
        // reaches further than the courses its human is enrolled in.
        try await withTestApp { app in
            let cs136 = try await makeTestCourse(on: app, code: "CS136", name: "Systems")
            _ = try await makeTestCourse(on: app, code: "CS246", name: "OOP")
            let boss = try await makeTestUser(on: app, username: "boss", role: "admin")
            try await makeTestEnrollment(on: app, userID: boss.requireID(), courseID: try cs136.requireID())

            let output = try await ListCoursesTool().execute(
                ListCoursesTool.Input(), mcpContext(app, subject: "boss"))
            #expect(output.courses.map(\.code) == ["CS136"])
        }
    }

    @Test func archivedCoursesAreHidden() async throws {
        // Mirrors the dashboard tab strip: archiving a course drops it from the
        // agent's view even while the enrollment row remains.
        try await withTestApp { app in
            let cs136 = try await makeTestCourse(on: app, code: "CS136", name: "Systems")
            let old = try await makeTestCourse(on: app, code: "CS001", name: "Retired")
            old.isArchived = true
            try await old.save(on: app.db)
            let tester = try await makeTestUser(on: app, username: "tester", role: "instructor")
            try await makeTestEnrollment(on: app, userID: tester.requireID(), courseID: try cs136.requireID())
            try await makeTestEnrollment(on: app, userID: tester.requireID(), courseID: try old.requireID())

            let output = try await ListCoursesTool().execute(
                ListCoursesTool.Input(), mcpContext(app, subject: "tester"))
            #expect(output.courses.map(\.code) == ["CS136"])
        }
    }

    @Test func everyEnrolledCourseIsListedWithItsOwnName() async throws {
        // Mutation batch 70: a row that reported the course code as its name
        // survived. No test read `name`, and a course's name is the only field
        // that tells an agent what an opaque code is. Two courses, so a list
        // cut to its first course also fails here.
        try await withTestApp { app in
            let cs136 = try await makeTestCourse(on: app, code: "CS136", name: "Systems")
            let cs246 = try await makeTestCourse(on: app, code: "CS246", name: "OOP")
            let tester = try await makeTestUser(on: app, username: "tester", role: "instructor")
            try await makeTestEnrollment(on: app, userID: tester.requireID(), courseID: try cs136.requireID())
            try await makeTestEnrollment(on: app, userID: tester.requireID(), courseID: try cs246.requireID())

            let output = try await ListCoursesTool().execute(
                ListCoursesTool.Input(), mcpContext(app, subject: "tester"))
            #expect(output.courses.map(\.code) == ["CS136", "CS246"])
            #expect(output.courses.map(\.name) == ["Systems", "OOP"])
        }
    }

    @Test func aReadOnlyGrantMayListCourses() {
        // Mutation batch 70: a `[.write]` scope requirement survived. An agent
        // with a read-only grant calls this tool first to learn where it may
        // read; requiring write would refuse it that first step.
        #expect(ListCoursesTool.requiredScopes == [.read])
    }

    @Test func unknownSubjectIsDenied() async throws {
        try await withTestApp { app in
            _ = try await makeTestCourse(on: app, code: "CS136", name: "Systems")
            await #expect(throws: MCPToolError.self) {
                _ = try await ListCoursesTool().execute(
                    ListCoursesTool.Input(), mcpContext(app, subject: "ghost"))
            }
        }
    }
}
