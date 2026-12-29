// Tests/APITests/Assignments/AssignmentVersionSnapshotTests.swift
//
// The in-memory snapshot of an assignment's content (docs/assignment-versioning.md):
// its digest is the dedupe key of `AssignmentVersionStore.record`, and its
// encoded file map is the stored `file_map` column. Both must depend on the
// content alone, never on the order in which a dictionary holds its entries.

import Core
import Foundation
import Testing

@testable import APIServer

@Suite struct AssignmentVersionSnapshotTests {

    private static let manifest = #"{"schemaVersion":1,"testSuites":[]}"#

    /// Forty paths, each mapped to a distinct digest.
    private static let entries: [(String, String)] = (0..<40).map { index in
        ("file_\(index).py", sha256HexDigest("content \(index)"))
    }

    // MARK: - Digest

    /// Two maps with the same entries hold them in different orders when
    /// their capacities differ. The digest sorts the paths, so the snapshots
    /// are equal.
    @Test func theDigestDoesNotDependOnTheOrderOfTheFileMap() {
        var small: [String: String] = [:]
        for (path, hash) in Self.entries { small[path] = hash }
        var large = [String: String](minimumCapacity: 8192)
        for (path, hash) in Self.entries.reversed() { large[path] = hash }
        // Guard the premise: if the two maps iterated alike, this test would
        // stop testing the sort.
        #expect(Array(small.keys) != Array(large.keys))

        let first = AssignmentVersionSnapshot(manifest: Self.manifest, fileMap: small, notebookHash: nil)
        let second = AssignmentVersionSnapshot(manifest: Self.manifest, fileMap: large, notebookHash: nil)

        #expect(first.snapshotHash == second.snapshotHash)
        #expect(first == second)
    }

    /// A renamed file holds the same bytes under a new path. That is a content
    /// change, so the digest must change.
    @Test func renamingAFileChangesTheDigest() {
        let hash = sha256HexDigest("exit 0\n")
        let before = AssignmentVersionSnapshot(
            manifest: Self.manifest, fileMap: ["test_a.sh": hash], notebookHash: nil)
        let after = AssignmentVersionSnapshot(
            manifest: Self.manifest, fileMap: ["test_b.sh": hash], notebookHash: nil)

        #expect(before.snapshotHash != after.snapshotHash)
    }

    @Test func addingANotebookChangesTheDigest() {
        let withoutNotebook = AssignmentVersionSnapshot(manifest: Self.manifest, fileMap: [:], notebookHash: nil)
        let withNotebook = AssignmentVersionSnapshot(
            manifest: Self.manifest, fileMap: [:], notebookHash: sha256HexDigest("{}"))

        #expect(withoutNotebook.snapshotHash != withNotebook.snapshotHash)
    }

    @Test func theManifestHashIsTheHashOfTheManifest() {
        let snapshot = AssignmentVersionSnapshot(manifest: Self.manifest, fileMap: [:], notebookHash: nil)

        #expect(snapshot.manifestHash == manifestHash(Self.manifest))
    }

    // MARK: - Encoded file map

    /// The stored column has sorted keys, so identical content gives identical
    /// column bytes.
    @Test func theEncodedFileMapHasSortedKeys() throws {
        var fileMap: [String: String] = [:]
        for (path, hash) in Self.entries { fileMap[path] = hash }
        let snapshot = AssignmentVersionSnapshot(manifest: Self.manifest, fileMap: fileMap, notebookHash: nil)

        let body = fileMap.keys.sorted().map { "\"\($0)\":\"\(fileMap[$0] ?? "")\"" }
        #expect(snapshot.encodedFileMap() == "{" + body.joined(separator: ",") + "}")
    }
}
