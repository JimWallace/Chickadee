import Foundation
import Testing

@testable import APIServer

@Suite(.timeLimit(.minutes(1))) final class ZipEntryListCacheTests {

    private let tempDir: URL

    init() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zip-entry-list-cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDir)
    }

    /// Builds (or rebuilds) `name`.zip from the given entries and returns its path.
    private func writeZip(name: String, entries: [String: String]) async throws -> String {
        let zipPath = tempDir.appendingPathComponent("\(name).zip").path
        try await writeZipFixture(at: zipPath, entries: entries.map { ($0.key, $0.value) })
        return zipPath
    }

    @Test func entriesListsZipContentsAndCaches() async throws {
        let cache = ZipEntryListCache()
        let zipPath = try await writeZip(
            name: "entries",
            entries: ["assignment.ipynb": "{}", "helper.py": "x = 1", "test_a.sh": "exit 0"]
        )
        let first = await cache.entries(zipPath: zipPath)
        #expect(Set(first) == ["assignment.ipynb", "helper.py", "test_a.sh"])
        // Second lookup is served from cache and must agree.
        #expect(await cache.entries(zipPath: zipPath) == first)
    }

    @Test func missingZipReturnsEmptyEntries() async throws {
        let cache = ZipEntryListCache()
        let zipPath = tempDir.appendingPathComponent("does-not-exist.zip").path
        #expect(await cache.entries(zipPath: zipPath).isEmpty)
    }

    @Test func zipWithNotebookReportsTrue() async throws {
        let cache = ZipEntryListCache()
        let zipPath = try await writeZip(
            name: "with-notebook",
            entries: ["assignment.ipynb": "{}", "test_a.sh": "exit 0"]
        )
        #expect(await cache.zipContainsNotebook(zipPath: zipPath))
        // Second lookup is served from cache and must agree.
        #expect(await cache.zipContainsNotebook(zipPath: zipPath))
    }

    @Test func zipWithoutNotebookReportsFalse() async throws {
        let cache = ZipEntryListCache()
        let zipPath = try await writeZip(name: "no-notebook", entries: ["test_a.sh": "exit 0"])
        #expect(await cache.zipContainsNotebook(zipPath: zipPath) == false)
    }

    @Test func missingZipReportsFalse() async throws {
        let cache = ZipEntryListCache()
        let zipPath = tempDir.appendingPathComponent("does-not-exist.zip").path
        #expect(await cache.zipContainsNotebook(zipPath: zipPath) == false)
    }

    @Test func rewritingZipInvalidatesCachedEntries() async throws {
        let cache = ZipEntryListCache()
        let zipPath = try await writeZip(
            name: "mutating",
            entries: ["assignment.ipynb": "{}", "test_a.sh": "exit 0"]
        )
        #expect(await cache.zipContainsNotebook(zipPath: zipPath))

        // Rebuild the same zip path without a notebook — the mtime/size key
        // changes, so the cached list (and the derived `true`) must not be
        // returned.
        let replacement = try await writeZip(name: "mutating-replacement", entries: ["test_a.sh": "exit 0"])
        try FileManager.default.removeItem(atPath: zipPath)
        try FileManager.default.copyItem(atPath: replacement, toPath: zipPath)
        #expect(await cache.entries(zipPath: zipPath) == ["test_a.sh"])
        #expect(await cache.zipContainsNotebook(zipPath: zipPath) == false)
    }

    /// Sets the zip's modification date to a whole second, so a later
    /// rewrite can be given the same date or a different one exactly.
    private func setModified(_ zipPath: String, _ seconds: TimeInterval) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: seconds)], ofItemAtPath: zipPath)
    }

    private func size(_ zipPath: String) throws -> UInt64 {
        try #require(try FileManager.default.attributesOfItem(atPath: zipPath)[.size] as? UInt64)
    }

    /// Replaces the bytes at `zipPath` with a zip of one other entry name of
    /// the same length, so the size part of the key stays equal.
    private func replaceWithSameSizeZip(_ zipPath: String, name: String) async throws {
        let before = try size(zipPath)
        let replacement = try await writeZip(name: name, entries: ["b.txt": "same"])
        try FileManager.default.removeItem(atPath: zipPath)
        try FileManager.default.copyItem(atPath: replacement, toPath: zipPath)
        #expect(try size(zipPath) == before)
    }

    /// A rewrite that keeps the size but moves the mtime is a miss. A batch
    /// 11 mutation run left `cached.zipModified == zipModified` to `!=`
    /// alive: the cache then served the old list for exactly this rewrite
    /// (and never hit for an unchanged zip), because the only rewrite test
    /// also changed the size.
    @Test func aSameSizeRewriteWithANewMtimeIsAMiss() async throws {
        let cache = ZipEntryListCache()
        let zipPath = try await writeZip(name: "same-size", entries: ["a.txt": "same"])
        try setModified(zipPath, 1_700_000_000)
        #expect(await cache.entries(zipPath: zipPath) == ["a.txt"])

        try await replaceWithSameSizeZip(zipPath, name: "same-size-replacement")
        try setModified(zipPath, 1_700_000_060)
        #expect(await cache.entries(zipPath: zipPath) == ["b.txt"])
    }

    /// The cache keeps one list per zip path: listing a second zip does not
    /// drop the first. The test sees a hit as the old list for a zip whose
    /// mtime and size are unchanged (the key is only mtime and size, so the
    /// cache cannot see this rewrite, by design). A batch 11 mutation run
    /// left the `cache.count >= Self.maxEntries` safety valve flipped to `<=`
    /// alive: it then emptied the cache on every insert, so every visit
    /// spawned `unzip` again and nothing failed.
    @Test func listingAnotherZipKeepsTheFirstZipsEntry() async throws {
        let cache = ZipEntryListCache()
        let first = try await writeZip(name: "first", entries: ["a.txt": "same"])
        try setModified(first, 1_700_000_000)
        let second = try await writeZip(name: "second", entries: ["c.txt": "x"])
        #expect(await cache.entries(zipPath: first) == ["a.txt"])
        #expect(await cache.entries(zipPath: second) == ["c.txt"])

        try await replaceWithSameSizeZip(first, name: "first-replacement")
        try setModified(first, 1_700_000_000)
        #expect(await cache.entries(zipPath: first) == ["a.txt"])
    }
}
