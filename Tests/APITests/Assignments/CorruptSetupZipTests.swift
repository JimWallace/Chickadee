// Tests/APITests/Assignments/CorruptSetupZipTests.swift
//
// A test setup zip that `unzip` cannot read is an error, not an empty archive.
// A small corrupt file (a 0-byte zip, a truncated one) used to be recorded as
// a valid empty archive, because the lenient listing returned `[]` when
// `unzip` failed and the snapshot builder then only checked the file size.
// The valid empty archive (the bare 22-byte end-of-central-directory record
// that `writeEmptyZip` emits) must still read as empty.

import Core
import Foundation
import Testing

@testable import APIServer

@Suite(.timeLimit(.minutes(2)))
final class CorruptSetupZipTests {
    private let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chickadee-corrupt-zip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Fixtures

    /// The canonical valid empty archive: one end-of-central-directory record.
    private static let emptyArchiveBytes: [UInt8] = [0x50, 0x4B, 0x05, 0x06] + [UInt8](repeating: 0, count: 18)

    /// A local-file-header signature followed by junk, with no central
    /// directory: what a zip cut off after a few bytes looks like.
    private static let truncatedArchiveBytes: [UInt8] = [0x50, 0x4B, 0x03, 0x04] + Array("garbage".utf8)

    private func write(_ bytes: [UInt8], named name: String) throws -> String {
        let path = directory.appendingPathComponent(name).path
        try Data(bytes).write(to: URL(fileURLWithPath: path))
        return path
    }

    private func validArchive() async throws -> String {
        let path = directory.appendingPathComponent("valid.zip").path
        try await writeZipFixture(at: path, entries: [("test_a.sh", "exit 0\n")])
        return path
    }

    private func setup(zipPath: String) -> APITestSetup {
        APITestSetup(
            id: "setup_corrupt", manifest: #"{"schemaVersion":1,"testSuites":[]}"#,
            zipPath: zipPath, courseID: UUID())
    }

    private func snapshot(zipPath: String) async throws -> AssignmentVersionSnapshot {
        let blobs = AssignmentVersionBlobStore(
            testSetupsDirectory: directory.appendingPathComponent("setups").path + "/")
        return try await AssignmentVersionSnapshotBuilder.build(setup: setup(zipPath: zipPath), blobs: blobs)
    }

    // MARK: - Strict listing

    @Test func aZeroByteZipIsUnreadable() async throws {
        let path = try write([], named: "zero.zip")
        await #expect(throws: ZipListingError.self) {
            try await listZipEntriesStrictly(zipPath: path)
        }
    }

    @Test func aTruncatedZipIsUnreadable() async throws {
        let path = try write(Self.truncatedArchiveBytes, named: "truncated.zip")
        await #expect(throws: ZipListingError.self) {
            try await listZipEntriesStrictly(zipPath: path)
        }
    }

    @Test func aMissingZipIsUnreadable() async throws {
        let path = directory.appendingPathComponent("missing.zip").path
        await #expect(throws: ZipListingError.self) {
            try await listZipEntriesStrictly(zipPath: path)
        }
    }

    @Test func aValidEmptyZipListsNoEntries() async throws {
        let path = try write(Self.emptyArchiveBytes, named: "empty.zip")
        #expect(try await listZipEntriesStrictly(zipPath: path).isEmpty)
    }

    @Test func aValidZipListsItsEntries() async throws {
        let path = try await validArchive()
        #expect(try await listZipEntriesStrictly(zipPath: path) == ["test_a.sh"])
    }

    /// Grading and rendering read through the lenient listing, which must
    /// still answer an unreadable zip with no entries rather than fail.
    @Test func theLenientListingStillAnswersACorruptZipWithNoEntries() async throws {
        let path = try write([], named: "zero.zip")
        #expect(await listZipEntries(zipPath: path).isEmpty)
    }

    // MARK: - Version snapshot

    @Test func aZeroByteZipIsNotSnapshottedAsAnEmptyArchive() async throws {
        let path = try write([], named: "zero.zip")
        await #expect(throws: AssignmentVersionSnapshotError.self) {
            try await self.snapshot(zipPath: path)
        }
    }

    @Test func aTruncatedZipIsNotSnapshottedAsAnEmptyArchive() async throws {
        let path = try write(Self.truncatedArchiveBytes, named: "truncated.zip")
        await #expect(throws: AssignmentVersionSnapshotError.self) {
            try await self.snapshot(zipPath: path)
        }
    }

    @Test func aValidEmptyZipSnapshotsAsAnEmptyFileMap() async throws {
        let path = try write(Self.emptyArchiveBytes, named: "empty.zip")
        #expect(try await snapshot(zipPath: path).fileMap.isEmpty)
    }

    @Test func aValidZipSnapshotsItsFiles() async throws {
        let path = try await validArchive()
        #expect(try await Array(snapshot(zipPath: path).fileMap.keys) == ["test_a.sh"])
    }

    // MARK: - Instructor upload

    /// The upload route runs this check before it stores the zip, so a corrupt
    /// upload is refused with a message rather than stored.
    @Test(arguments: ["zero", "truncated"])
    func theUploadCheckRefusesACorruptZip(kind: String) async throws {
        let bytes = kind == "zero" ? [] : Self.truncatedArchiveBytes
        let path = try write(bytes, named: "\(kind).zip")
        await #expect(throws: ZipUploadValidationError.self) {
            try await validateZipUploadSize(zipPath: path)
        }
    }
}
