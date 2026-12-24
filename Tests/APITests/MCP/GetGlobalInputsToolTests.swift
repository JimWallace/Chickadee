// Tests for GetGlobalInputsTool (read-only view of an assignment's global
// inputs), backed by a real test database.

import Core
import Fluent
import Foundation
import Testing
import Vapor

@testable import APIServer

@Suite struct GetGlobalInputsToolTests {
    /// Manifest carrying one literal global variable and one expression.
    private let manifest =
        #"{"schemaVersion":1,"testSuites":[],"timeLimitSeconds":10,"globalVariables":[{"name":"limit","value":5}],"globalExpressions":[{"name":"offset","expression":"seed % 3"}]}"#

    private func fixture(on app: Application) async throws -> APIAssignment {
        try await seedMCPAssignment(
            on: app, setupID: "setup_gi", manifest: manifest)
    }

    @Test func returnsVariablesAndExpressions() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            let output = try await GetGlobalInputsTool().execute(
                GetGlobalInputsTool.Input(assignmentPublicID: assignment.publicID), mcpContext(app))
            #expect(output.assignmentPublicID == assignment.publicID)
            #expect(output.variables.map(\.name) == ["limit"])
            #expect(output.variables.first?.value == .int(5))
            #expect(output.expressions.map(\.name) == ["offset"])
            #expect(output.expressions.first?.expression == "seed % 3")
        }
    }

    /// A read tool: a TA of the course reads the global inputs. The tool
    /// resolves through the read gate, not the instructor-level write gate.
    @Test func aTAOfTheCourseReadsTheInputs() async throws {
        try await withTestApp { app in
            let course = try await makeTestCourse(on: app, code: "CS241", name: "Systems")
            let courseID = try course.requireID()
            let tester = try await makeTestUser(on: app, username: mcpTestSubject, role: "student")
            try await APICourseEnrollment(userID: try tester.requireID(), courseID: courseID, role: .ta)
                .save(on: app.db)
            try await makeTestSetup(on: app, id: "setup_gi_ta", courseID: courseID, manifest: manifest)
            let assignment = try await makeTestAssignment(
                on: app, testSetupID: "setup_gi_ta", courseID: courseID, title: "Lab")
            let output = try await GetGlobalInputsTool().execute(
                GetGlobalInputsTool.Input(assignmentPublicID: assignment.publicID), mcpContext(app))
            #expect(output.variables.map(\.name) == ["limit"])
            #expect(output.expressions.map(\.name) == ["offset"])
        }
    }

    @Test func unknownAssignmentThrows() async throws {
        try await withTestApp { app in
            _ = try await fixture(on: app)
            await #expect(throws: MCPToolError.self) {
                _ = try await GetGlobalInputsTool().execute(
                    GetGlobalInputsTool.Input(assignmentPublicID: "ZZZ999"), mcpContext(app))
            }
        }
    }
}
