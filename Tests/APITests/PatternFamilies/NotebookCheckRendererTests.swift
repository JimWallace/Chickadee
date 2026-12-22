// Tests/APITests/PatternFamilies/NotebookCheckRendererTests.swift
//
// The Python notebook-check renderers, for the inputs that the golden
// fixtures in `GeneratedSourceGoldenTests` do not reach: an expected array
// that holds an infinity, a `cellContains` check with a `mustDifferFrom`
// text, and an `astStructure` check that lists constructs. The R renderer
// has its own suite (`NotebookCheckRendererRTests`).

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
}
