// Tests/APITests/Assignments/ManifestJSONFallbackTests.swift
//
// The manifest helpers in `ManifestJSON.swift` read a stored manifest string
// and either answer a question about it or rebuild it. Two kinds of path had
// no test: a stored manifest that does not decode, and a mode string that is
// not a `GradingMode` or a `SubmissionMode`. An unreadable manifest must give
// the "nothing here" answer and never a rebuilt manifest. An unknown mode must
// be refused by name, not stored.
//
// The suite also pins two lookups whose mutants survived a mutation run
// (2026-12-09): the family id of the entry with the given name, and the
// families and checks that no generated entry names, which the rebuild must
// keep.

import Core
import Testing

@testable import APIServer

@Suite struct ManifestJSONFallbackTests {

    private let unreadable = "{ this is not a manifest"

    private func entry(_ script: String) -> ConfiguredSuiteEntry {
        ConfiguredSuiteEntry(
            script: script, tier: "public", order: 1, dependsOn: [], points: 1, displayName: nil)
    }

    /// The name and reason of an `AppError.invalidParameter`, or nil for any
    /// other error.
    private func invalidParameter(_ error: any Error) -> (name: String, reason: String)? {
        guard case .invalidParameter(let name, let reason) = error as? AppError else { return nil }
        return (name, reason)
    }

    // MARK: - A manifest that does not decode

    @Test func anUnreadableManifestAnswersEveryQueryWithItsEmptyValue() throws {
        #expect(manifestDependents(manifestJSON: unreadable, filename: "a.py").isEmpty)
        #expect(generatedByFamilyID(manifestJSON: unreadable, filename: "a.py") == nil)
        #expect(try setupHasAnyTestEntries(manifestJSON: unreadable) == false)
    }

    @Test func anUnreadableManifestIsNotRebuilt() {
        // Nil, not a fresh manifest: a rebuild from nothing would drop every
        // field the stored manifest held.
        #expect(updateManifestAddingScript(manifestJSON: unreadable, entry: entry("a.py")) == nil)
        #expect(updateManifestRemovingScript(manifestJSON: unreadable, filename: "a.py") == nil)
    }

    @Test func aReadableManifestIsRebuilt() throws {
        let manifest = try makeWorkerManifestJSON(testSuites: [entry("a.py")], includeMakefile: false, language: nil)
        #expect(try setupHasAnyTestEntries(manifestJSON: manifest))

        let added = try #require(updateManifestAddingScript(manifestJSON: manifest, entry: entry("b.py")))
        #expect(decodeManifest(fromJSON: added)?.testSuites.map(\.script) == ["a.py", "b.py"])

        let removed = try #require(updateManifestRemovingScript(manifestJSON: manifest, filename: "a.py"))
        #expect(try setupHasAnyTestEntries(manifestJSON: removed) == false)
    }

    // MARK: - Unknown modes

    @Test func anUnknownGradingModeIsRefusedByName() throws {
        let error = #expect(throws: (any Error).self) {
            try makeWorkerManifestJSON(
                testSuites: [], includeMakefile: false, gradingMode: "server", language: nil)
        }
        let refusal = try #require(error.flatMap(invalidParameter))
        #expect(refusal.name == "gradingMode")
        #expect(refusal.reason == "Unknown grading mode \"server\".")
    }

    @Test func anUnknownSubmissionModeIsRefusedByName() throws {
        let error = #expect(throws: (any Error).self) {
            try makeWorkerManifestJSON(
                testSuites: [], includeMakefile: false, submissionMode: "both", language: nil)
        }
        let refusal = try #require(error.flatMap(invalidParameter))
        #expect(refusal.name == "submissionMode")
        #expect(refusal.reason == "Unknown submission mode \"both\".")
    }

    @Test func everyKnownModeIsAccepted() throws {
        for grading in GradingMode.allCases {
            for submission in SubmissionMode.allCases {
                let json = try makeWorkerManifestJSON(
                    testSuites: [], includeMakefile: false, gradingMode: grading.rawValue,
                    submissionMode: submission.rawValue, language: nil)
                let props = try #require(decodeManifest(fromJSON: json))
                #expect(props.gradingMode == grading)
                #expect(props.submissionMode == submission)
            }
        }
    }

    // MARK: - Rebuilding a draft

    @Test func aDraftRebuildRefusesAnUnknownGradingModeForANotebookLanguage() throws {
        let draft = try #require(
            decodeManifest(
                fromJSON: try makeWorkerManifestJSON(testSuites: [], includeMakefile: false, language: .python)))
        let error = #expect(throws: (any Error).self) {
            try rebuildDraftManifestJSON(
                draft, testSuites: [], includeMakefile: false, gradingMode: "server",
                starterNotebook: "assignment.ipynb")
        }
        let refusal = try #require(error.flatMap(invalidParameter))
        #expect(refusal.name == "gradingMode")
    }

    @Test func aDraftRebuildForAnUploadOnlyLanguageIgnoresTheGradingModeField() throws {
        // An upload-only language is always graded by the worker, so the form's
        // grading mode is not read and a bad value is not an error.
        let draft = try #require(
            decodeManifest(
                fromJSON: try makeWorkerManifestJSON(
                    testSuites: [], includeMakefile: false, submissionMode: "uploadOnly", language: .cpp)))
        let json = try rebuildDraftManifestJSON(
            draft, testSuites: [], includeMakefile: false, gradingMode: "server",
            starterNotebook: "assignment.ipynb")
        let props = try #require(decodeManifest(fromJSON: json))
        #expect(props.gradingMode == .worker)
        #expect(props.submissionMode == .uploadOnly)
        #expect(props.language == .cpp)
    }

    // MARK: - Lookups and rebuilds of a readable manifest

    @Test func theFamilyIDComesFromTheEntryWithTheGivenName() throws {
        let manifest = try makeWorkerManifestJSON(
            testSuites: [
                entry("a.py"),
                ConfiguredSuiteEntry(
                    script: "fam_01.py", tier: "public", order: 2, dependsOn: [], points: 1,
                    displayName: nil, generatedBy: "fam"),
            ],
            includeMakefile: false, language: nil)
        #expect(generatedByFamilyID(manifestJSON: manifest, filename: "fam_01.py") == "fam")
        // The hand-written entry has no family, although another entry does.
        #expect(generatedByFamilyID(manifestJSON: manifest, filename: "a.py") == nil)
        #expect(generatedByFamilyID(manifestJSON: manifest, filename: "missing.py") == nil)
    }

    @Test func aFamilyOrCheckWithNoGeneratedEntryIsKept() throws {
        // A family or check with no enabled case writes no script, so no
        // suite entry names it. The rebuild must still keep it, after the
        // ones that an entry names.
        func family(_ id: String) -> PatternFamily {
            PatternFamily(
                id: id, name: id, kind: .boundaryEquality, functionName: "f",
                paramNames: ["x"],
                cases: [PatternCase(key: "01", label: "one", args: [.int(1)], expected: .int(1))])
        }
        func check(_ id: String) -> NotebookCheck {
            NotebookCheck(id: id, kind: .variableExists, variable: "x")
        }
        let manifest = try makeWorkerManifestJSON(
            testSuites: [
                ConfiguredSuiteEntry(
                    script: "named_01.py", tier: "public", order: 1, dependsOn: [], points: 1,
                    displayName: nil, generatedBy: "named"),
                ConfiguredSuiteEntry(
                    script: "named_chk.py", tier: "public", order: 2, dependsOn: [], points: 1,
                    displayName: nil, generatedByCheck: "named_chk"),
            ],
            includeMakefile: false,
            patternFamilies: [family("unnamed"), family("named")],
            notebookChecks: [check("unnamed_chk"), check("named_chk")],
            language: nil)
        let props = try #require(decodeManifest(fromJSON: manifest))
        #expect(props.patternFamilies.map(\.id) == ["named", "unnamed"])
        #expect(props.notebookChecks.map(\.id) == ["named_chk", "unnamed_chk"])
    }
}
