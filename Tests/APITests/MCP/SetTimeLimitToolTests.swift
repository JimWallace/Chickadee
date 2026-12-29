// Tests for SetTimeLimitTool (set an assignment's default per-test execution
// time limit), backed by a real test database.

import Core
import Fluent
import Foundation
import Testing
import Vapor

@testable import APIServer

@Suite struct SetTimeLimitToolTests {
    private let manifest =
        TestManifests.workerEmpty

    private func fixture(on app: Application) async throws -> APIAssignment {
        try await seedMCPAssignment(
            on: app, setupID: "setup_tl", manifest: manifest)
    }

    @Test func setsDefaultTimeLimitWithoutClosing() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            #expect(assignment.visibility == .open)

            let out = try await SetTimeLimitTool().execute(
                .init(assignmentPublicID: assignment.publicID, seconds: 30), mcpContext(app))
            #expect(out.timeLimitSeconds == 30)

            let setup = try #require(try await APITestSetup.find(assignment.testSetupID, on: app.db))
            #expect(setup.decodedManifest()?.timeLimitSeconds == 30)
            // Metadata-style edit: the assignment stays open, not closed.
            let reloaded = try #require(try await APIAssignment.find(assignment.id, on: app.db))
            #expect(reloaded.visibility == .open)
        }
    }

    @Test func rejectsZero() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            await #expect(throws: MCPToolError.self) {
                _ = try await SetTimeLimitTool().execute(
                    .init(assignmentPublicID: assignment.publicID, seconds: 0), mcpContext(app))
            }
        }
    }

    @Test func rejectsNegative() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            await #expect(throws: MCPToolError.self) {
                _ = try await SetTimeLimitTool().execute(
                    .init(assignmentPublicID: assignment.publicID, seconds: -5), mcpContext(app))
            }
        }
    }

    @Test func rejectsAboveMax() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            await #expect(throws: MCPToolError.self) {
                _ = try await SetTimeLimitTool().execute(
                    .init(assignmentPublicID: assignment.publicID, seconds: 601), mcpContext(app))
            }
        }
    }

    @Test func aCourseStudentWhoIsStaffElsewhereIsRefused() async throws {
        // Mutation batch 70: a `.student` floor in place of `.ta` survived.
        // MCP eligibility is coarse (TA or above in any course), so an account
        // that staffs one course passes it, and only the per-course floor
        // keeps that account from changing a course it is a student in.
        try await withTestApp { app in
            let assignment = try await seedMCPAssignment(
                on: app, setupID: "setup_tl_floor", manifest: manifest, enroll: false)
            let staffed = try await makeTestCourse(on: app, code: "CS999", name: "Staffed")
            let tester = try await mcpTestUser(on: app)
            try await makeTestEnrollment(
                on: app, userID: try tester.requireID(), courseID: try staffed.requireID(), role: .ta)
            try await makeTestEnrollment(
                on: app, userID: try tester.requireID(), courseID: assignment.courseID, role: .student)

            await #expect(throws: MCPToolError.self) {
                _ = try await SetTimeLimitTool().execute(
                    .init(assignmentPublicID: assignment.publicID, seconds: 30), mcpContext(app))
            }
            let setup = try #require(try await APITestSetup.find(assignment.testSetupID, on: app.db))
            #expect(setup.decodedManifest()?.timeLimitSeconds == 10)
        }
    }

    @Test func theToolIsDeclaredAnIdempotentNonDestructiveWrite() throws {
        // Mutation batch 70: `destructiveHint: true` and `idempotentHint:
        // false` both survived. A client reads these hints to decide whether
        // to ask before a call and whether a retry is safe; setting the same
        // limit twice has no further effect, and nothing is lost.
        #expect(SetTimeLimitTool.requiredScopes == [.write])
        let annotations = try #require(SetTimeLimitTool.annotations)
        #expect(annotations.readOnlyHint == false)
        #expect(annotations.destructiveHint == false)
        #expect(annotations.idempotentHint == true)
    }

    @Test func acceptsBoundaryValues() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            let low = try await SetTimeLimitTool().execute(
                .init(assignmentPublicID: assignment.publicID, seconds: 1), mcpContext(app))
            #expect(low.timeLimitSeconds == 1)
            let high = try await SetTimeLimitTool().execute(
                .init(assignmentPublicID: assignment.publicID, seconds: 600), mcpContext(app))
            #expect(high.timeLimitSeconds == 600)
        }
    }
}
