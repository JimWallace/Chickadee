// Tests/APITests/Assignments/SupportFileDatasetRowTests.swift
//
// The Files panel's per-student dataset control renders from the support-file
// rows, so the dataset mark has to survive every step between the manifest and
// the template: both row builders (edit page and create page), the create
// page's URL rewrite, and `EditableSuiteRow`'s hand-written `encode(to:)` —
// which is where a new field silently fails to reach the encoded row, because
// a row that encodes without it renders as an unmarked control rather than as
// an error.
//
// The marks themselves come from `TestProperties.datasetSpecsByFile`, the one
// lookup `get_support_files` reads, so the UI and the MCP listing cannot report
// different states for the same file (docs/datasets.md Phase 1).

import Core
import Foundation
import Testing

@testable import APIServer

/// A time limit, because the row-builder tests zip a setup and read it back.
@Suite(.timeLimit(.minutes(2))) struct SupportFileDatasetRowTests {

    /// A setup bundling one marked dataset (`cases.csv`, 25 rows), one plain
    /// support file, and one graded script.
    private func makeSetup(in directory: URL) async throws -> APITestSetup {
        let zipPath = directory.appendingPathComponent("setup.zip").path
        try await writeZipFixture(
            at: zipPath,
            entries: [
                ("assignment.ipynb", "{}"),
                ("cases.csv", "id\n1\n2\n3\n"),
                ("notes.txt", "notes"),
                ("publictest_a.py", "print('ok')"),
            ])
        return APITestSetup(
            id: "setup_ds",
            manifest: """
                {
                  "schemaVersion": 1,
                  "gradingMode": "worker",
                  "requiredFiles": [],
                  "testSuites": [{"tier":"public","script":"publictest_a.py"}],
                  "datasets": [{"file":"cases.csv","kind":"rowSample","sampleSize":25}],
                  "timeLimitSeconds": 10,
                  "makefile": null
                }
                """,
            zipPath: zipPath,
            courseID: UUID())
    }

    private func withSetup(_ body: (APITestSetup) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("support-file-dataset-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await body(try makeSetup(in: root))
    }

    // MARK: - The edit page's rows

    @Test func currentSetupFilesMarksTheDatasetRowOnly() async throws {
        try await withSetup { setup in
            let rows = await currentSetupFiles(
                for: setup, assignmentID: "asg123", solutionFilename: nil
            ).existingSuiteRows

            let dataset = try #require(rows.first { $0.name == "cases.csv" })
            #expect(dataset.isDataset)
            #expect(dataset.datasetSampleSize == 25)
            #expect(dataset.datasetSampleSizeText == "25")

            let plain = try #require(rows.first { $0.name == "notes.txt" })
            #expect(plain.isDataset == false)
            #expect(plain.datasetSampleSize == nil)
            #expect(plain.datasetSampleSizeText.isEmpty)

            // A graded script is never a dataset, whatever the manifest says.
            let script = try #require(rows.first { $0.name == "publictest_a.py" })
            #expect(script.isDataset == false)
        }
    }

    // MARK: - The create page's rows

    @Test func draftRowsCarryTheMarkThroughTheURLRewrite() async throws {
        try await withSetup { setup in
            let base = await editableSuiteRowsForSetup(setup)
            let baseDataset = try #require(base.first { $0.name == "cases.csv" })
            #expect(baseDataset.isDataset)
            #expect(baseDataset.datasetSampleSize == 25)

            // The create page rebuilds support rows purely to point `url` at
            // the draft-scoped download; the mark must survive that copy.
            let rewritten = DraftAssignmentRoutes().newAssignmentSupportFileRows(
                setup: setup, suiteRows: base)
            let row = try #require(rewritten.first { $0.name == "cases.csv" })
            #expect(row.isDataset)
            #expect(row.datasetSampleSize == 25)
            #expect(row.url.contains("/instructor/new/draft/files/item"))
            #expect(rewritten.first { $0.name == "notes.txt" }?.isDataset == false)
        }
    }

    // MARK: - What the encoded row carries

    @Test func encodedRowExposesTheDatasetFields() throws {
        let row = EditableSuiteRow(
            name: "cases.csv", url: "#", isTest: false, tier: "support", order: 1,
            dependsOn: [], points: 1, displayName: nil,
            isDataset: true, datasetSampleSize: 25)
        let encoded = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(row))
        let dict = try #require(encoded as? [String: Any])

        #expect(dict["isDataset"] as? Bool == true)
        #expect(dict["datasetSampleSize"] as? Int == 25)
        #expect(dict["datasetSampleSizeText"] as? String == "25")
    }

    @Test func unmarkedRowEncodesAnEmptySampleSizeText() throws {
        let row = EditableSuiteRow(
            name: "notes.txt", url: "#", isTest: false, tier: "support", order: 1,
            dependsOn: [], points: 1, displayName: nil)
        let encoded = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(row))
        let dict = try #require(encoded as? [String: Any])

        #expect(dict["isDataset"] as? Bool == false)
        #expect(dict["datasetSampleSize"] == nil)
        #expect((dict["datasetSampleSizeText"] as? String)?.isEmpty == true)
    }

    // MARK: - Derivation fields the panel renders from

    private func row(_ transforms: [DatasetTransform]) -> EditableSuiteRow {
        EditableSuiteRow(
            name: "cases.csv", url: "#", isTest: false, tier: "support", order: 1,
            dependsOn: [], points: 1, displayName: nil,
            isDataset: true, datasetSampleSize: 25, datasetTransforms: transforms)
    }

    /// The draft rows leave out both notebooks, mark only manifest scripts as
    /// tests, and sort by order and then by name. A support file takes its
    /// zip position as its order, so `data.csv` ties with `a_test.py` at 2. A
    /// mutation run (2026-12-05) found four survivors here, one for each of
    /// these rules: no test had two notebooks, a support file beside a test,
    /// or two rows with the same order.
    @Test func draftRowsHideTheNotebooksAndSortByOrderThenName() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("draft-row-order-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let zipPath = root.appendingPathComponent("setup.zip").path
        try await writeZipFixture(
            at: zipPath,
            entries: [
                ("assignment.ipynb", "{}"), ("solution.ipynb", "{}"), ("a_test.py", "pass"),
                ("data.csv", "id\n1\n"), ("z_test.py", "pass"),
            ])
        let setup = APITestSetup(
            id: "setup_order",
            manifest: """
                {
                  "schemaVersion": 1,
                  "gradingMode": "worker",
                  "requiredFiles": [],
                  "testSuites": [{"tier":"public","script":"z_test.py"}, {"tier":"public","script":"a_test.py"}],
                  "timeLimitSeconds": 10,
                  "makefile": null
                }
                """,
            zipPath: zipPath,
            courseID: UUID())

        let rows = await editableSuiteRowsForSetup(setup)
        #expect(rows.map(\.name) == ["z_test.py", "a_test.py", "data.csv"])
        #expect(rows.map(\.isTest) == [true, true, false])
        #expect(rows.map(\.order) == [1, 2, 2])
    }

    /// With no display name, the name field shows the filename without its
    /// extension. A mutation run (2026-12-05) swapped the ternary that falls
    /// back to the whole name, so the field showed `cases.csv`.
    @Test func aRowWithNoDisplayNameShowsTheFilenameStem() {
        #expect(row([]).displayNameOrStem == "cases")
    }

    @Test func aSingleMissingValuesStepIsEditableAndRendersItsFields() throws {
        let row = row([
            DatasetTransform(kind: .missingValues, columns: ["systolic", "ward"], rate: 0.25)
        ])
        #expect(row.datasetTransformsEditable)
        // Comma-separated, because that is how the field takes them back.
        #expect(row.datasetBlankColumnsOrEmpty == "systolic, ward")
        // Stored as a fraction, shown as the percentage an instructor says.
        #expect(row.datasetBlankPercentText == "25")
    }

    @Test func aSpecWithNoTransformsIsEditableAndRendersEmptyFields() throws {
        #expect(row([]).datasetTransformsEditable)
        #expect(row([]).datasetBlankColumnsOrEmpty.isEmpty)
        #expect(row([]).datasetBlankPercentText.isEmpty)
    }

    /// The panel has fields for one step of one kind. Anything else must render
    /// as not-editable with EMPTY fields — showing half of a two-step spec is
    /// how the next unrelated edit would save over the half not shown.
    @Test func aSpecThePanelCannotRepresentIsNotEditableAndShowsNothing() throws {
        let twoSteps = row([
            DatasetTransform(kind: .missingValues, columns: ["systolic"], rate: 0.25),
            DatasetTransform(kind: .missingValues, columns: ["ward"], rate: 0.5),
        ])
        #expect(!twoSteps.datasetTransformsEditable)
        #expect(twoSteps.datasetBlankColumnsOrEmpty.isEmpty)
        #expect(twoSteps.datasetBlankPercentText.isEmpty)
    }

    @Test func theDerivationFieldsReachTheEncodedRow() throws {
        let encoded = try JSONSerialization.jsonObject(
            with: try JSONEncoder().encode(
                row([DatasetTransform(kind: .missingValues, columns: ["systolic"], rate: 0.1)])))
        let dict = try #require(encoded as? [String: Any])

        #expect(dict["datasetTransformsEditable"] as? Bool == true)
        #expect(dict["datasetBlankColumnsOrEmpty"] as? String == "systolic")
        #expect(dict["datasetBlankPercentText"] as? String == "10")
    }

    // MARK: - One lookup behind both surfaces

    @Test func datasetSpecsByFileKeysEverySpecItsFile() throws {
        let props = try ManifestCodec.decoder.decode(
            TestProperties.self,
            from: Data(
                """
                {"schemaVersion":1,"requiredFiles":[],"testSuites":[],"timeLimitSeconds":10,
                 "makefile":null,
                 "datasets":[{"file":"a.csv","kind":"rowSample","sampleSize":5},
                             {"file":"b.csv","kind":"rowSample"}]}
                """.utf8))

        #expect(props.datasetSpecsByFile["a.csv"]?.sampleSize == 5)
        #expect(props.datasetSpecsByFile["b.csv"]?.sampleSize == nil)
        #expect(props.datasetSpecsByFile["absent.csv"] == nil)
    }
}
