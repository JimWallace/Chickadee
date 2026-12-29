// Tests for GetSupportFilesTool: it lists/reads only the setup zip's support
// files (never graded scripts or the canonical notebooks), caps reads at
// maxBytes on a UTF-8 boundary, and rejects non-text files. Backed by a real
// test database.

import Core
import Fluent
import Foundation
import Testing
import Vapor

@testable import APIServer

@Suite struct GetSupportFilesToolTests {
    private let manifest = """
        {"schemaVersion":1,"testSuites":[\
        {"tier":"public","script":"test_a.sh","points":1}\
        ],"timeLimitSeconds":10}
        """

    /// Course + enrolled instructor + setup whose zip holds one graded script,
    /// both canonical notebooks, and two support files (one nested).
    private func fixture(on app: Application) async throws -> APIAssignment {
        let assignment = try await seedMCPAssignment(
            on: app, setupID: "setup_sf", manifest: manifest)
        try await writeZipFixture(
            at: app.testSetupsDirectory + "setup_sf.zip",
            entries: [
                ("test_a.sh", "exit 0\n"),
                ("assignment.ipynb", "{}"),
                ("solution.ipynb", "{}"),
                ("cases.csv", "caseid,age\n1,20\n2,30\n"),
                ("data/extra.txt", "nested support file\n"),
            ])
        return assignment
    }

    private func run(
        _ app: Application, publicID: String, filename: String? = nil, maxBytes: Int? = nil
    ) async throws -> GetSupportFilesTool.Output {
        try await GetSupportFilesTool().execute(
            GetSupportFilesTool.Input(
                assignmentPublicID: publicID, filename: filename, maxBytes: maxBytes),
            mcpContext(app))
    }

    // MARK: - List mode

    @Test func listsOnlySupportFiles() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)

            let output = try await run(app, publicID: assignment.publicID)
            let files = try #require(output.files)
            let names = files.map(\.filename)
            #expect(names == ["cases.csv", "data/extra.txt"])  // sorted; scripts + notebooks excluded
            let csv = try #require(files.first { $0.filename == "cases.csv" })
            #expect(csv.sizeBytes == "caseid,age\n1,20\n2,30\n".utf8.count)
            #expect(output.content == nil)
        }
    }

    // MARK: - Read mode

    @Test func readsSupportFileContent() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)

            let output = try await run(app, publicID: assignment.publicID, filename: "cases.csv")
            #expect(output.content == "caseid,age\n1,20\n2,30\n")
            #expect(output.truncated == false)
            #expect(output.sizeBytes == "caseid,age\n1,20\n2,30\n".utf8.count)
            #expect(output.files == nil)
        }
    }

    @Test func readsNestedSupportFile() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)

            let output = try await run(
                app, publicID: assignment.publicID, filename: "data/extra.txt")
            #expect(output.content == "nested support file\n")
        }
    }

    @Test func capsContentAtMaxBytesOnUTF8Boundary() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            // "é" is 2 bytes in UTF-8; a 5-byte cap lands mid-character and
            // must back off to the previous boundary ("abcd", 4 bytes).
            try await writeZipFixture(
                at: app.testSetupsDirectory + "setup_sf.zip",
                entries: [("test_a.sh", "exit 0\n"), ("note.txt", "abcdé and more")])

            let output = try await run(
                app, publicID: assignment.publicID, filename: "note.txt", maxBytes: 5)
            #expect(output.content == "abcd")
            #expect(output.truncated == true)
            #expect(output.sizeBytes == "abcdé and more".utf8.count)
        }
    }

    /// A binary support file is listed, but it is not read: the tool refuses
    /// it as not text instead of returning garbled content.
    @Test func refusesToReadABinarySupportFile() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            try await writeZipFixture(
                at: app.testSetupsDirectory + "setup_sf.zip",
                dataEntries: [
                    ("test_a.sh", Data("exit 0\n".utf8)),
                    ("logo.png", Data([0x89, 0x50, 0x4E, 0x47, 0xFF, 0xFE, 0x00, 0xC3])),
                ])

            let listed = try #require(try await run(app, publicID: assignment.publicID).files)
            #expect(listed.map(\.filename) == ["logo.png"])

            let error = await #expect(throws: MCPToolError.self) {
                _ = try await run(app, publicID: assignment.publicID, filename: "logo.png")
            }
            guard case .invalidArguments(let detail) = error else {
                Issue.record("Expected invalidArguments, got \(String(describing: error)).")
                return
            }
            #expect(detail.contains("\"logo.png\" is not UTF-8 text"), "\(detail)")
        }
    }

    // MARK: - Boundaries

    @Test func redirectsGradedScriptToGetSuite() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            await #expect(throws: MCPToolError.self) {
                _ = try await run(app, publicID: assignment.publicID, filename: "test_a.sh")
            }
        }
    }

    @Test func redirectsNotebookToDedicatedTool() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            await #expect(throws: MCPToolError.self) {
                _ = try await run(
                    app, publicID: assignment.publicID, filename: "solution.ipynb")
            }
        }
    }

    @Test func unknownFilenameThrows() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            await #expect(throws: MCPToolError.self) {
                _ = try await run(app, publicID: assignment.publicID, filename: "missing.csv")
            }
            // A traversal-shaped name is just "not in the entry list".
            await #expect(throws: MCPToolError.self) {
                _ = try await run(
                    app, publicID: assignment.publicID, filename: "../../etc/passwd")
            }
        }
    }
}
