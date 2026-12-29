// Tests that MCP `delete_support_file` and the web delete refuse the same
// files, because both now call `deleteFileFromSetup` (#2771). Before, the MCP
// path ran the steps by hand and skipped the `manifestDependents` check, so an
// agent could delete a support file that a suite entry still named in its
// `dependsOn`.
//
// The `service...` tests call `deleteFileFromSetup` directly: each refusal, the
// removal of a suite entry and the cleared-mark result.

import Core
import Fluent
import Foundation
import Testing
import Vapor

@testable import APIServer

@Suite(.timeLimit(.minutes(5))) struct DeleteSupportFileDependentsTests {
    /// One public test that depends on the support file `helpers.py`.
    private let dependentManifest = #"""
        {"schemaVersion":1,"testSuites":[{"tier":"public","script":"tests.py",\#
        "dependsOn":["helpers.py"]}],"timeLimitSeconds":10}
        """#

    private func fixture(
        on app: Application, manifest: String? = nil, extraFiles: [String] = []
    ) async throws -> APIAssignment {
        let assignment = try await seedMCPAssignment(
            on: app, setupID: "setup_dep", manifest: manifest ?? dependentManifest)
        let zipPath = app.testSetupsDirectory + "setup_dep.zip"
        try await pfWriteEmptyZip(at: zipPath)
        try await updateScriptInZip(zipPath: zipPath, filename: "helpers.py", content: "X = 1\n")
        try await updateScriptInZip(zipPath: zipPath, filename: "tests.py", content: "print('ok')\n")
        for name in extraFiles {
            try await updateScriptInZip(zipPath: zipPath, filename: name, content: "x\n")
        }
        return assignment
    }

    private func reloadedManifest(_ app: Application) async throws -> TestProperties {
        let setup = try #require(try await APITestSetup.find("setup_dep", on: app.db))
        return try #require(setup.decodedManifest())
    }

    private func entries(_ app: Application) async -> [String] {
        await listZipEntries(zipPath: app.testSetupsDirectory + "setup_dep.zip")
    }

    @Test func mcpRefusesASupportFileThatATestDependsOn() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)

            let error = await #expect(throws: MCPToolError.self) {
                try await DeleteSupportFileTool().execute(
                    DeleteSupportFileTool.Input(
                        assignmentPublicID: assignment.publicID, filename: "helpers.py"),
                    mcpContext(app))
            }
            guard case .invalidArguments(let detail) = error else {
                Issue.record("Expected invalidArguments, got \(String(describing: error)).")
                return
            }
            #expect(detail.contains("tests.py"), "the refusal names the dependent test")
            await #expect(entries(app).contains("helpers.py"), "the file must survive")

            let setup = try #require(try await APITestSetup.find("setup_dep", on: app.db))
            let props = try #require(setup.decodedManifest())
            #expect(props.testSuites.first?.dependsOn == ["helpers.py"], "the manifest is unchanged")
        }
    }

    @Test func webRefusesTheSameFile() async throws {
        try await withTestApp { app in
            _ = try await fixture(on: app)
            let setup = try #require(try await APITestSetup.find("setup_dep", on: app.db))

            await #expect(throws: AppError.self) {
                try await deleteScriptFromSetup(setup: setup, filename: "helpers.py", on: app.db)
            }
            await #expect(entries(app).contains("helpers.py"), "the file must survive")
        }
    }

    @Test func serviceReportsTheDependents() async throws {
        try await withTestApp { app in
            _ = try await fixture(on: app)
            let setup = try #require(try await APITestSetup.find("setup_dep", on: app.db))

            await #expect(throws: SetupFileDeletionError.hasDependents(file: "helpers.py", dependents: ["tests.py"])) {
                try await deleteFileFromSetup(setup: setup, filename: "helpers.py", on: app.db)
            }
        }
    }

    @Test func serviceRefusesAFileThatIsNotInTheSetup() async throws {
        try await withTestApp { app in
            _ = try await fixture(on: app)
            let setup = try #require(try await APITestSetup.find("setup_dep", on: app.db))

            await #expect(throws: SetupFileDeletionError.notInSetup("missing.py")) {
                try await deleteFileFromSetup(setup: setup, filename: "missing.py", on: app.db)
            }
            let names = await entries(app)
            #expect(names.contains("helpers.py") && names.contains("tests.py"), "the zip is unchanged")
        }
    }

    @Test func serviceRefusesAFileThatAPatternFamilyGenerates() async throws {
        try await withTestApp { app in
            let manifest = #"""
                {"schemaVersion":1,"testSuites":[\#
                {"tier":"public","script":"publictest_bmi_01.py","generatedBy":"bmi"}],"timeLimitSeconds":10}
                """#
            _ = try await fixture(on: app, manifest: manifest, extraFiles: ["publictest_bmi_01.py"])
            let setup = try #require(try await APITestSetup.find("setup_dep", on: app.db))

            await #expect(
                throws: SetupFileDeletionError.generatedByFamily(file: "publictest_bmi_01.py", familyID: "bmi")
            ) {
                try await deleteFileFromSetup(setup: setup, filename: "publictest_bmi_01.py", on: app.db)
            }
            await #expect(entries(app).contains("publictest_bmi_01.py"), "the generated file must survive")
            #expect(try await reloadedManifest(app).testSuites.map(\.script) == ["publictest_bmi_01.py"])
        }
    }

    @Test func serviceRefusesAFileAttachedFromTheCourseLibrary() async throws {
        try await withTestApp { app in
            let manifest = #"""
                {"schemaVersion":1,"testSuites":[],"timeLimitSeconds":10,\#
                "datasets":[{"file":"cases.csv","kind":"rowSample",\#
                "source":{"slug":"cases","version":1},"transforms":[]}]}
                """#
            _ = try await fixture(on: app, manifest: manifest, extraFiles: ["cases.csv"])
            let setup = try #require(try await APITestSetup.find("setup_dep", on: app.db))

            let reason =
                "'cases.csv' is attached from the course library dataset 'cases' (version 1). "
                + "Detach it, or update it to another version, instead."
            await #expect(throws: SetupFileDeletionError.libraryAttached(reason)) {
                try await deleteFileFromSetup(setup: setup, filename: "cases.csv", on: app.db)
            }
            await #expect(entries(app).contains("cases.csv"), "the attached file must survive")
            #expect(try await reloadedManifest(app).datasets.map(\.file) == ["cases.csv"], "the mark is kept")
        }
    }

    /// A graded test that nothing depends on leaves the zip and the manifest
    /// together, and clears no mark.
    @Test func serviceRemovesTheSuiteEntryOfADeletedTest() async throws {
        try await withTestApp { app in
            _ = try await fixture(on: app)
            let setup = try #require(try await APITestSetup.find("setup_dep", on: app.db))

            let cleared = try await deleteFileFromSetup(setup: setup, filename: "tests.py", on: app.db)

            #expect(!cleared, "no grader-only or dataset mark named the file")
            let names = await entries(app)
            #expect(!names.contains("tests.py"), "the test leaves the zip")
            #expect(names.contains("helpers.py"), "the support file stays")
            #expect(try await reloadedManifest(app).testSuites.isEmpty, "the suite entry is removed")
        }
    }

    /// A support file marked grader-only loses the mark with the file, and
    /// the service reports that it cleared a mark.
    @Test func serviceClearsAndReportsAGraderOnlyMark() async throws {
        try await withTestApp { app in
            let manifest = #"""
                {"schemaVersion":1,"testSuites":[{"tier":"public","script":"tests.py"}],\#
                "timeLimitSeconds":10,"graderOnlyFiles":["answers.R"]}
                """#
            _ = try await fixture(on: app, manifest: manifest, extraFiles: ["answers.R"])
            let setup = try #require(try await APITestSetup.find("setup_dep", on: app.db))

            let cleared = try await deleteFileFromSetup(setup: setup, filename: "answers.R", on: app.db)

            #expect(cleared, "the grader-only mark was cleared")
            await #expect(!entries(app).contains("answers.R"))
            let props = try await reloadedManifest(app)
            #expect(props.graderOnlyFiles.isEmpty, "the mark is gone")
            #expect(props.testSuites.map(\.script) == ["tests.py"], "the suite is unchanged")
        }
    }
}
