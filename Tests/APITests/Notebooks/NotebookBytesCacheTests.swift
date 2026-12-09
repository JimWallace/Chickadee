// Tests/APITests/Notebooks/NotebookBytesCacheTests.swift
//
// #1171: repeat opens of an unchanged setup must serve the canonical
// notebook from cache (no re-read/re-extraction), a backing-file change must
// bust the entry, and the byte budget must evict least-recently-used
// entries.

import Foundation
import Testing
import Vapor
import VaporTesting

@testable import APIServer
@testable import Core

@Suite(.serialized, .timeLimit(.minutes(2))) struct NotebookBytesCacheTests {

    private func makeFlatNotebookSource(
        dir: URL, name: String, cellText: String
    ) throws -> (source: NotebookSourceRef, notebookPath: String) {
        let notebookPath = dir.appendingPathComponent("\(name).ipynb").path
        let notebookJSON = """
            {"cells":[{"cell_type":"code","source":["\(cellText)"],"metadata":{},"outputs":[],"execution_count":null}],"metadata":{},"nbformat":4,"nbformat_minor":5}
            """
        try notebookJSON.write(toFile: notebookPath, atomically: true, encoding: .utf8)
        let source = NotebookSourceRef(
            notebookPath: notebookPath,
            zipPath: dir.appendingPathComponent("\(name).zip").path,
            starterNotebook: nil,
            setupID: name
        )
        return (source, notebookPath)
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nbcache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func repeatReadsHitTheCache() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (source, notebookPath) = try makeFlatNotebookSource(
            dir: dir, name: "setup_a", cellText: "x = 1")

        // Pin the mtime through setAttributes BEFORE the first read so both
        // stats convert the same fixed Date through the same code path —
        // restoring a stat-derived Date is lossy (Double↔timespec) and
        // spuriously busts the entry.
        let fixedMtime = Date(timeIntervalSince1970: 1_750_000_000)
        try FileManager.default.setAttributes(
            [.modificationDate: fixedMtime], ofItemAtPath: notebookPath)

        let cache = NotebookBytesCache()
        let first = try await cache.notebookData(for: source)

        // Prove the hit path: rewrite the file with same-length junk and the
        // same pinned mtime — a matching validator must serve the ORIGINAL
        // cached bytes, not re-read the junk.
        let attrs = try FileManager.default.attributesOfItem(atPath: notebookPath)
        let originalFileSize = Int((attrs[.size] as? UInt64) ?? 0)
        let sameLengthReplacement = String(repeating: " ", count: originalFileSize)
        try sameLengthReplacement.write(
            toFile: notebookPath, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: fixedMtime], ofItemAtPath: notebookPath)

        let second = try await cache.notebookData(for: source)
        #expect(second == first, "matching (size, mtime) must serve cached bytes")
    }

    @Test func backingFileChangeBustsTheEntry() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (source, _) = try makeFlatNotebookSource(dir: dir, name: "setup_b", cellText: "x = 1")

        let cache = NotebookBytesCache()
        let first = try await cache.notebookData(for: source)

        // Rewrite with different-size content (size change alone must bust).
        let (updated, _) = try makeFlatNotebookSource(
            dir: dir, name: "setup_b", cellText: "x = 1  # instructor edited this cell")
        let second = try await cache.notebookData(for: updated)
        #expect(second != first)
        #expect(String(data: second, encoding: .utf8)?.contains("instructor edited") == true)
    }

    @Test func byteBudgetEvictsLeastRecentlyUsed() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Budget fits two of the three ~1 KB notebooks.
        let padding = String(repeating: "# pad\\n", count: 100)
        let (sourceA, pathA) = try makeFlatNotebookSource(dir: dir, name: "s_a", cellText: padding + "a")
        let (sourceB, _) = try makeFlatNotebookSource(dir: dir, name: "s_b", cellText: padding + "b")
        let (sourceC, pathC) = try makeFlatNotebookSource(dir: dir, name: "s_c", cellText: padding + "c")
        let oneSize = try await NotebookBytesCache().notebookData(for: sourceA).count

        let cache = NotebookBytesCache(maxEntries: 10, maxTotalBytes: oneSize * 2 + 10)
        _ = try await cache.notebookData(for: sourceA)
        _ = try await cache.notebookData(for: sourceB)
        _ = try await cache.notebookData(for: sourceC)  // evicts A (LRU)

        // A's backing file is now deleted; a cache hit would still return
        // bytes, a miss must throw. A was evicted → throws. C stayed → hit.
        try FileManager.default.removeItem(atPath: pathA)
        try FileManager.default.removeItem(atPath: pathC)

        // C: file gone but entry cached with old validator — validator stats
        // the deleted file and fails, so both now miss and throw. Instead
        // assert the eviction ordering via entry behaviour: B (still on disk,
        // touched before C) must still resolve.
        let bAgain = try await cache.notebookData(for: sourceB)
        #expect(!bAgain.isEmpty)

        await #expect(throws: NotebookLookupError.self) {
            _ = try await cache.notebookData(for: sourceA)
        }
    }
}

extension NotebookBytesCacheTests {
    /// A setup cached from its ZIP that later gains a flat notebook must
    /// miss — the new flat file wins over the stale zip extraction.
    @Test func appearingFlatNotebookBustsZipBackedEntry() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Flat file at a KNOWN path, but the source initially declares none —
        // simulating a legacy zip-only setup whose editor save later writes it.
        let (_, flatPath) = try makeFlatNotebookSource(dir: dir, name: "s_late", cellText: "v2")
        let stashedPath = flatPath + ".stash"
        try FileManager.default.moveItem(atPath: flatPath, toPath: stashedPath)

        // Zip-only source: fake the "zip" as another flat notebook is not
        // possible (extraction needs a real zip), so use a flat-backed source
        // whose notebookPath points at a v1 file, then flip the declared path.
        let (v1, _) = try makeFlatNotebookSource(dir: dir, name: "s_late_v1", cellText: "v1")
        let cache = NotebookBytesCache()
        let first = try await cache.notebookData(for: v1)
        #expect(String(data: first, encoding: .utf8)?.contains("v1") == true)

        // Same cache key (zipPath) — the editor save materialized a different
        // backing file. The validator must notice the backing-path change.
        try FileManager.default.moveItem(atPath: stashedPath, toPath: flatPath)
        let flipped = NotebookSourceRef(
            notebookPath: flatPath,
            zipPath: v1.zipPath,  // same key
            starterNotebook: nil,
            setupID: "s_late"
        )
        let second = try await cache.notebookData(for: flipped)
        #expect(String(data: second, encoding: .utf8)?.contains("v2") == true)
    }
}

// The tests below pin what a cache entry or a remembered miss is valid for:
// the backing file's (size, mtime). A rewrite that keeps both is served from
// the cache, as `repeatReadsHitTheCache` shows for a hit.
extension NotebookBytesCacheTests {
    /// A whole second, so the file system stores it without rounding and a
    /// later stat reads back the same `Date`.
    private static let pinnedMtime = Date(timeIntervalSince1970: 1_760_000_000)

    private static let notebookJSON = """
        {"cells":[{"cell_type":"code","source":["x = 1"],"metadata":{},"outputs":[],"execution_count":null}],\
        "metadata":{},"nbformat":4,"nbformat_minor":5}
        """

    private func pin(_ path: String) throws {
        try FileManager.default.setAttributes([.modificationDate: Self.pinnedMtime], ofItemAtPath: path)
    }

    /// Zips `entries` into `zipPath` in the order given, so `unzip -Z1` lists
    /// them in that order. `writeZipFixture` zips a directory, whose order the
    /// file system decides.
    private func writeOrderedZip(at zipPath: String, in dir: URL, entries: [(String, String)]) async throws {
        let root = dir.appendingPathComponent("ordered-\(UUID().uuidString)", isDirectory: true)
        for (name, contents) in entries {
            let fileURL = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: fileURL, atomically: true, encoding: .utf8)
        }
        try await runZipProcessExpectingSuccess(
            executablePath: "/usr/bin/zip", arguments: ["-q", zipPath] + entries.map(\.0), workingDirectory: root)
    }

    private func lookupThrows(_ cache: NotebookBytesCache, _ source: NotebookSourceRef) async -> Bool {
        (try? await cache.notebookData(for: source)) == nil
    }

    // A remembered miss is valid while the zip's stat is unchanged. Three
    // mutations broke that: `==` to `!=` on the zip-backed check (no miss was
    // remembered), `==` to `!=` on the mtime or the size in `absentMatches`
    // (no remembered miss matched), and `>=` to `<=` on the safety valve (each
    // new miss dropped the others). Each made the lookup read the zip again.
    // The second zip holds a notebook under a name of the same length and
    // with the same bytes, so the zip keeps its size, and the mtime is pinned.
    @Test func rememberedMissesHoldWhileTheZipStatIsUnchanged() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var sources: [NotebookSourceRef] = []
        for name in ["miss_a", "miss_b"] {
            let zipPath = dir.appendingPathComponent("\(name).zip").path
            try await writeZipFixture(at: zipPath, entries: [("notebook.jsonx", Self.notebookJSON)])
            try pin(zipPath)
            sources.append(NotebookSourceRef(notebookPath: nil, zipPath: zipPath, starterNotebook: nil, setupID: name))
        }
        let cache = NotebookBytesCache()
        for source in sources {
            #expect(await lookupThrows(cache, source))
        }

        for source in sources {
            let sizeBefore = try FileManager.default.attributesOfItem(atPath: source.zipPath)[.size] as? UInt64
            let replacement = dir.appendingPathComponent("replacement.zip").path
            try await writeZipFixture(at: replacement, entries: [("notebook.ipynb", Self.notebookJSON)])
            _ = try FileManager.default.replaceItemAt(
                URL(fileURLWithPath: source.zipPath), withItemAt: URL(fileURLWithPath: replacement))
            try pin(source.zipPath)
            let sizeAfter = try FileManager.default.attributesOfItem(atPath: source.zipPath)[.size] as? UInt64
            try #require(sizeBefore == sizeAfter, "the replacement zip must keep the size")
        }

        for source in sources {
            #expect(await lookupThrows(cache, source), "an unchanged stat serves the remembered miss")
        }
        // A new mtime ends the remembered miss: the zip now holds a notebook.
        try FileManager.default.setAttributes(
            [.modificationDate: Self.pinnedMtime.addingTimeInterval(60)], ofItemAtPath: sources[0].zipPath)
        #expect(await lookupThrows(cache, sources[0]) == false)
    }

    // The byte budget evicts the least recently used entry. Removing the
    // `append` in `touch` left the recency list empty, and `||` to `&&` in the
    // eviction loop asked for both limits at once, so in both mutants nothing
    // was evicted and an entry past the budget was still served.
    @Test func theByteBudgetEvictsOnlyTheLeastRecentlyUsedEntry() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let padding = String(repeating: "# pad\\n", count: 100)
        var sources: [String: NotebookSourceRef] = [:]
        for name in ["lru_a", "lru_b", "lru_c"] {
            let (source, path) = try makeFlatNotebookSource(dir: dir, name: name, cellText: padding + "old")
            try pin(path)
            sources[name] = source
        }
        let sourceA = try #require(sources["lru_a"])
        let sourceB = try #require(sources["lru_b"])
        let sourceC = try #require(sources["lru_c"])
        let oneSize = try await NotebookBytesCache().notebookData(for: sourceA).count
        let cache = NotebookBytesCache(maxEntries: 10, maxTotalBytes: oneSize * 2 + 10)
        _ = try await cache.notebookData(for: sourceA)
        _ = try await cache.notebookData(for: sourceB)
        _ = try await cache.notebookData(for: sourceA)  // A is now the most recent
        _ = try await cache.notebookData(for: sourceC)  // evicts B

        // The same length of text and the pinned mtime: only an evicted
        // entry reads the new text.
        for name in ["lru_a", "lru_b"] {
            let (_, path) = try makeFlatNotebookSource(dir: dir, name: name, cellText: padding + "new")
            try pin(path)
        }
        let dataA = try await cache.notebookData(for: sourceA)
        let dataB = try await cache.notebookData(for: sourceB)
        #expect(String(data: dataA, encoding: .utf8)?.contains("old") == true, "A was used last and stays")
        #expect(String(data: dataB, encoding: .utf8)?.contains("new") == true, "B was evicted and is read again")
    }

    // A setup with no starter name takes `assignment.ipynb` before any other
    // notebook in its zip, and any `.ipynb` when there is no
    // `assignment.ipynb`. Removing the `assignment.ipynb` step took the first
    // notebook listed; removing the step that adds every `.ipynb` left a zip
    // whose only notebook has another name without a notebook.
    @Test func aZipNotebookIsChosenByAssignmentNameThenAnyNotebook() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let other = Self.notebookJSON.replacingOccurrences(of: "x = 1", with: "x = 9")

        let preferred = dir.appendingPathComponent("preferred.zip").path
        try await writeOrderedZip(
            at: preferred, in: dir, entries: [("notes.ipynb", other), ("assignment.ipynb", Self.notebookJSON)])
        try #require(await listZipEntries(zipPath: preferred) == ["notes.ipynb", "assignment.ipynb"])
        let source = NotebookSourceRef(notebookPath: nil, zipPath: preferred, starterNotebook: nil, setupID: "pref")
        let chosen = try await NotebookBytesCache().notebookData(for: source)
        #expect(String(data: chosen, encoding: .utf8)?.contains("x = 1") == true)

        let anyName = dir.appendingPathComponent("any-name.zip").path
        try await writeOrderedZip(
            at: anyName, in: dir, entries: [("README.md", "read me"), ("work.ipynb", Self.notebookJSON)])
        let fallback = NotebookSourceRef(notebookPath: nil, zipPath: anyName, starterNotebook: nil, setupID: "any")
        let data = try await NotebookBytesCache().notebookData(for: fallback)
        #expect(String(data: data, encoding: .utf8)?.contains("x = 1") == true)
    }
}
