// Tests/APITests/Notebooks/NotebookBytesCacheMissTests.swift
//
// `NotebookBytesCache` remembers a setup whose zip holds no notebook, so the
// result-ingest path stops listing the zip on every result, and it keeps the
// contribution-slot count beside the bytes. A remembered miss must still give
// way to a zip that gains a notebook and to a different starter name, and it
// must throw the same error as an unremembered one.

import Foundation
import Testing

@testable import APIServer

@Suite(.timeLimit(.minutes(2))) final class NotebookBytesCacheMissTests {

    private let tempDir: URL

    init() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nbcache-miss-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func writeZip(name: String, entries: [String: String]) async throws -> String {
        let zipPath = tempDir.appendingPathComponent("\(name).zip").path
        try await writeZipFixture(at: zipPath, entries: entries.map { ($0.key, $0.value) })
        return zipPath
    }

    private func zipSource(_ zipPath: String, starter: String? = nil) -> NotebookSourceRef {
        NotebookSourceRef(notebookPath: nil, zipPath: zipPath, starterNotebook: starter, setupID: "setup_miss")
    }

    /// The setup ID the lookup threw, or nil when it did not throw.
    private func thrownSetupID(_ cache: NotebookBytesCache, _ source: NotebookSourceRef) async -> String? {
        do {
            _ = try await cache.notebookData(for: source)
            return nil
        } catch {
            switch error {
            case .notFound(let setupID): return setupID
            }
        }
    }

    private static let notebookJSON = """
        {"cells":[{"cell_type":"code","source":["x = 1"],"metadata":{"chickadee_slot":"1"},"outputs":[],\
        "execution_count":null},{"cell_type":"code","source":["y = 2"],"metadata":{"chickadee_slot":"2"},\
        "outputs":[],"execution_count":null}],"metadata":{},"nbformat":4,"nbformat_minor":5}
        """

    @Test func aZipWithNoNotebookThrowsTheSameErrorEveryTime() async throws {
        let zipPath = try await writeZip(name: "no-notebook", entries: ["test_a.sh": "exit 0"])
        let cache = NotebookBytesCache()
        #expect(await thrownSetupID(cache, zipSource(zipPath)) == "setup_miss")
        #expect(await thrownSetupID(cache, zipSource(zipPath)) == "setup_miss")
        #expect(await cache.declaredContributionSlotCount(for: zipSource(zipPath)) == 0)
    }

    @Test func aZipThatGainsANotebookIsRead() async throws {
        let zipPath = try await writeZip(name: "gains", entries: ["test_a.sh": "exit 0"])
        let cache = NotebookBytesCache()
        #expect(await thrownSetupID(cache, zipSource(zipPath)) == "setup_miss")

        try await updateScriptInZip(zipPath: zipPath, filename: "assignment.ipynb", content: Self.notebookJSON)
        let data = try await cache.notebookData(for: zipSource(zipPath))
        #expect(String(data: data, encoding: .utf8)?.contains("x = 1") == true)
    }

    @Test func aRememberedMissDoesNotHideAnotherStarterName() async throws {
        let zipPath = try await writeZip(name: "starter-name", entries: ["starter.json": Self.notebookJSON])
        let cache = NotebookBytesCache()
        #expect(await thrownSetupID(cache, zipSource(zipPath)) == "setup_miss")

        let named = zipSource(zipPath, starter: "starter.json")
        #expect(await thrownSetupID(cache, named) == nil)
    }

    /// A whole second, so the file system stores it without rounding and a
    /// later stat reads back the same `Date`.
    private static let fixedMtime = Date(timeIntervalSince1970: 1_700_000_000)

    private func pinModificationDate(_ path: String) throws {
        try FileManager.default.setAttributes([.modificationDate: Self.fixedMtime], ofItemAtPath: path)
    }

    // The validators compare the mtime AND the size. A mutation that joined the
    // two with `||` let a file with the old mtime and a new size match, so the
    // cache served the old answer. A rewrite inside one second of the last one
    // can keep the mtime on a coarse file system, so the size must count alone.
    @Test func aRememberedMissGivesWayToANewSizeWithTheSameMtime() async throws {
        let zipPath = try await writeZip(name: "same-mtime-miss", entries: ["test_a.sh": "exit 0"])
        let cache = NotebookBytesCache()
        try pinModificationDate(zipPath)
        #expect(await thrownSetupID(cache, zipSource(zipPath)) == "setup_miss")

        try await updateScriptInZip(zipPath: zipPath, filename: "assignment.ipynb", content: Self.notebookJSON)
        try pinModificationDate(zipPath)
        #expect(await thrownSetupID(cache, zipSource(zipPath)) == nil)
    }

    @Test func aCachedNotebookGivesWayToANewSizeWithTheSameMtime() async throws {
        let zipPath = try await writeZip(name: "same-mtime-hit", entries: ["assignment.ipynb": Self.notebookJSON])
        let cache = NotebookBytesCache()
        try pinModificationDate(zipPath)
        _ = try await cache.notebookData(for: zipSource(zipPath))

        let edited = Self.notebookJSON.replacingOccurrences(of: "y = 2", with: "y = 2 + 40")
        try await updateScriptInZip(zipPath: zipPath, filename: "assignment.ipynb", content: edited)
        try pinModificationDate(zipPath)
        let data = try await cache.notebookData(for: zipSource(zipPath))
        #expect(String(data: data, encoding: .utf8)?.contains("y = 2 + 40") == true)
    }

    // `resolveNotebook` tells a zip that holds no notebook (`.absent`, which the
    // cache remembers) from a zip it could not read (`.unavailable`, which it
    // does not). The `||` to `&&` mutation made every miss absent, and the
    // swapped ternary made every miss unavailable.
    @Test func aZipWithNoNotebookIsAbsentAndAMissingZipIsUnavailable() async throws {
        let zipPath = try await writeZip(name: "absent", entries: ["test_a.sh": "exit 0"])
        let absent = await resolveNotebook(from: zipSource(zipPath))
        #expect({ if case .absent = absent { true } else { false } }())

        let missing = tempDir.appendingPathComponent("no-such.zip").path
        let unavailable = await resolveNotebook(from: zipSource(missing))
        #expect({ if case .unavailable = unavailable { true } else { false } }())
    }

    // `extractNotebookFromZip` takes `assignment.ipynb` in any folder first,
    // then the first `.ipynb` entry. Mutations that inverted either name test
    // took another entry, and no test called the function.
    @Test func extractingANotebookPrefersAssignmentThenAnyNotebook() async throws {
        let preferred = tempDir.appendingPathComponent("preferred.zip").path
        try await writeZipFixture(
            at: preferred,
            entries: [("notes.ipynb", "{\"other\":1}"), ("sub/assignment.ipynb", Self.notebookJSON)])
        let chosen = try #require(await extractNotebookFromZip(zipPath: preferred))
        #expect(String(data: chosen, encoding: .utf8)?.contains("x = 1") == true)

        let fallback = tempDir.appendingPathComponent("fallback.zip").path
        try await writeZipFixture(
            at: fallback, entries: [("README.md", "read me"), ("work.ipynb", Self.notebookJSON)])
        let fallbackData = try #require(await extractNotebookFromZip(zipPath: fallback))
        #expect(String(data: fallbackData, encoding: .utf8)?.contains("x = 1") == true)
    }

    @Test func theSlotCountMatchesTheNotebookAndIsKept() async throws {
        let zipPath = try await writeZip(name: "slots", entries: ["assignment.ipynb": Self.notebookJSON])
        let cache = NotebookBytesCache()
        let data = try await cache.notebookData(for: zipSource(zipPath))
        let expected = NotebookContributionSlots.declaredSlotCount(inInstructorNotebook: data)
        #expect(expected == 2)
        #expect(await cache.declaredContributionSlotCount(for: zipSource(zipPath)) == expected)
        #expect(await cache.declaredContributionSlotCount(for: zipSource(zipPath)) == expected)
    }
}
