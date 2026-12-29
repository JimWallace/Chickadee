// Tests for GetNotebookTool (read an assignment's notebook), backed by a real
// test database.

import Core
import Fluent
import Foundation
import Testing
import Vapor

@testable import APIServer

@Suite struct GetNotebookToolTests {
    private let twoCellNotebook = #"""
        {"nbformat":4,"nbformat_minor":5,"metadata":{},"cells":[
        {"cell_type":"markdown","metadata":{},"source":["# Lab"]},
        {"cell_type":"code","metadata":{},"source":["x = 1\n"],"outputs":[],"execution_count":null}
        ]}
        """#

    /// Course + enrolled instructor "tester" + setup (with the default empty
    /// notebook) + assignment.  Returns the assignment.
    private func fixture(
        on app: Application, withNotebook: Bool = true
    ) async throws
        -> APIAssignment
    {
        try await seedMCPAssignment(
            on: app, setupID: "setup_nb", withNotebook: withNotebook)
    }

    @Test func returnsNotebookWithCells() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            // Replace the default empty notebook with a two-cell one.
            try twoCellNotebook.write(
                toFile: app.testSetupsDirectory + "setup_nb.ipynb", atomically: true,
                encoding: .utf8)

            let output = try await GetNotebookTool().execute(
                GetNotebookTool.Input(assignmentPublicID: assignment.publicID), mcpContext(app))

            #expect(output.assignmentPublicID == assignment.publicID)
            #expect(output.cellCount == 2)
            // The returned notebook is a JSON object carrying a cells array.
            guard case .object(let root) = output.notebook, case .array(let cells)? = root["cells"]
            else {
                Issue.record("notebook output was not a JSON object with a cells array")
                return
            }
            #expect(cells.count == 2)
        }
    }

    @Test func outputValidatesAgainstTheAdvertisedSchema() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            try twoCellNotebook.write(
                toFile: app.testSetupsDirectory + "setup_nb.ipynb", atomically: true,
                encoding: .utf8)

            let output = try await GetNotebookTool().execute(
                GetNotebookTool.Input(assignmentPublicID: assignment.publicID), mcpContext(app))

            let schema = try #require(GetNotebookTool.outputSchema)
            let encoded = try JSONValue(encoding: output)
            #expect(MCPOutputSchemaValidator.violations(of: encoded, against: schema).isEmpty)
            #expect(encoded.objectValue?["cellCount"] == .int(2))
            // A read tool: content:read alone, and annotated read-only.
            #expect(GetNotebookTool.requiredScopes == [.read])
            #expect(GetNotebookTool.annotations?.readOnlyHint == true)
        }
    }

    @Test func notebookThatIsNotJSONIsAnExecutionFailure() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            try "not a notebook".write(
                toFile: app.testSetupsDirectory + "setup_nb.ipynb", atomically: true,
                encoding: .utf8)

            let error = await #expect(throws: MCPToolError.self) {
                _ = try await GetNotebookTool().execute(
                    GetNotebookTool.Input(assignmentPublicID: assignment.publicID), mcpContext(app))
            }
            #expect(error == .executionFailed(detail: "The stored notebook is not valid JSON."))
        }
    }

    @Test func missingNotebookIsAnInvalidArgument() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app, withNotebook: false)
            let error = await #expect(throws: MCPToolError.self) {
                _ = try await GetNotebookTool().execute(
                    GetNotebookTool.Input(assignmentPublicID: assignment.publicID), mcpContext(app))
            }
            #expect(error == .invalidArguments(detail: "This assignment has no notebook to return."))
        }
    }

    @Test func returnsEmptyCellsForBlankNotebook() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            let output = try await GetNotebookTool().execute(
                GetNotebookTool.Input(assignmentPublicID: assignment.publicID), mcpContext(app))
            #expect(output.cellCount == 0)
        }
    }

    @Test func unknownAssignmentThrows() async throws {
        try await withTestApp { app in
            _ = try await fixture(on: app)
            await #expect(throws: MCPToolError.self) {
                _ = try await GetNotebookTool().execute(
                    GetNotebookTool.Input(assignmentPublicID: "zzzzzz"), mcpContext(app))
            }
        }
    }

    @Test func throwsWhenNoNotebook() async throws {
        try await withTestApp { app in
            // Setup without a flat notebook and only an empty zip → nothing to return.
            let assignment = try await fixture(on: app, withNotebook: false)
            await #expect(throws: MCPToolError.self) {
                _ = try await GetNotebookTool().execute(
                    GetNotebookTool.Input(assignmentPublicID: assignment.publicID), mcpContext(app))
            }
        }
    }
}
