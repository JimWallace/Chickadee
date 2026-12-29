// Tests/APITests/Personalization/GlobalInputsTests.swift
//
// Slice 1 of issue #461 — unit-level coverage for the new pieces:
//   - TestScriptVariablePrepender (raw-script inlining + idempotent re-prepend)
//   - NotebookSubstitution (cell-source rewrites, fenced metadata,
//     placeholder discovery)
//   - TestProperties.globalVariables decode round-trip
//
// Endpoint integration / route-level tests stay in the route test files;
// these focus on the building blocks.
//
// `GlobalInputsServiceValidationTests` covers the refusals in
// `GlobalInputsService` that the MCP tool suite (`UpdateGlobalInputsToolTests`)
// does not reach: the expression-row name checks, a clash with a section
// variable, an undeclared starter-notebook placeholder, the save-time
// evaluation failures (a raising expression, a timeout, an evaluator failure)
// and a manifest that is not JSON. Its `apply` tests check that the full save
// runs each step with the declared language and every section. Each test
// asserts the error case and the words the author reads, not only that the
// line ran.

import ChickadeeTestSupport
import Fluent
import Foundation
import Testing

@testable import APIServer
@testable import Core

@Suite struct GlobalInputsTests {

    // MARK: - TestScriptVariablePrepender

    @Test func prepender_emit_emptyListYieldsEmptyString() {
        #expect(TestScriptVariablePrepender.emit([], language: .python).isEmpty)
    }

    @Test func prepender_emit_singleVariable() {
        let vars = [FamilyVariable(name: "x", value: .int(12))]
        #expect(TestScriptVariablePrepender.emit(vars, language: .python) == "x = 12")
    }

    @Test func prepender_emit_multipleVariablesInOrder() {
        let vars = [
            FamilyVariable(name: "x", value: .int(1)),
            FamilyVariable(name: "y", value: .string("hi")),
        ]
        #expect(TestScriptVariablePrepender.emit(vars, language: .python) == "x = 1\ny = \"hi\"")
    }

    @Test func prepender_emit_emptyYieldsEmpty() {
        #expect(TestScriptVariablePrepender.emit([], language: .python).isEmpty)
    }

    @Test func prepender_emit_rendersDeclarations() {
        let vars = [FamilyVariable(name: "x", value: .int(1))]
        #expect(TestScriptVariablePrepender.emit(vars, language: .python) == "x = 1")
    }

    @Test func prepender_prependToRawScript_emptyVariablesReturnsBodyUnchanged() {
        let body = "import os\nprint('hi')\n"
        #expect(TestScriptVariablePrepender.prependToRawScript(body, variables: [], language: .python) == body)
    }

    @Test func prepender_prependToRawScript_addsBannerAndDecls() {
        let body = "import os\nprint('hi')\n"
        let result = TestScriptVariablePrepender.prependToRawScript(
            body,
            variables: [FamilyVariable(name: "x", value: .int(7))], language: .python
        )
        #expect(result.contains(TestScriptVariablePrepender.rawScriptBannerComment(language: .python)))
        #expect(result.contains("x = 7"))
        #expect(result.contains("import os"))
        // Banner appears before the original body.
        if let bannerRange = result.range(of: TestScriptVariablePrepender.rawScriptBannerComment(language: .python)),
            let importRange = result.range(of: "import os")
        {
            #expect(bannerRange.upperBound < importRange.lowerBound)
        } else {
            Issue.record("Banner or import line not found")
        }
    }

    @Test func prepender_prependToRawScript_preservesShebang() {
        let body = "#!/usr/bin/env python3\nimport os\n"
        let result = TestScriptVariablePrepender.prependToRawScript(
            body,
            variables: [FamilyVariable(name: "x", value: .int(1))], language: .python
        )
        // Shebang must stay on line 1.
        let firstLine = result.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
        #expect(firstLine == "#!/usr/bin/env python3")
        #expect(result.contains("x = 1"))
    }

    @Test func prepender_idempotentReSave() {
        // Save once with x=1, then re-save with x=2.  Result should have
        // exactly one block carrying the new value.
        let body = "import os\nprint('hi')\n"
        let firstPass = TestScriptVariablePrepender.prependToRawScript(
            body,
            variables: [FamilyVariable(name: "x", value: .int(1))], language: .python
        )
        let secondPass = TestScriptVariablePrepender.prependToRawScript(
            firstPass,
            variables: [FamilyVariable(name: "x", value: .int(2))], language: .python
        )
        // Old value gone, new value present, banner appears once.
        #expect(secondPass.contains("x = 1") == false)
        #expect(secondPass.contains("x = 2"))
        let bannerOccurrences =
            secondPass.components(
                separatedBy: TestScriptVariablePrepender.rawScriptBannerComment(language: .python)
            ).count - 1
        #expect(bannerOccurrences == 1, "banner should appear exactly once after re-prepending")
    }

    @Test func prepender_emptyVariablesStripsExistingBlock() {
        let body = "import os\nprint('hi')\n"
        let prepended = TestScriptVariablePrepender.prependToRawScript(
            body,
            variables: [FamilyVariable(name: "x", value: .int(1))], language: .python
        )
        // Caller decides there are no inputs anymore — block should be removed.
        let stripped = TestScriptVariablePrepender.prependToRawScript(
            prepended,
            variables: [], language: .python
        )
        #expect(stripped.contains(TestScriptVariablePrepender.rawScriptBannerComment(language: .python)) == false)
        #expect(stripped.contains("x = 1") == false)
        #expect(stripped.contains("import os"))
    }

    @Test func prepender_applyForRawScript_skipsNonPython() {
        let manifest = TestProperties(
            language: nil,
            globalVariables: [
                FamilyVariable(name: "x", value: .int(1))
            ])
        let body = "echo hi"
        let result = TestScriptVariablePrepender.applyForRawScript(
            filename: "test.sh",
            content: body,
            manifest: manifest
        )
        #expect(result == body)
    }

    @Test func prepender_applyForRawScript_combinesGlobalAndSection() {
        let section = TestSuiteSection(
            id: "sec1", name: "Q1",
            variables: [FamilyVariable(name: "s", value: .int(99))]
        )
        let entry = TestSuiteEntry(tier: .pub, script: "t.py", sectionID: "sec1")
        let manifest = TestProperties(
            testSuites: [entry],
            language: nil,
            sections: [section],
            globalVariables: [FamilyVariable(name: "g", value: .int(7))]
        )
        let result = TestScriptVariablePrepender.applyForRawScript(
            filename: "t.py",
            content: "print('hi')",
            manifest: manifest
        )
        #expect(result.contains("g = 7"))
        #expect(result.contains("s = 99"))
        // Global appears before section (broader scope first).
        if let g = result.range(of: "g = 7"),
            let s = result.range(of: "s = 99")
        {
            #expect(g.lowerBound < s.lowerBound)
        }
    }

    // MARK: - NotebookSubstitution

    private func minimalNotebook(cellSources: [String]) throws -> Data {
        let cells: [[String: Any]] = cellSources.map { src in
            [
                "cell_type": "code",
                "source": src,
                "metadata": [String: Any](),
                "execution_count": NSNull(),
                "outputs": [Any](),
            ]
        }
        let nb: [String: Any] = [
            "cells": cells,
            "metadata": ["kernelspec": ["name": "python3", "display_name": "Python 3"]],
            "nbformat": 4,
            "nbformat_minor": 5,
        ]
        return try JSONSerialization.data(withJSONObject: nb)
    }

    @Test func substitution_replacesPlaceholderInCodeCell() throws {
        // Instructor writes `ciphertext = {{ciphertext}}` (no quotes
        // around the marker — the substituted value IS a Python literal,
        // i.e. `repr("Khoor")` = `'"Khoor"'`).  Mirrors the design doc's
        // contract: substitution drops a `repr()` directly into Python
        // source.
        let data = try minimalNotebook(cellSources: ["ciphertext = {{ciphertext}}"])
        let result = try NotebookSubstitution.apply(
            notebookData: data,
            substitutions: ["ciphertext": "\"Khoor\""],
            strict: true
        )
        guard let nb = try JSONSerialization.jsonObject(with: result) as? [String: Any],
            let cells = nb["cells"] as? [[String: Any]],
            let source = cells.first?["source"] as? String
        else {
            Issue.record("Unexpected notebook shape")
            return
        }
        #expect(source == "ciphertext = \"Khoor\"")
    }

    @Test func substitution_tagsRewrittenCellWithFencedMetadata() throws {
        let data = try minimalNotebook(cellSources: ["x = \"{{name}}\""])
        let result = try NotebookSubstitution.apply(
            notebookData: data,
            substitutions: ["name": "\"Alice\""],
            strict: false
        )
        guard let nb = try JSONSerialization.jsonObject(with: result) as? [String: Any],
            let cells = nb["cells"] as? [[String: Any]],
            let metadata = cells.first?["metadata"] as? [String: Any]
        else {
            Issue.record("Unexpected notebook shape")
            return
        }
        #expect(metadata[NotebookSubstitution.fencedCellMetadataKey] as? String == "name")
    }

    @Test func substitution_strictThrowsOnUnknown() throws {
        let data = try minimalNotebook(cellSources: ["x = \"{{nope}}\""])
        #expect {
            try NotebookSubstitution.apply(
                notebookData: data,
                substitutions: [:],
                strict: true
            )
        } throws: { error in
            if case NotebookSubstitutionError.unknownPlaceholder(let name) = error {
                return name == "nope"
            }
            return false
        }
    }

    @Test func substitution_nonStrictLeavesUnknownAlone() throws {
        let data = try minimalNotebook(cellSources: ["x = \"{{nope}}\""])
        let result = try NotebookSubstitution.apply(
            notebookData: data,
            substitutions: [:],
            strict: false
        )
        guard let nb = try JSONSerialization.jsonObject(with: result) as? [String: Any],
            let cells = nb["cells"] as? [[String: Any]],
            let source = cells.first?["source"] as? String
        else {
            Issue.record("Unexpected notebook shape")
            return
        }
        #expect(source == "x = \"{{nope}}\"")
    }

    @Test func substitution_skipsMarkdownCells() throws {
        // Build a notebook with a markdown cell containing {{name}}.
        let nb: [String: Any] = [
            "cells": [
                [
                    "cell_type": "markdown",
                    "source": "Welcome {{name}}",
                    "metadata": [String: Any](),
                ]
            ],
            "metadata": [:],
            "nbformat": 4,
            "nbformat_minor": 5,
        ]
        let data = try JSONSerialization.data(withJSONObject: nb)
        let result = try NotebookSubstitution.apply(
            notebookData: data,
            substitutions: ["name": "\"Alice\""],
            strict: true
        )
        guard let nb2 = try JSONSerialization.jsonObject(with: result) as? [String: Any],
            let cells = nb2["cells"] as? [[String: Any]],
            let source = cells.first?["source"] as? String
        else {
            Issue.record("Unexpected notebook shape")
            return
        }
        #expect(source == "Welcome {{name}}")
    }

    @Test func substitution_placeholderNamesReturnsSortedDedupedNames() throws {
        let data = try minimalNotebook(cellSources: [
            "a = \"{{name}}\"",
            "b = {{shift}} + {{name}}",
        ])
        #expect(NotebookSubstitution.placeholderNames(in: data) == ["name", "shift"])
    }

    @Test func substitution_multiplePlaceholdersInOneCell() throws {
        let data = try minimalNotebook(cellSources: ["pair = ({{a}}, {{b}})"])
        let result = try NotebookSubstitution.apply(
            notebookData: data,
            substitutions: ["a": "1", "b": "2"],
            strict: true
        )
        guard let nb = try JSONSerialization.jsonObject(with: result) as? [String: Any],
            let cells = nb["cells"] as? [[String: Any]],
            let source = cells.first?["source"] as? String
        else {
            Issue.record("Unexpected notebook shape")
            return
        }
        #expect(source == "pair = (1, 2)")
    }

    @Test func substitution_arrayShapeSourcePreserved() throws {
        // nbformat's source-as-array shape: ["line1\n", "line2"].
        let nb: [String: Any] = [
            "cells": [
                [
                    "cell_type": "code",
                    "source": ["x = \"{{name}}\"\n", "y = 1"],
                    "metadata": [String: Any](),
                ]
            ],
            "metadata": [:],
            "nbformat": 4,
            "nbformat_minor": 5,
        ]
        let data = try JSONSerialization.data(withJSONObject: nb)
        let result = try NotebookSubstitution.apply(
            notebookData: data,
            substitutions: ["name": "\"Alice\""],
            strict: true
        )
        guard let nb2 = try JSONSerialization.jsonObject(with: result) as? [String: Any],
            let cells = nb2["cells"] as? [[String: Any]],
            let source = cells.first?["source"] as? [String]
        else {
            Issue.record("Expected array source shape preserved")
            return
        }
        // Source should still be an array, with substitution applied.
        #expect(source.joined().contains("Alice"))
    }

    // MARK: - TestProperties.globalVariables round-trip

    @Test func testProperties_globalVariablesRoundTrip() throws {
        let props = TestProperties(
            language: nil,
            globalVariables: [
                FamilyVariable(name: "quotes", value: .array([.string("hi"), .string("hi")])),
                FamilyVariable(name: "n", value: .int(42)),
            ]
        )
        let data = try JSONEncoder().encode(props)
        let decoded = try JSONDecoder().decode(TestProperties.self, from: data)
        #expect(decoded.globalVariables.count == 2)
        #expect(decoded.globalVariables[0].name == "quotes")
        #expect(decoded.globalVariables[1].name == "n")
    }

    @Test func testProperties_missingGlobalVariablesDecodesAsEmpty() throws {
        let json = Data(
            #"""
            {"schemaVersion":1,"testSuites":[],"timeLimitSeconds":10}
            """#.utf8)
        let decoded = try JSONDecoder().decode(TestProperties.self, from: json)
        #expect(decoded.globalVariables.isEmpty)
    }

    @Test func testProperties_runnerSanitizedPreservesGlobalVariables() {
        let props = TestProperties(
            language: nil,
            globalVariables: [FamilyVariable(name: "x", value: .int(1))]
        )
        let sanitized = props.runnerManifest().testProperties
        #expect(sanitized.globalVariables.count == 1)
        #expect(sanitized.globalVariables[0].name == "x")
    }

    // MARK: - A pattern-family argument may reference a global input

    @Test func validator_acceptsGlobalVariableArgRef() throws {
        let family = PatternFamily(
            id: "greet", name: "Greeting", kind: .boundaryEquality,
            functionName: "greet", paramNames: ["name"],
            defaults: PatternDefaults(tier: .pub, points: 1, hint: nil),
            cases: [
                PatternCase(
                    key: "01", label: "uses global roster name",
                    args: [.string("placeholder")], expected: .string("hi"),
                    argVarRefs: ["roster_name"])
            ]
        )

        // Rejected when the referenced name is not a known family, section or
        // global variable.
        #expect(throws: (any Error).self) {
            try validatePatternFamilies([family], testSuites: [], language: .python)
        }
        // Accepted once it is declared as an assignment-scope global input,
        // which is what the renderer actually puts in scope.
        #expect(throws: Never.self) {
            try validatePatternFamilies(
                [family], testSuites: [], language: .python, globalVariableNames: ["roster_name"])
        }
    }
}

// MARK: - Service validation

@Suite(.serialized, .timeLimit(.minutes(3))) struct GlobalInputsServiceValidationTests {

    // MARK: - Helpers

    /// The `unprocessable` reason that `body` throws, or nil when it throws
    /// nothing. Any other error fails the test.
    private func unprocessableReason(_ body: () async throws -> Void) async throws -> String? {
        do {
            try await body()
            return nil
        } catch AppError.unprocessable(let reason) {
            return reason
        }
    }

    private func expression(_ name: String, _ body: String) -> PersonalizationExpression {
        PersonalizationExpression(name: name, expression: body)
    }

    // MARK: - validateNames (pure)

    @Test func aRepeatedLiteralNameIsRefused() async throws {
        let reason = try await unprocessableReason {
            _ = try GlobalInputsService.validateNames(
                variables: [FamilyVariable(name: "k", value: .int(1)), FamilyVariable(name: "k", value: .int(2))],
                expressions: [], language: .python)
        }
        #expect(reason == "Duplicate global input name 'k'.")
    }

    @Test func anExpressionNameThatIsNotAnIdentifierIsRefused() async throws {
        let reason = try await unprocessableReason {
            _ = try GlobalInputsService.validateNames(
                variables: [], expressions: [expression("2fast", "seed")], language: .python)
        }
        #expect(reason?.hasPrefix("Global expression name '2fast' is not valid here") == true)
    }

    @Test func anExpressionCannotTakeTheReservedSeedName() async throws {
        let reason = try await unprocessableReason {
            _ = try GlobalInputsService.validateNames(
                variables: [], expressions: [expression("seed", "1")], language: .python)
        }
        #expect(reason?.contains("reserved for Chickadee's personalization seed") == true)
    }

    @Test(arguments: ["", "   ", "\n\t"])
    func anExpressionWithAnEmptyBodyIsRefused(_ body: String) async throws {
        let reason = try await unprocessableReason {
            _ = try GlobalInputsService.validateNames(
                variables: [], expressions: [expression("shift", body)], language: .python)
        }
        #expect(reason?.hasPrefix("Global expression 'shift' has an empty body.") == true)
    }

    @Test func twoExpressionsWithOneNameAreRefused() async throws {
        let reason = try await unprocessableReason {
            _ = try GlobalInputsService.validateNames(
                variables: [], expressions: [expression("x", "seed"), expression("x", "seed + 1")],
                language: .python)
        }
        #expect(reason?.hasPrefix("Duplicate global input name 'x'.") == true)
        #expect(reason?.contains("unique across literal values and expressions") == true)
    }

    @Test func distinctValidNamesAreAllReturned() throws {
        let names = try GlobalInputsService.validateNames(
            variables: [FamilyVariable(name: "lo", value: .int(1))],
            expressions: [expression("hi", "lo + seed % 5")], language: .python)
        #expect(names == ["lo", "hi"])
    }

    // MARK: - validateAgainstSections (pure)

    @Test func aGlobalNameThatASectionUsesIsRefused() async throws {
        let manifest = TestProperties(
            language: .python,
            sections: [
                TestSuiteSection(id: "s1", name: "Question 1", variables: [FamilyVariable(name: "n", value: .int(3))])
            ])
        let reason = try await unprocessableReason {
            try GlobalInputsService.validateAgainstSections(seenNames: ["n"], manifest: manifest)
        }
        #expect(reason?.hasPrefix("Global input name 'n' is already used by section 'Question 1'.") == true)
    }

    @Test func namesThatNoSectionUsesPass() throws {
        let manifest = TestProperties(
            language: .python,
            sections: [TestSuiteSection(id: "s1", name: "Q1", variables: [FamilyVariable(name: "n", value: .int(3))])])
        try GlobalInputsService.validateAgainstSections(seenNames: ["m"], manifest: manifest)
    }

    // MARK: - Starter-notebook placeholders (needs the zip tools)

    @Test(.requiresZipTools) func anUndeclaredStarterPlaceholderIsRefused() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("gis-placeholder-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let zipPath = directory.appendingPathComponent("setup.zip").path
        let notebook = """
            {"nbformat":4,"nbformat_minor":5,"metadata":{},"cells":[\
            {"cell_type":"code","source":["x = {{declared}} + {{missing}}"],"metadata":{},"outputs":[],"execution_count":null}]}
            """
        try await writeZipFixture(at: zipPath, entries: [("starter.ipynb", notebook)])
        let setup = APITestSetup(id: "gis_starter", manifest: "{}", zipPath: zipPath, courseID: UUID())
        let manifest = TestProperties(starterNotebook: "starter.ipynb", language: .python)

        let reason = try await unprocessableReason {
            try await GlobalInputsService.validateStarterNotebookPlaceholders(
                seenNames: ["declared"], manifest: manifest, setup: setup)
        }
        #expect(reason?.hasPrefix("Starter notebook references unknown placeholder(s): {{missing}}.") == true)

        // Declaring the second name clears the refusal.
        try await GlobalInputsService.validateStarterNotebookPlaceholders(
            seenNames: ["declared", "missing"], manifest: manifest, setup: setup)
    }

    // MARK: - apply (database, setup zip)

    /// Runs `apply` on a fresh assignment whose manifest is `properties`, as an
    /// enrolled instructor. When `zipEntries` is not empty, the setup zip holds
    /// those entries. Returns the stored global inputs after the save.
    private func apply(
        _ inputs: GlobalInputsService.Inputs,
        properties: TestProperties,
        zipEntries: [(String, String)] = []
    ) async throws -> GlobalInputsService.Result {
        var saved: GlobalInputsService.Result?
        try await withTestApp { app in
            let scenario = try await TestScenario.make(
                on: app, setupID: "gis_apply", properties: properties, withNotebook: false)
            let userID = try await scenario.enroll("gis_apply_author", role: "instructor", on: app)
            if !zipEntries.isEmpty {
                try await writeZipFixture(at: scenario.setup.zipPath, entries: zipEntries)
            }
            _ = try await GlobalInputsService.apply(
                setup: scenario.setup,
                assignment: scenario.assignment,
                actingUserID: userID,
                inputs: inputs,
                testSetupsDirectory: app.testSetupsDirectory,
                pools: .init(content: app.db, seed: app.db))
            let stored = try #require(try await APITestSetup.find("gis_apply", on: app.db))
            saved = try GlobalInputsService.current(setup: stored)
        }
        return try #require(saved)
    }

    /// `apply` checks the names with the identifier rules of the declared
    /// language. `_x` is not a valid R name, and the cross-language rule that
    /// an undeclared assignment uses accepts it.
    @Test func applyChecksNamesWithTheDeclaredLanguage() async throws {
        let reason = try await unprocessableReason {
            _ = try await apply(
                .init(variables: [FamilyVariable(name: "_x", value: .int(3))], expressions: []),
                properties: TestProperties(language: .r))
        }
        #expect(reason == "Global variable name '_x' is not valid here — expected a valid R name.")
    }

    /// `apply` refuses a global name that a section uses, in any section, not
    /// only the first.
    @Test func applyRefusesANameThatALaterSectionUses() async throws {
        let properties = TestProperties(
            language: .python,
            sections: [
                TestSuiteSection(id: "s1", name: "Q1", variables: [FamilyVariable(name: "a", value: .int(1))]),
                TestSuiteSection(id: "s2", name: "Q2", variables: [FamilyVariable(name: "n", value: .int(3))]),
            ])
        let reason = try await unprocessableReason {
            _ = try await apply(
                .init(variables: [FamilyVariable(name: "n", value: .int(4))], expressions: []),
                properties: properties)
        }
        #expect(reason?.hasPrefix("Global input name 'n' is already used by section 'Q2'.") == true)
    }

    /// `apply` scans the starter notebook. A placeholder that names a section
    /// variable is declared; a placeholder that names nothing is refused.
    @Test(.requiresZipTools) func applyScansTheStarterNotebookWithTheSectionNames() async throws {
        let notebook = """
            {"nbformat":4,"nbformat_minor":5,"metadata":{},"cells":[\
            {"cell_type":"code","source":["x = {{lo}} + {{hi}}"],"metadata":{},"outputs":[],"execution_count":null}]}
            """
        let properties = TestProperties(
            starterNotebook: "starter.ipynb",
            language: .python,
            sections: [TestSuiteSection(id: "s1", name: "Q1", variables: [FamilyVariable(name: "lo", value: .int(1))])])
        let entries = [("starter.ipynb", notebook)]

        let accepted = GlobalInputsService.Inputs(
            variables: [FamilyVariable(name: "hi", value: .int(2))], expressions: [])
        let saved = try await apply(accepted, properties: properties, zipEntries: entries)
        #expect(saved.variables == accepted.variables)

        let reason = try await unprocessableReason {
            _ = try await apply(
                .init(variables: [FamilyVariable(name: "other", value: .int(2))], expressions: []),
                properties: properties, zipEntries: entries)
        }
        #expect(reason?.hasPrefix("Starter notebook references unknown placeholder(s): {{hi}}.") == true)
    }

    /// Literal values are not source code, so an assignment that declares no
    /// language may save them, also when an acting user is known.
    @Test func literalValuesNeedNoLanguage() async throws {
        let inputs = GlobalInputsService.Inputs(
            variables: [FamilyVariable(name: "cap", value: .int(5))], expressions: [])
        let saved = try await apply(inputs, properties: TestProperties(language: nil))
        #expect(saved.variables == inputs.variables)
    }

    // MARK: - Manifest decode

    @Test func currentRefusesAManifestThatIsNotJSON() throws {
        let setup = APITestSetup(id: "gis_bad", manifest: "{not json", zipPath: "/nonexistent.zip", courseID: UUID())
        #expect {
            _ = try GlobalInputsService.current(setup: setup)
        } throws: { error in
            guard case AppError.internalFailure(let reason) = error else { return false }
            return reason == "Manifest is not valid JSON."
        }
    }

    // MARK: - Save-time evaluation (Python driver, database for the seed)

    /// Runs the save-time evaluation as an enrolled instructor. The manifest
    /// declares Python unless `declaresPython` is false. `supportFiles` are
    /// written to the setup's `shared/<setup id>/` directory first.
    private func evaluate(
        _ expressions: [PersonalizationExpression],
        variables: [FamilyVariable] = [],
        sections: [TestSuiteSection] = [],
        declaresPython: Bool = true,
        supportFiles: [(String, String)] = []
    ) async throws {
        try await withTestApp { app in
            let scenario = try await TestScenario.make(
                on: app, setupID: "gis_eval", manifest: TestManifests.pythonDeclaredEmpty, withNotebook: false)
            let userID = try await scenario.enroll("gis_author", role: "instructor", on: app)
            let sharedDirectory = app.testSetupsDirectory + "shared/gis_eval/"
            for (name, contents) in supportFiles {
                try FileManager.default.createDirectory(atPath: sharedDirectory, withIntermediateDirectories: true)
                try contents.write(toFile: sharedDirectory + name, atomically: true, encoding: .utf8)
            }
            try await GlobalInputsService.evaluateForActingSeed(
                actingUserID: userID,
                assignment: scenario.assignment,
                manifest: TestProperties(language: declaresPython ? .python : nil, sections: sections),
                inputs: .init(variables: variables, expressions: expressions),
                testSetupsDirectory: app.testSetupsDirectory,
                seedDB: app.db)
        }
    }

    /// A global literal is in scope for a global expression at save time.
    @Test(.requiresPython3) func anExpressionMayReadAGlobalLiteral() async throws {
        try await evaluate([expression("hi", "lo + 1")], variables: [FamilyVariable(name: "lo", value: .int(7))])
    }

    /// The evaluation runs with the setup's `shared/<setup id>/` support
    /// files, so an expression may import a support module.
    @Test(.requiresPython3) func anExpressionMayImportASupportModule() async throws {
        try await evaluate(
            [expression("k", "__import__('gis_helper').K + 1")], supportFiles: [("gis_helper.py", "K = 41\n")])
    }

    /// An expression is source code, so an assignment that declares no
    /// language refuses it. It is not evaluated as Python.
    @Test func anExpressionNeedsADeclaredLanguage() async throws {
        let reason = try await unprocessableReason {
            try await evaluate([expression("k", "seed % 2")], declaresPython: false)
        }
        #expect(reason == undeclaredLanguageExpressionMessage)
    }

    /// A section variable is in scope for a global expression at save time,
    /// as it is when a student first opens the notebook.
    @Test(.requiresPython3) func anExpressionMayReadASectionVariable() async throws {
        try await evaluate(
            [expression("hi", "lo + 1")],
            sections: [TestSuiteSection(id: "s1", name: "Q1", variables: [FamilyVariable(name: "lo", value: .int(7))])])
    }

    @Test(.requiresPython3) func aRaisingExpressionNamesTheFailure() async throws {
        let reason = try await unprocessableReason {
            try await evaluate([expression("boom", "1 / 0")])
        }
        let text = try #require(reason)
        #expect(text.hasPrefix("One of your expressions failed to evaluate:"))
        #expect(text.contains("ZeroDivisionError"))
        #expect(text.hasSuffix("Fix the expression(s) and save again."))
    }

    @Test(.requiresPython3) func aSlowExpressionTimesOut() async throws {
        let limit = PersonalizationEvaluator.defaultTimeoutSeconds(for: .python)
        let reason = try await unprocessableReason {
            try await evaluate([expression("slow", "__import__('time').sleep(\(limit * 4))")])
        }
        #expect(reason?.hasPrefix("Expression evaluation timed out (>\(limit)s).") == true)
    }

    /// A driver that exits 0 without its JSON line is not the author's syntax
    /// error, so it is an internal failure, not a validation refusal.
    @Test(.requiresPython3) func aDriverWithNoOutputIsAnInternalFailure() async throws {
        await #expect {
            try await evaluate([expression("quiet", "__import__('os')._exit(0)")])
        } throws: { error in
            guard case AppError.internalFailure(let reason) = error else { return false }
            return reason.hasPrefix("Expression evaluator failed:")
        }
    }
}
