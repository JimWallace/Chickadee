// Tests for the test-suite section MCP tools — create_suite_section / rename_suite_section
// / delete_suite_section (lightweight manifest mutations) and move_suite_item (which
// reorders the suite through the validated applySuiteEdit path). Backed by a
// real test database + on-disk setup zip, mirroring UpdateSuiteToolTests.

import Core
import Fluent
import Foundation
import Testing
import Vapor

@testable import APIServer

@Suite struct SuiteSectionToolsTests {
    private let manifest = """
        {"schemaVersion":1,"language":"python","languageDeclared":true,"testSuites":[\
        {"tier":"public","script":"test_a.sh","points":1},\
        {"tier":"public","script":"test_b.sh","points":1}\
        ],"timeLimitSeconds":10}
        """

    /// Course + enrolled instructor + setup (with a real zip holding the two
    /// scripts so applySuiteEdit can rebuild it) + assignment.
    private func fixture(on app: Application) async throws -> APIAssignment {
        let assignment = try await seedMCPAssignment(
            on: app, setupID: "setup_ss", manifest: manifest)
        try await writeZipFixture(
            at: app.testSetupsDirectory + "setup_ss.zip",
            entries: [(".placeholder", "x"), ("test_a.sh", "exit 0\n"), ("test_b.sh", "exit 0\n")])
        return assignment
    }

    private func sections(
        of assignment: APIAssignment, on app: Application
    ) async throws
        -> [TestSuiteSectionDTO]
    {
        let reloaded = try #require(try await APITestSetup.find(assignment.testSetupID, on: app.db))
        return await buildSuitePayload(fromManifest: reloaded.manifest).sections
    }

    private func items(of assignment: APIAssignment, on app: Application) async throws -> [SuiteItemDTO] {
        let reloaded = try #require(try await APITestSetup.find(assignment.testSetupID, on: app.db))
        return await buildSuitePayload(fromManifest: reloaded.manifest).items
    }

    // MARK: - create / rename / delete

    @Test func createSectionAddsNamedSection() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            let out = try await CreateSuiteSectionTool().execute(
                .init(assignmentPublicID: assignment.publicID, name: "Question 1"), mcpContext(app))
            #expect(!out.sectionID.isEmpty)
            #expect(out.name == "Question 1")

            let secs = try await sections(of: assignment, on: app)
            #expect(secs.contains { $0.id == out.sectionID && $0.name == "Question 1" })
            // Creating a section does not close the assignment (display-only).
            let reloaded = try #require(try await APIAssignment.find(assignment.id, on: app.db))
            #expect(reloaded.isOpen)
        }
    }

    @Test func createSectionRejectsEmptyName() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            await #expect(throws: MCPToolError.self) {
                _ = try await CreateSuiteSectionTool().execute(
                    .init(assignmentPublicID: assignment.publicID, name: "   "), mcpContext(app))
            }
        }
    }

    @Test func renameSectionChangesName() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            let created = try await CreateSuiteSectionTool().execute(
                .init(assignmentPublicID: assignment.publicID, name: "Old"), mcpContext(app))
            _ = try await RenameSuiteSectionTool().execute(
                .init(assignmentPublicID: assignment.publicID, sectionID: created.sectionID, name: "New"),
                mcpContext(app))
            let secs = try await sections(of: assignment, on: app)
            #expect(secs.first { $0.id == created.sectionID }?.name == "New")
        }
    }

    @Test func renameUnknownSectionThrows() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            await #expect(throws: MCPToolError.self) {
                _ = try await RenameSuiteSectionTool().execute(
                    .init(assignmentPublicID: assignment.publicID, sectionID: "no-such-id", name: "X"),
                    mcpContext(app))
            }
        }
    }

    /// Rename refuses a blank name and an empty section id, and delete
    /// refuses an empty section id, each with its sentence. The section stays
    /// as it was.
    @Test func renameAndDeleteRefuseBlankArguments() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            let created = try await CreateSuiteSectionTool().execute(
                .init(assignmentPublicID: assignment.publicID, name: "Kept"), mcpContext(app))

            await #expect(throws: MCPToolError.invalidArguments(detail: "Section name must not be empty.")) {
                _ = try await RenameSuiteSectionTool().execute(
                    .init(assignmentPublicID: assignment.publicID, sectionID: created.sectionID, name: " \n"),
                    mcpContext(app))
            }
            await #expect(throws: MCPToolError.invalidArguments(detail: "sectionID must not be empty.")) {
                _ = try await RenameSuiteSectionTool().execute(
                    .init(assignmentPublicID: assignment.publicID, sectionID: "", name: "New"), mcpContext(app))
            }
            await #expect(throws: MCPToolError.invalidArguments(detail: "sectionID must not be empty.")) {
                _ = try await DeleteSuiteSectionTool().execute(
                    .init(assignmentPublicID: assignment.publicID, sectionID: ""), mcpContext(app))
            }

            let secs = try await sections(of: assignment, on: app)
            #expect(secs.contains { $0.id == created.sectionID && $0.name == "Kept" })
        }
    }

    @Test func deleteSectionUngroupsItsItems() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            let created = try await CreateSuiteSectionTool().execute(
                .init(assignmentPublicID: assignment.publicID, name: "Q1"), mcpContext(app))
            _ = try await MoveSuiteItemTool().execute(
                .init(
                    assignmentPublicID: assignment.publicID, script: "test_a.sh", familyID: nil,
                    check: nil, sectionID: created.sectionID), mcpContext(app))

            let out = try await DeleteSuiteSectionTool().execute(
                .init(assignmentPublicID: assignment.publicID, sectionID: created.sectionID), mcpContext(app))
            #expect(out.removed)
            #expect(out.ungroupedItemCount == 1)

            let secs = try await sections(of: assignment, on: app)
            #expect(!secs.contains { $0.id == created.sectionID })
            // The item survives, now ungrouped.
            let a = try #require(try await items(of: assignment, on: app).first { $0.script?.script == "test_a.sh" })
            #expect(a.sectionID == nil)
        }
    }

    @Test func deleteUnknownSectionIsIdempotentNoOp() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            let out = try await DeleteSuiteSectionTool().execute(
                .init(assignmentPublicID: assignment.publicID, sectionID: "no-such-id"), mcpContext(app))
            #expect(!out.removed)
            #expect(out.ungroupedItemCount == 0)
        }
    }

    // MARK: - move_suite_item

    @Test func moveScriptIntoSection() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            let created = try await CreateSuiteSectionTool().execute(
                .init(assignmentPublicID: assignment.publicID, name: "Q1"), mcpContext(app))
            let out = try await MoveSuiteItemTool().execute(
                .init(
                    assignmentPublicID: assignment.publicID, script: "test_b.sh", familyID: nil,
                    check: nil, sectionID: created.sectionID), mcpContext(app))
            #expect(out.kind == "script")
            #expect(out.item == "test_b.sh")
            #expect(out.sectionID == created.sectionID)

            let b = try #require(try await items(of: assignment, on: app).first { $0.script?.script == "test_b.sh" })
            #expect(b.sectionID == created.sectionID)
        }
    }

    @Test func moveToUnknownSectionThrows() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            await #expect(throws: MCPToolError.self) {
                _ = try await MoveSuiteItemTool().execute(
                    .init(
                        assignmentPublicID: assignment.publicID, script: "test_a.sh", familyID: nil,
                        check: nil, sectionID: "no-such-id"), mcpContext(app))
            }
        }
    }

    @Test func moveRequiresExactlyOneIdentifier() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            let created = try await CreateSuiteSectionTool().execute(
                .init(assignmentPublicID: assignment.publicID, name: "Q1"), mcpContext(app))
            // Zero identifiers.
            await #expect(throws: MCPToolError.self) {
                _ = try await MoveSuiteItemTool().execute(
                    .init(
                        assignmentPublicID: assignment.publicID, script: nil, familyID: nil,
                        check: nil, sectionID: created.sectionID), mcpContext(app))
            }
            // Two identifiers.
            await #expect(throws: MCPToolError.self) {
                _ = try await MoveSuiteItemTool().execute(
                    .init(
                        assignmentPublicID: assignment.publicID, script: "test_a.sh", familyID: "x",
                        check: nil, sectionID: created.sectionID), mcpContext(app))
            }
        }
    }

    @Test(arguments: [
        ("script", "No hand-written script named \"missing\" in the suite."),
        ("family", "No pattern family with id \"missing\" in the suite."),
        ("check", "No notebook check with id \"missing\" in the suite."),
    ])
    func moveOfAnItemNotInTheSuiteThrows(kind: String, detail: String) async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            await #expect(throws: MCPToolError.invalidArguments(detail: detail)) {
                _ = try await MoveSuiteItemTool().execute(
                    .init(
                        assignmentPublicID: assignment.publicID,
                        script: kind == "script" ? "missing" : nil,
                        familyID: kind == "family" ? "missing" : nil,
                        check: kind == "check" ? "missing" : nil, sectionID: ""),
                    mcpContext(app))
            }
        }
    }

    /// A move into the section that already holds the item changes nothing:
    /// the manifest stays the same and the assignment stays open.
    @Test func moveIntoTheCurrentSectionIsANoOp() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            assignment.visibility = .open
            try await assignment.save(on: app.db)
            let before = try #require(try await APITestSetup.find(assignment.testSetupID, on: app.db)).manifest

            // test_a.sh is ungrouped, so "" names its current section.
            let out = try await MoveSuiteItemTool().execute(
                .init(
                    assignmentPublicID: assignment.publicID, script: "test_a.sh", familyID: nil,
                    check: nil, sectionID: ""), mcpContext(app))
            #expect(out.kind == "script")
            #expect(out.item == "test_a.sh")
            #expect(out.sectionID.isEmpty)
            #expect(!out.assignmentClosed)

            let after = try #require(try await APITestSetup.find(assignment.testSetupID, on: app.db)).manifest
            #expect(after == before)
            let reloaded = try #require(try await APIAssignment.find(assignment.id, on: app.db))
            #expect(reloaded.isOpen)
        }
    }

    @Test func moveUngroupsWithEmptySection() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            let created = try await CreateSuiteSectionTool().execute(
                .init(assignmentPublicID: assignment.publicID, name: "Q1"), mcpContext(app))
            _ = try await MoveSuiteItemTool().execute(
                .init(
                    assignmentPublicID: assignment.publicID, script: "test_a.sh", familyID: nil,
                    check: nil, sectionID: created.sectionID), mcpContext(app))
            // Now ungroup it.
            let out = try await MoveSuiteItemTool().execute(
                .init(
                    assignmentPublicID: assignment.publicID, script: "test_a.sh", familyID: nil,
                    check: nil, sectionID: ""), mcpContext(app))
            #expect(out.sectionID.isEmpty)
            let a = try #require(try await items(of: assignment, on: app).first { $0.script?.script == "test_a.sh" })
            #expect(a.sectionID == nil)
        }
    }

    @Test func movePatternFamilyIntoSection() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            // Create a pattern family (update_suite cannot move these — this is
            // the gap move_suite_item fills). Decode the Input from JSON, the
            // same shape the dispatcher feeds the tool.
            let famJSON = """
                {"assignmentPublicID":"\(assignment.publicID)","id":"fam1","name":"fam1 cases",\
                "kind":"boundary_equality","function":"foo","paramNames":["x"],\
                "defaultTier":"public","defaultPoints":1,\
                "cases":[{"key":"01","label":"c1","args":[1],"expected":1}]}
                """
            let famInput = try JSONDecoder().decode(
                CreatePatternFamilyTool.Input.self, from: Data(famJSON.utf8))
            _ = try await CreatePatternFamilyTool().execute(famInput, mcpContext(app))
            let created = try await CreateSuiteSectionTool().execute(
                .init(assignmentPublicID: assignment.publicID, name: "Q2"), mcpContext(app))

            let out = try await MoveSuiteItemTool().execute(
                .init(
                    assignmentPublicID: assignment.publicID, script: nil, familyID: "fam1",
                    check: nil, sectionID: created.sectionID), mcpContext(app))
            #expect(out.kind == "family")
            #expect(out.item == "fam1")
            #expect(out.sectionID == created.sectionID)

            let fam = try #require(try await items(of: assignment, on: app).first { $0.family?.id == "fam1" })
            #expect(fam.sectionID == created.sectionID)
        }
    }

    /// move_suite_item only re-orders / re-tags an item; unlike the content-edit
    /// tools it must NOT re-grade existing submissions (the outcome is unchanged).
    @Test func moveDoesNotReGradeSubmissions() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            let student = try await makeTestUser(on: app, username: "stu", role: "student")
            try await makeTestSubmission(
                on: app, id: "sub_mv", setupID: assignment.testSetupID,
                userID: try student.requireID(), status: "complete")
            let created = try await CreateSuiteSectionTool().execute(
                .init(assignmentPublicID: assignment.publicID, name: "Q1"), mcpContext(app))

            _ = try await MoveSuiteItemTool().execute(
                .init(
                    assignmentPublicID: assignment.publicID, script: "test_a.sh", familyID: nil,
                    check: nil, sectionID: created.sectionID), mcpContext(app))

            let reloaded = try #require(try await APISubmission.find("sub_mv", on: app.db))
            #expect(reloaded.status == "complete")  // not flipped to pending
        }
    }
}
