// Tests for `DatasetsChange`, the change that the web `PUT /datasets` routes
// and MCP `set_dataset` both pass to `applyDatasetsEdit` (#2771).

import Core
import Fluent
import Foundation
import Testing
import Vapor

@testable import APIServer

/// The normalizing tests read a setup zip with `unzip`, so the suite has a
/// time limit. One test writes a setup to the database.
@Suite(.serialized, .timeLimit(.minutes(3))) struct DatasetsChangeTests {
    private func spec(_ file: String, _ size: Int) -> DatasetSpec {
        DatasetSpec(file: file, kind: .rowSample, sampleSize: size)
    }

    @Test func replaceAllWritesTheWholeArray() {
        let change = DatasetsChange.replaceAll([spec("a.csv", 3)])
        #expect(change.applied(to: [spec("b.csv", 5)]) == [spec("a.csv", 3)])
        #expect(change.writtenSpecs == [spec("a.csv", 3)])
    }

    /// A one-file change keeps the other files, so a lost manifest race keeps
    /// another edit of a different file (#2019).
    @Test func replaceKeepsTheOtherFiles() {
        let change = DatasetsChange.replace(file: "a.csv", with: spec("a.csv", 7))
        let result = change.applied(to: [spec("a.csv", 3), spec("b.csv", 5)])
        #expect(result == [spec("b.csv", 5), spec("a.csv", 7)])
        #expect(change.writtenSpecs == [spec("a.csv", 7)])
    }

    @Test func removeDropsEverySpecForTheFile() {
        let change = DatasetsChange.replace(file: "a.csv", with: nil)
        let result = change.applied(to: [spec("a.csv", 3), spec("b.csv", 5), spec("a.csv", 4)])
        #expect(result == [spec("b.csv", 5)])
        #expect(change.writtenSpecs.isEmpty)
    }

    // MARK: - Whole-file samples

    private static let cases = DatasetSource(slug: "cases", version: 1)
    private static let notes = DatasetSource(slug: "notes", version: 2)

    /// A setup zip with `cases.csv` (3 data rows) and `notes.csv` (4 data
    /// rows). The caller removes it.
    private func setupZip() async throws -> String {
        let zipPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("ck-datasets-change-\(UUID().uuidString).zip").path
        try await writeZipFixture(
            at: zipPath,
            entries: [("cases.csv", "id\n1\n2\n3\n"), ("notes.csv", "id,note\n1,a\n2,b\n3,c\n4,d\n")])
        return zipPath
    }

    /// Each library spec whose sample covers its file is stored with no
    /// sample. A spec that does not cover its file is stored as sent. The
    /// notes are in spec order.
    @Test func replaceAllNormalizesEachWholeFileSampleInOrder() async throws {
        let zipPath = try await setupZip()
        defer { try? FileManager.default.removeItem(atPath: zipPath) }
        let partial = DatasetSpec(file: "notes.csv", sampleSize: 2, source: Self.notes)
        let change = DatasetsChange.replaceAll([
            DatasetSpec(file: "notes.csv", sampleSize: 4, source: Self.notes),
            partial,
            DatasetSpec(file: "cases.csv", sampleSize: 9, source: Self.cases),
        ])
        let (stored, normalized) = await change.normalizingWholeFileSamples(zipPath: zipPath)
        #expect(
            stored.writtenSpecs == [
                DatasetSpec(file: "notes.csv", source: Self.notes), partial,
                DatasetSpec(file: "cases.csv", source: Self.cases),
            ])
        #expect(
            normalized == [
                WholeFileSampleNormalization(file: "notes.csv", sampleSize: 4, dataRowCount: 4),
                WholeFileSampleNormalization(file: "cases.csv", sampleSize: 9, dataRowCount: 3),
            ])
    }

    /// A one-file change normalizes the one spec that it writes and stays a
    /// one-file change, so the other files of the manifest stay as they are.
    @Test func replaceNormalizesTheSpecItWrites() async throws {
        let zipPath = try await setupZip()
        defer { try? FileManager.default.removeItem(atPath: zipPath) }
        let change = DatasetsChange.replace(
            file: "cases.csv", with: DatasetSpec(file: "cases.csv", sampleSize: 3, source: Self.cases))
        let (stored, normalized) = await change.normalizingWholeFileSamples(zipPath: zipPath)
        let shared = DatasetSpec(file: "cases.csv", source: Self.cases)
        #expect(stored.writtenSpecs == [shared])
        #expect(stored.applied(to: [spec("b.csv", 5), spec("cases.csv", 2)]) == [spec("b.csv", 5), shared])
        #expect(normalized == [WholeFileSampleNormalization(file: "cases.csv", sampleSize: 3, dataRowCount: 3)])
    }

    /// A removal writes no spec, so nothing is normalized and the change
    /// still removes the file.
    @Test func aRemovalNormalizesNothing() async throws {
        let zipPath = try await setupZip()
        defer { try? FileManager.default.removeItem(atPath: zipPath) }
        let (stored, normalized) = await DatasetsChange.replace(file: "cases.csv", with: nil)
            .normalizingWholeFileSamples(zipPath: zipPath)
        #expect(stored.writtenSpecs.isEmpty)
        #expect(stored.applied(to: [spec("cases.csv", 2), spec("b.csv", 5)]) == [spec("b.csv", 5)])
        #expect(normalized.isEmpty)
    }

    // MARK: - applyDatasetsEdit

    /// A one-file edit applies to the specs that the manifest holds, so an
    /// edit of a plain file keeps the library attachment beside it. An edit
    /// that read no stored specs would see the attached spec as dropped and
    /// refuse the save.
    @Test func aOneFileEditKeepsTheAttachedSpecBesideIt() async throws {
        try await withTestApp(prefix: "chickadee-datasets-change") { app in
            let courseID = try await makeTestCourse(on: app, code: "DSCH").requireID()
            let attached = DatasetSpec(file: "cases.csv", source: Self.cases)
            var props = TestProperties(
                testSuites: [TestSuiteEntry(tier: .pub, script: "test_a.sh")], language: .python)
            props.datasets = [attached]
            let setupID = "dsch_\(UUID().uuidString.prefix(8))"
            let setup = try await makeTestSetup(
                on: app, id: setupID, courseID: courseID, manifest: try encodeManifest(props), withNotebook: false,
                withZip: false)
            try await writeZipFixture(
                at: setup.zipPath,
                entries: [("test_a.sh", "exit 0\n"), ("cases.csv", "id\n1\n2\n3\n"), ("notes.csv", "id\n1\n2\n3\n")])

            try await applyDatasetsEdit(
                setup: setup, change: .replace(file: "notes.csv", with: spec("notes.csv", 2)), on: app.db)
            let stored = try await requireTestSetup(setupID, on: app.db).decodedManifest()?.datasets
            #expect(stored == [attached, spec("notes.csv", 2)])
        }
    }
}
