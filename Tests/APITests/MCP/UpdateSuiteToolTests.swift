// Tests for UpdateSuiteTool (per-script suite metadata edits), backed by a real
// test database.

import Core
import Fluent
import Foundation
import Testing
import Vapor

@testable import APIServer

@Suite struct UpdateSuiteToolTests {
    private let manifest = """
        {"schemaVersion":1,"testSuites":[\
        {"tier":"public","script":"test_a.sh","points":1},\
        {"tier":"public","script":"test_b.sh","points":1}\
        ],"timeLimitSeconds":10}
        """

    /// Course + enrolled instructor + setup (manifest above, with a real zip
    /// holding the two scripts so applySuiteEdit can rebuild it) + assignment.
    private func fixture(on app: Application, manifest: String? = nil) async throws -> APIAssignment {
        let assignment = try await seedMCPAssignment(
            on: app, setupID: "setup_us", manifest: manifest ?? self.manifest)
        // Replace the empty fixture zip with one that actually contains the
        // scripts named in the manifest, so the suite-edit zip rebuild succeeds.
        try await writeZipFixture(
            at: app.testSetupsDirectory + "setup_us.zip",
            entries: [(".placeholder", "x"), ("test_a.sh", "exit 0\n"), ("test_b.sh", "exit 0\n")])
        return assignment
    }

    @Test func updatesScriptTierAndPoints() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            let output = try await UpdateSuiteTool().execute(
                UpdateSuiteTool.Input(
                    assignmentPublicID: assignment.publicID,
                    edits: [
                        UpdateSuiteTool.ScriptEdit(
                            script: "test_a.sh", tier: "secret", points: 5, displayName: "First",
                            dependsOn: nil, sectionID: nil)
                    ]),
                mcpContext(app))
            #expect(output.updatedScripts == ["test_a.sh"])

            // Reload the persisted manifest and confirm the edit stuck.
            let reloaded = try #require(try await APITestSetup.find(assignment.testSetupID, on: app.db))
            let items = await buildSuitePayload(fromManifest: reloaded.manifest).items
            let a = try #require(items.first { $0.script?.script == "test_a.sh" })
            #expect(a.script?.tier == .secret)
            #expect(a.script?.points == 5)
            #expect(a.script?.displayName == "First")
            // The untouched script is unchanged.
            let b = try #require(items.first { $0.script?.script == "test_b.sh" })
            #expect(b.script?.tier == .pub)
            #expect(b.script?.points == 1)
        }
    }

    @Test func setsDependsOn() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            _ = try await UpdateSuiteTool().execute(
                UpdateSuiteTool.Input(
                    assignmentPublicID: assignment.publicID,
                    edits: [
                        UpdateSuiteTool.ScriptEdit(
                            script: "test_b.sh", tier: nil, points: nil, displayName: nil,
                            dependsOn: ["test_a.sh"], sectionID: nil)
                    ]),
                mcpContext(app))
            let reloaded = try #require(try await APITestSetup.find(assignment.testSetupID, on: app.db))
            let items = await buildSuitePayload(fromManifest: reloaded.manifest).items
            let b = try #require(items.first { $0.script?.script == "test_b.sh" })
            #expect(b.script?.dependsOn == ["test_a.sh"])
        }
    }

    /// A sectionID moves a script into that suite section, and an empty
    /// sectionID takes it out again. Nil leaves the section as it is.
    @Test func movesAScriptIntoASectionAndOutWithAnEmptyID() async throws {
        try await withTestApp { app in
            let sectioned = """
                {"schemaVersion":1,"sections":[{"id":"s1","name":"Part 1"}],"testSuites":[\
                {"tier":"public","script":"test_a.sh","points":1,"sectionID":"s1"},\
                {"tier":"public","script":"test_b.sh","points":1}\
                ],"timeLimitSeconds":10}
                """
            let assignment = try await fixture(on: app, manifest: sectioned)
            func edit(_ script: String, sectionID: String?) async throws {
                _ = try await UpdateSuiteTool().execute(
                    UpdateSuiteTool.Input(
                        assignmentPublicID: assignment.publicID,
                        edits: [
                            UpdateSuiteTool.ScriptEdit(
                                script: script, tier: nil, points: nil, displayName: nil,
                                dependsOn: nil, sectionID: sectionID)
                        ]),
                    mcpContext(app))
            }
            func sections() async throws -> [String: String?] {
                let reloaded = try #require(try await APITestSetup.find(assignment.testSetupID, on: app.db))
                let items = await buildSuitePayload(fromManifest: reloaded.manifest).items
                var byScript: [String: String?] = [:]
                for item in items {
                    if let script = item.script?.script { byScript[script] = item.sectionID }
                }
                return byScript
            }

            try await edit("test_b.sh", sectionID: "s1")
            #expect(try await sections() == ["test_a.sh": "s1", "test_b.sh": "s1"])

            try await edit("test_a.sh", sectionID: "")
            #expect(try await sections() == ["test_a.sh": nil, "test_b.sh": "s1"])
        }
    }

    @Test func setsPerTestTimeLimitOverride() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            _ = try await UpdateSuiteTool().execute(
                UpdateSuiteTool.Input(
                    assignmentPublicID: assignment.publicID,
                    edits: [UpdateSuiteTool.ScriptEdit(script: "test_a.sh", timeLimitSeconds: 30)]),
                mcpContext(app))
            let reloaded = try #require(try await APITestSetup.find(assignment.testSetupID, on: app.db))
            let items = await buildSuitePayload(fromManifest: reloaded.manifest).items
            let a = try #require(items.first { $0.script?.script == "test_a.sh" })
            #expect(a.script?.timeLimitSeconds == 30)
            // The untouched script keeps no override (inherits the default).
            let b = try #require(items.first { $0.script?.script == "test_b.sh" })
            #expect(b.script?.timeLimitSeconds == nil)
        }
    }

    @Test func clearsPerTestTimeLimitWithZero() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            // Set, then clear with 0.
            _ = try await UpdateSuiteTool().execute(
                UpdateSuiteTool.Input(
                    assignmentPublicID: assignment.publicID,
                    edits: [UpdateSuiteTool.ScriptEdit(script: "test_a.sh", timeLimitSeconds: 30)]),
                mcpContext(app))
            _ = try await UpdateSuiteTool().execute(
                UpdateSuiteTool.Input(
                    assignmentPublicID: assignment.publicID,
                    edits: [UpdateSuiteTool.ScriptEdit(script: "test_a.sh", timeLimitSeconds: 0)]),
                mcpContext(app))
            let reloaded = try #require(try await APITestSetup.find(assignment.testSetupID, on: app.db))
            let items = await buildSuitePayload(fromManifest: reloaded.manifest).items
            let a = try #require(items.first { $0.script?.script == "test_a.sh" })
            #expect(a.script?.timeLimitSeconds == nil)
        }
    }

    @Test func rejectsOutOfRangePerTestTimeLimit() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            await #expect(throws: MCPToolError.self) {
                _ = try await UpdateSuiteTool().execute(
                    UpdateSuiteTool.Input(
                        assignmentPublicID: assignment.publicID,
                        edits: [UpdateSuiteTool.ScriptEdit(script: "test_a.sh", timeLimitSeconds: 1000)]),
                    mcpContext(app))
            }
        }
    }

    @Test func closesOpenAssignmentOnEdit() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)  // makeTestAssignment defaults isOpen: true
            #expect(assignment.isOpen)
            let output = try await UpdateSuiteTool().execute(
                UpdateSuiteTool.Input(
                    assignmentPublicID: assignment.publicID,
                    edits: [
                        UpdateSuiteTool.ScriptEdit(
                            script: "test_a.sh", tier: "secret", points: nil, displayName: nil,
                            dependsOn: nil, sectionID: nil)
                    ]),
                mcpContext(app))
            #expect(output.assignmentClosed)
            let reloaded = try #require(try await APIAssignment.find(assignment.id, on: app.db))
            #expect(!reloaded.isOpen)
        }
    }

    @Test func leavesClosedAssignmentClosed() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            assignment.visibility = .closed
            try await assignment.save(on: app.db)
            let output = try await UpdateSuiteTool().execute(
                UpdateSuiteTool.Input(
                    assignmentPublicID: assignment.publicID,
                    edits: [
                        UpdateSuiteTool.ScriptEdit(
                            script: "test_a.sh", tier: "secret", points: nil, displayName: nil,
                            dependsOn: nil, sectionID: nil)
                    ]),
                mcpContext(app))
            #expect(!output.assignmentClosed)
            let reloaded = try #require(try await APIAssignment.find(assignment.id, on: app.db))
            #expect(!reloaded.isOpen)
        }
    }

    @Test func unknownScriptThrows() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            await #expect(throws: MCPToolError.self) {
                _ = try await UpdateSuiteTool().execute(
                    UpdateSuiteTool.Input(
                        assignmentPublicID: assignment.publicID,
                        edits: [
                            UpdateSuiteTool.ScriptEdit(
                                script: "nope.sh", tier: "secret", points: nil, displayName: nil,
                                dependsOn: nil, sectionID: nil)
                        ]),
                    mcpContext(app))
            }
        }
    }

    @Test func invalidTierThrows() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            await #expect(throws: MCPToolError.self) {
                _ = try await UpdateSuiteTool().execute(
                    UpdateSuiteTool.Input(
                        assignmentPublicID: assignment.publicID,
                        edits: [
                            UpdateSuiteTool.ScriptEdit(
                                script: "test_a.sh", tier: "bogus", points: nil, displayName: nil,
                                dependsOn: nil, sectionID: nil)
                        ]),
                    mcpContext(app))
            }
        }
    }

    @Test func emptyEditsThrows() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            await #expect(throws: MCPToolError.self) {
                _ = try await UpdateSuiteTool().execute(
                    UpdateSuiteTool.Input(assignmentPublicID: assignment.publicID, edits: []),
                    mcpContext(app))
            }
        }
    }

    @Test func setsAndRevertsFailureDetail() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            _ = try await UpdateSuiteTool().execute(
                UpdateSuiteTool.Input(
                    assignmentPublicID: assignment.publicID,
                    edits: [UpdateSuiteTool.ScriptEdit(script: "test_a.sh", failureDetail: "verdictOnly")]),
                mcpContext(app))
            var reloaded = try #require(try await APITestSetup.find(assignment.testSetupID, on: app.db))
            var items = await buildSuitePayload(fromManifest: reloaded.manifest).items
            #expect(items.first { $0.script?.script == "test_a.sh" }?.script?.failureDetail == "verdictOnly")
            #expect(items.first { $0.script?.script == "test_b.sh" }?.script?.failureDetail == nil)

            _ = try await UpdateSuiteTool().execute(
                UpdateSuiteTool.Input(
                    assignmentPublicID: assignment.publicID,
                    edits: [UpdateSuiteTool.ScriptEdit(script: "test_a.sh", failureDetail: "")]),
                mcpContext(app))
            reloaded = try #require(try await APITestSetup.find(assignment.testSetupID, on: app.db))
            items = await buildSuitePayload(fromManifest: reloaded.manifest).items
            #expect(items.first { $0.script?.script == "test_a.sh" }?.script?.failureDetail == nil)
        }
    }
}
