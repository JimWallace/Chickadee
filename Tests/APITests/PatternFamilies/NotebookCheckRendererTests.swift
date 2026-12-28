// Tests/APITests/PatternFamilies/NotebookCheckRendererTests.swift
//
// The Python notebook-check renderers, for the inputs that the golden
// fixtures in `GeneratedSourceGoldenTests` do not reach: an expected array
// that holds an infinity, a `cellContains` check with a `mustDifferFrom`
// text, and an `astStructure` check that lists constructs. The golden
// fixtures name every check, so the default labels, the tolerances, a
// `minFigures` count and a regex `cellContains` are pinned here too, with the
// metadata that `renderNotebookCheck` puts on each script and its sidecar
// files (the sidecar test renders R too). The R source has its own suite
// (`NotebookCheckRendererRTests`).

import Core
import Testing

@testable import APIServer

@Suite struct NotebookCheckRendererTests {

    /// Swift prints an infinity as `inf`, which is an undefined name in
    /// Python, so each infinity gets the `float("inf")` spelling with its sign.
    @Test func numericArrayCloseSpellsInfinitiesForPython() {
        let check = NotebookCheck(
            id: "arr", kind: .numericArrayClose, variable: "xs",
            expectedArray: [1.5, .infinity, -.infinity, .nan])
        let source = renderNotebookCheck(check, language: .python).script.source

        #expect(source.contains(#"[1.5, float("inf"), float("-inf"), float("nan")]"#))
        #expect(!source.contains("[1.5, inf"))
    }

    /// A `mustDifferFrom` text is embedded as an escaped Python string, so
    /// the starter's own placeholder cannot pass the check.
    @Test func cellContainsEmbedsTheMustDifferFromText() {
        let check = NotebookCheck(
            id: "cc", kind: .cellContains, containsText: "plt.plot", mustDifferFrom: #"x = "TODO""#)
        let source = renderNotebookCheck(check, language: .python).script.source

        #expect(source.contains(#"needle = "plt.plot""#))
        #expect(source.contains(#"must_differ_from = "x = \"TODO\"""#))
        #expect(!source.contains("must_differ_from = None"))
    }

    /// Each required construct becomes one escaped string in the `required`
    /// list, in the order the author gave them.
    @Test func astStructureListsTheRequiredConstructsInOrder() {
        let check = NotebookCheck(
            id: "ast", kind: .astStructure, requiredConstructs: ["for_loop", "function_def", #"call:"print""#])
        let source = renderNotebookCheck(check, language: .python).script.source

        #expect(source.contains(#"required = ["for_loop", "function_def", "call:\"print\""]"#))
    }

    // MARK: - Default labels

    /// A check without a name gets the default label, as its display name
    /// and in the header comment of the generated script.
    @Test func numericArrayCloseDefaultLabelNamesTheVariable() {
        let named = NotebookCheck(id: "arr", kind: .numericArrayClose, variable: "xs", expectedArray: [1])
        let unnamed = NotebookCheck(id: "arr", kind: .numericArrayClose, expectedArray: [1])
        let script = renderNotebookCheck(named, language: .python).script

        #expect(script.displayName == "xs matches expected (numeric tolerance)")
        #expect(script.source.contains("# Test: xs matches expected (numeric tolerance)\n"))
        #expect(
            renderNotebookCheck(unnamed, language: .python).script.displayName
                == "array matches expected (numeric tolerance)")
    }

    @Test(arguments: [
        (nil, "Notebook produces ≥ 1 figure"), (1, "Notebook produces ≥ 1 figure"),
        (3, "Notebook produces ≥ 3 figures"),
    ])
    func figureCountDefaultLabelStatesTheMinimum(minFigures: Int?, label: String) {
        let check = NotebookCheck(id: "figs", kind: .figureCount, minFigures: minFigures)
        let script = renderNotebookCheck(check, language: .python).script

        #expect(script.displayName == label)
        #expect(script.source.contains("# Test: \(label)\n"))
    }

    /// A needle of up to 30 characters is shown whole. A longer one is cut to
    /// its first 27 characters and an ellipsis, so the preview stays 30 wide.
    @Test(arguments: [
        (String(repeating: "a", count: 29), "Notebook contains `\(String(repeating: "a", count: 29))`"),
        (String(repeating: "b", count: 30), "Notebook contains `\(String(repeating: "b", count: 30))`"),
        ("0123456789012345678901234567890", "Notebook contains `012345678901234567890123456...`"),
    ])
    func cellContainsDefaultLabelShortensALongNeedle(needle: String, label: String) {
        let check = NotebookCheck(id: "cc", kind: .cellContains, containsText: needle)

        #expect(renderNotebookCheck(check, language: .python).script.displayName == label)
    }

    // MARK: - Rendered source

    /// Without a variable the script reads one named `array`, the name the
    /// default label uses.
    @Test func numericArrayCloseWithoutAVariableReadsArray() {
        let check = NotebookCheck(id: "arr", name: "Arr", kind: .numericArrayClose, expectedArray: [1])
        let source = renderNotebookCheck(check, language: .python).script.source

        #expect(source.contains(#"variable_name = "array""#))
    }

    /// Each tolerance goes to `assert_allclose` under its own keyword, `rtol`
    /// before `atol`, one argument a line. A tolerance that is not set is
    /// left out, so numpy applies its own default.
    @Test func numericArrayClosePassesEachToleranceByName() {
        let both = NotebookCheck(
            id: "arr", name: "Arr", kind: .numericArrayClose, variable: "xs", rtol: 0.25, atol: 0.5,
            expectedArray: [1])
        let atolOnly = NotebookCheck(
            id: "arr", name: "Arr", kind: .numericArrayClose, variable: "xs", atol: 0.5, expectedArray: [1])
        let bothSource = renderNotebookCheck(both, language: .python).script.source
        let atolSource = renderNotebookCheck(atolOnly, language: .python).script.source

        #expect(bothSource.contains("expected,\n            rtol=0.25,\n            atol=0.5\n    )"))
        #expect(atolSource.contains("expected,\n            atol=0.5\n    )"))
        #expect(!atolSource.contains("rtol="))
    }

    /// The variable name is embedded as an escaped Python string.
    @Test func numericArrayCloseEscapesTheVariableName() {
        let check = NotebookCheck(
            id: "arr", name: "Arr", kind: .numericArrayClose, variable: #"a"b"#, expectedArray: [1])
        let source = renderNotebookCheck(check, language: .python).script.source

        #expect(source.contains(#"variable_name = "a\"b""#))
    }

    @Test func figureCountUsesTheMinimumOfTheCheck() {
        let check = NotebookCheck(id: "figs", name: "Figs", kind: .figureCount, minFigures: 3)
        let source = renderNotebookCheck(check, language: .python).script.source

        #expect(source.contains("\nminimum = 3\n"))
    }

    /// A regex needle is searched for anywhere in a cell (`re.search`), not
    /// only at its start, and its text is embedded as an escaped Python string.
    @Test func cellContainsSearchesWithARegex() {
        let check = NotebookCheck(
            id: "cc", name: "CC", kind: .cellContains, containsText: #"print\("x"\)"#, regex: true)
        let source = renderNotebookCheck(check, language: .python).script.source

        #expect(source.contains("    if re.search(needle, src) is not None:\n"))
        #expect(!source.contains("needle in src"))
        #expect(source.contains(#"needle = "print\\(\"x\"\\)""#))
    }

    // MARK: - Script metadata and sidecars

    /// A named check shows its own name, not the default label of its kind.
    @Test func aNamedCheckUsesItsNameAsTheDisplayName() {
        let check = NotebookCheck(id: "figs", name: "Two plots", kind: .figureCount, minFigures: 2)

        #expect(renderNotebookCheck(check, language: .python).script.displayName == "Two plots")
    }

    /// The expected CSV of a `dataFrameEquality` or `seriesEquality` check is
    /// written beside the script, under the same name in each language. The
    /// list of generated files names the script first, then the sidecar, so a
    /// removed check takes its CSV with it.
    @Test(arguments: [
        (NotebookCheckKind.dataFrameEquality, AssignmentLanguage.python),
        (.dataFrameEquality, .r), (.seriesEquality, .python), (.seriesEquality, .r),
    ])
    func anExpectedCSVBecomesASidecar(kind: NotebookCheckKind, language: AssignmentLanguage) {
        let csv = "a,b\n1,2\n"
        let check = NotebookCheck(id: "eq1", kind: kind, tier: .release, variable: "df", expectedCSV: csv)
        let generated = renderNotebookCheck(check, language: language)

        #expect(generated.sidecars == ["_expected_eq1.csv": csv])
        #expect(
            notebookCheckAllGeneratedFilenames(check, language: language)
                == [generated.script.filename, "_expected_eq1.csv"])
    }

    /// A check kind without expected data writes no sidecar.
    @Test func aCheckWithoutExpectedDataHasNoSidecar() {
        let check = NotebookCheck(id: "figs", kind: .figureCount, minFigures: 1)

        #expect(renderNotebookCheck(check, language: .python).sidecars.isEmpty)
    }

    /// A positive time limit is kept. No limit, zero or a negative value
    /// becomes nil, so the entry inherits the assignment-wide default.
    @Test(arguments: [(Int?.none, Int?.none), (0, nil), (-5, nil), (30, 30)])
    func aTimeLimitOfZeroOrLessInheritsTheDefault(limit: Int?, expected: Int?) {
        let check = NotebookCheck(
            id: "figs", kind: .figureCount, timeLimitSeconds: limit, minFigures: 1)

        #expect(renderNotebookCheck(check, language: .python).script.timeLimitSeconds == expected)
    }

    /// The failure-detail setting of the check goes onto its script unchanged.
    @Test(arguments: [FailureDetail?.none] + FailureDetail.allCases.map(Optional.some))
    func theFailureDetailOfTheCheckIsKept(detail: FailureDetail?) {
        let check = NotebookCheck(
            id: "figs", kind: .figureCount, failureDetail: detail, minFigures: 1)

        #expect(renderNotebookCheck(check, language: .python).script.failureDetail == detail)
    }
}
