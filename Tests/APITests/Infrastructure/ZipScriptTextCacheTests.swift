// Tests/APITests/Infrastructure/ZipScriptTextCacheTests.swift
//
// The script-text cache must return exactly what a loop over
// `readScriptFromZip` returns, and must never serve a text from an earlier
// state of the zip, even when a rewrite keeps the modification date.

import Foundation
import Testing

@testable import APIServer
@testable import Core

@Suite(.timeLimit(.minutes(2))) final class ZipScriptTextCacheTests {

    private let tempDir: URL

    init() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zip-script-text-cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDir)
    }

    /// Builds `name`.zip from `entries` (name to bytes) and returns its path.
    private func writeZip(name: String, entries: [String: Data]) async throws -> String {
        let zipPath = tempDir.appendingPathComponent("\(name).zip").path
        try await writeZipFixture(at: zipPath, dataEntries: entries.map { ($0.key, $0.value) })
        return zipPath
    }

    /// What the cache replaces: one `readScriptFromZip` per name.
    private func readOneByOne(zipPath: String, filenames: [String]) async -> [String: String] {
        var texts: [String: String] = [:]
        for name in filenames {
            texts[name] = await readScriptFromZip(zipPath: zipPath, filename: name)
        }
        return texts
    }

    @Test func returnsWhatReadScriptFromZipReturns() async throws {
        let zipPath = try await writeZip(
            name: "suite",
            entries: [
                "test_a.sh": Data("exit 0\n".utf8),
                "test_b.py": Data("print('b')\n".utf8),
                "data[1].csv": Data("x,y\n1,2\n".utf8),
                "binary.bin": Data([0xFF, 0xFE, 0x00, 0x80]),
            ])
        let names = ["test_a.sh", "test_b.py", "data[1].csv", "binary.bin", "missing.sh"]
        let expected = await readOneByOne(zipPath: zipPath, filenames: names)
        let cache = ZipScriptTextCache()

        #expect(await cache.texts(zipPath: zipPath, filenames: names) == expected)
        // The second read is served from the cache and must agree.
        #expect(await cache.texts(zipPath: zipPath, filenames: names) == expected)
        // A subset asks for only what it names.
        #expect(await cache.texts(zipPath: zipPath, filenames: ["test_a.sh"]) == ["test_a.sh": "exit 0\n"])
    }

    @Test func aRewriteIsSeenEvenWhenTheModificationDateIsKept() async throws {
        let zipPath = try await writeZip(name: "rewrite", entries: ["test_a.sh": Data("echo 1\n".utf8)])
        let pinned = Date(timeIntervalSince1970: 1_750_000_000)
        try FileManager.default.setAttributes([.modificationDate: pinned], ofItemAtPath: zipPath)
        let cache = ZipScriptTextCache()
        #expect(await cache.texts(zipPath: zipPath, filenames: ["test_a.sh"]) == ["test_a.sh": "echo 1\n"])

        // The same length of text, then the old modification date put back:
        // a stat alone would call this the same zip.
        try await updateScriptInZip(zipPath: zipPath, filename: "test_a.sh", content: "echo 2\n")
        try FileManager.default.setAttributes([.modificationDate: pinned], ofItemAtPath: zipPath)
        #expect(await cache.texts(zipPath: zipPath, filenames: ["test_a.sh"]) == ["test_a.sh": "echo 2\n"])
    }

    @Test func aMissingEntryThatAppearsLaterIsRead() async throws {
        let zipPath = try await writeZip(name: "appears", entries: ["test_a.sh": Data("exit 0\n".utf8)])
        let cache = ZipScriptTextCache()
        #expect(await cache.texts(zipPath: zipPath, filenames: ["test_b.sh"]).isEmpty)

        try await updateScriptInZip(zipPath: zipPath, filename: "test_b.sh", content: "exit 1\n")
        #expect(await cache.texts(zipPath: zipPath, filenames: ["test_b.sh"]) == ["test_b.sh": "exit 1\n"])
    }

    @Test func aSymlinkEntryGivesItsLinkText() async throws {
        let sourceDir = tempDir.appendingPathComponent("links-src")
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: sourceDir.appendingPathComponent("link.sh").path, withDestinationPath: "/etc/hostname")
        let zipPath = tempDir.appendingPathComponent("links.zip").path
        try await runZipProcessExpectingSuccess(
            executablePath: "/usr/bin/zip", arguments: ["-q", "-y", "-r", zipPath, "."],
            workingDirectory: sourceDir)

        let expected = await readOneByOne(zipPath: zipPath, filenames: ["link.sh"])
        #expect(expected == ["link.sh": "/etc/hostname"])
        #expect(await ZipScriptTextCache().texts(zipPath: zipPath, filenames: ["link.sh"]) == expected)
    }

    @Test func aMissingZipGivesNoTexts() async throws {
        let zipPath = tempDir.appendingPathComponent("absent.zip").path
        #expect(await ZipScriptTextCache().texts(zipPath: zipPath, filenames: ["test_a.sh"]).isEmpty)
    }

    /// The end record is found in the last 64 KiB of the file. A central
    /// directory larger than that starts before the window, so its digest is
    /// read from the file a second time. Such a zip must still be cached.
    ///
    /// The proof that the second read comes from the cache: the entry's local
    /// header is broken in place, with the size, the modification date and the
    /// central directory kept. `unzip` can no longer read the entry, but the
    /// zip's state is the same, so the cache serves the text it has.
    @Test func aZipWithADirectoryPastTheEndRecordWindowIsCached() async throws {
        var entries: [String: Data] = ["test_a.sh": Data("echo 1\n".utf8)]
        for index in 0..<900 {
            entries["padding/entry_\(index)_with_a_name_long_enough_to_fill_the_directory.txt"] = Data("x".utf8)
        }
        let zipPath = try await writeZip(name: "wide", entries: entries)
        let pinned = Date(timeIntervalSince1970: 1_750_000_000)
        try FileManager.default.setAttributes([.modificationDate: pinned], ofItemAtPath: zipPath)
        let cache = ZipScriptTextCache()
        #expect(await cache.texts(zipPath: zipPath, filenames: ["test_a.sh"]) == ["test_a.sh": "echo 1\n"])

        var bytes = try Data(contentsOf: URL(fileURLWithPath: zipPath))
        let sizeBefore = bytes.count
        let localHeader = Data([0x50, 0x4B, 0x03, 0x04])
        let name = Data("test_a.sh".utf8)
        // The first `test_a.sh` in the file is in its local header, 30 bytes
        // past that header's signature.
        let nameRange = try #require(bytes.range(of: name))
        let signatureStart = nameRange.lowerBound - 30
        #expect(bytes[signatureStart..<signatureStart + 4] == localHeader)
        bytes.replaceSubrange(signatureStart..<signatureStart + 4, with: Data([0, 0, 0, 0]))
        try bytes.write(to: URL(fileURLWithPath: zipPath))
        try FileManager.default.setAttributes([.modificationDate: pinned], ofItemAtPath: zipPath)
        #expect(bytes.count == sizeBefore)

        #expect(
            await readOneByOne(zipPath: zipPath, filenames: ["test_a.sh"]).isEmpty, "unzip still reads the broken entry"
        )
        #expect(await cache.texts(zipPath: zipPath, filenames: ["test_a.sh"]) == ["test_a.sh": "echo 1\n"])
    }

    @Test func concurrentRequestsAllGetTheTexts() async throws {
        let entries = Dictionary(
            uniqueKeysWithValues: (1...12).map { ("test_\($0).sh", Data("exit \($0 % 2)\n".utf8)) })
        let zipPath = try await writeZip(name: "burst", entries: entries)
        let names = Array(entries.keys)
        let expected = await readOneByOne(zipPath: zipPath, filenames: names)
        let cache = ZipScriptTextCache()

        let results = await withTaskGroup(of: [String: String].self, returning: [[String: String]].self) { group in
            for _ in 0..<20 {
                group.addTask { await cache.texts(zipPath: zipPath, filenames: names) }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        #expect(results.count == 20)
        #expect(results.allSatisfy { $0 == expected })
    }
}

// The tests below tell a cached text from a fresh read as
// `aZipWithADirectoryPastTheEndRecordWindowIsCached` does: they break the
// entry's local header in place, with the size, the modification date and the
// central directory kept. `unzip` then reads nothing, so a text that still
// comes back came from the cache.
extension ZipScriptTextCacheTests {
    private static let pinned = Date(timeIntervalSince1970: 1_750_000_000)

    /// Writes a zip of one `test_a.sh` with `text`, with the pinned date.
    private func writePinnedZip(name: String, text: String, arguments: [String] = []) async throws -> String {
        let sourceDir = tempDir.appendingPathComponent("\(name)-src")
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try text.write(to: sourceDir.appendingPathComponent("test_a.sh"), atomically: true, encoding: .utf8)
        let zipPath = tempDir.appendingPathComponent("\(name).zip").path
        try await runZipProcessExpectingSuccess(
            executablePath: "/usr/bin/zip", arguments: ["-q"] + arguments + [zipPath, "test_a.sh"],
            workingDirectory: sourceDir)
        try FileManager.default.setAttributes([.modificationDate: Self.pinned], ofItemAtPath: zipPath)
        return zipPath
    }

    /// Breaks the local header of `test_a.sh` and puts the pinned date back.
    private func breakLocalHeader(ofZipAt zipPath: String) throws {
        var bytes = try Data(contentsOf: URL(fileURLWithPath: zipPath))
        // The first `test_a.sh` in the file is in its local header, 30 bytes
        // past that header's signature.
        let nameRange = try #require(bytes.range(of: Data("test_a.sh".utf8)))
        let signatureStart = nameRange.lowerBound - 30
        try #require(bytes[signatureStart..<signatureStart + 4] == Data([0x50, 0x4B, 0x03, 0x04]))
        bytes.replaceSubrange(signatureStart..<signatureStart + 4, with: Data([0, 0, 0, 0]))
        try bytes.write(to: URL(fileURLWithPath: zipPath))
        try FileManager.default.setAttributes([.modificationDate: Self.pinned], ofItemAtPath: zipPath)
        try #require(
            try Data(contentsOf: URL(fileURLWithPath: zipPath)).count == bytes.count, "the size must stay the same")
    }

    // The cache is dropped only when it holds `maxZips` zips or the new texts
    // pass the byte budget. `>=` to `<=` on the zip count, and `>` to `<` on
    // the bytes, dropped it on every store, so a second zip evicted the first.
    @Test func aSecondZipDoesNotDropTheFirst() async throws {
        let first = try await writePinnedZip(name: "first", text: "echo 1\n")
        let second = try await writePinnedZip(name: "second", text: "echo 2\n")
        let cache = ZipScriptTextCache()
        #expect(await cache.texts(zipPath: first, filenames: ["test_a.sh"]) == ["test_a.sh": "echo 1\n"])
        #expect(await cache.texts(zipPath: second, filenames: ["test_a.sh"]) == ["test_a.sh": "echo 2\n"])

        try breakLocalHeader(ofZipAt: first)
        #expect(await readOneByOne(zipPath: first, filenames: ["test_a.sh"]).isEmpty)
        #expect(await cache.texts(zipPath: first, filenames: ["test_a.sh"]) == ["test_a.sh": "echo 1\n"])
    }

    // Texts that pass the byte budget drop the cache, whatever the zip count.
    // `||` to `&&` asked for both valves at once, so a cache of one zip was
    // never dropped and grew past the budget.
    @Test func textsPastTheByteBudgetDropTheCache() async throws {
        let small = try await writePinnedZip(name: "small", text: "echo 1\n")
        // 32 MiB in all with the 7 bytes above, less 2: the large text alone
        // fits the budget, and the two together do not.
        let large = try await writePinnedZip(
            name: "large", text: String(repeating: "x", count: 32 * 1024 * 1024 - 5))
        let cache = ZipScriptTextCache()
        #expect(await cache.texts(zipPath: small, filenames: ["test_a.sh"]) == ["test_a.sh": "echo 1\n"])
        #expect(
            await cache.texts(zipPath: large, filenames: ["test_a.sh"])["test_a.sh"]?.utf8.count == 32 * 1024 * 1024 - 5
        )

        try breakLocalHeader(ofZipAt: small)
        #expect(await cache.texts(zipPath: small, filenames: ["test_a.sh"]).isEmpty, "the small zip is read again")
    }

    // A ZIP64 archive keeps its ZIP64 end records between the central
    // directory and the end record. When the end record still holds the real
    // offset and size, the directory ends before the end record, and the
    // archive is fingerprinted and cached. `<=` to `>=` in the bounds check
    // refused such a directory, so every request read the zip again.
    @Test func aZipWithZip64EndRecordsAndRealOffsetsIsCached() async throws {
        let zipPath = try await writePinnedZip(name: "zip64", text: "echo 1\n", arguments: ["-fz"])
        var bytes = try Data(contentsOf: URL(fileURLWithPath: zipPath))
        let endRecord = try #require(bytes.range(of: Data([0x50, 0x4B, 0x05, 0x06]), options: .backwards)).lowerBound
        let zip64Record = try #require(bytes.range(of: Data([0x50, 0x4B, 0x06, 0x06]))).lowerBound
        // `zip -fz` writes 0xFFFFFFFF as the offset; put the real one back, from
        // the ZIP64 end record (8 bytes at offset 48), in the 4 bytes at 16.
        let offsetBytes = bytes[(zip64Record + 48)..<(zip64Record + 52)]
        try #require(bytes[(zip64Record + 52)..<(zip64Record + 56)] == Data([0, 0, 0, 0]))
        bytes.replaceSubrange((endRecord + 16)..<(endRecord + 20), with: offsetBytes)
        try bytes.write(to: URL(fileURLWithPath: zipPath))
        try FileManager.default.setAttributes([.modificationDate: Self.pinned], ofItemAtPath: zipPath)
        try #require(await readOneByOne(zipPath: zipPath, filenames: ["test_a.sh"]) == ["test_a.sh": "echo 1\n"])

        let cache = ZipScriptTextCache()
        #expect(await cache.texts(zipPath: zipPath, filenames: ["test_a.sh"]) == ["test_a.sh": "echo 1\n"])
        try breakLocalHeader(ofZipAt: zipPath)
        #expect(await readOneByOne(zipPath: zipPath, filenames: ["test_a.sh"]).isEmpty)
        #expect(await cache.texts(zipPath: zipPath, filenames: ["test_a.sh"]) == ["test_a.sh": "echo 1\n"])
    }
}
