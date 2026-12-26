// Tests/APITests/PatternFamilies/OctaveCallContextTests.swift
//
// `octaveCallContext` builds the argument part of every generated Octave
// test. Octave passes arguments by position only, so the first omitted
// argument ends the list: the callee then sees a shorter `nargin`. This suite
// pins that rule, an argument bound from a variable, and the input line of a
// case with no arguments. It also pins the other helpers of
// PatternFamilyRendererOctave.swift: the expected-value expression, the
// per-student preamble, the blank lines between the parts of a case, and the
// existence guard. The tests read the generated source. They do not run
// Octave; `OctavePatternFamilyExecutionTests` runs it where octave-cli is
// installed.

import Core
import Foundation
import Testing

@testable import APIServer

@Suite struct OctaveCallContextTests {

    private func family(paramNames: [String]) -> PatternFamily {
        PatternFamily(
            id: "fam", name: "Family", kind: .boundaryEquality, functionName: "target",
            paramNames: paramNames)
    }

    @Test func allProvidedArgumentsAreDeclaredAndPassedInOrder() {
        let c = PatternCase(key: "c1", label: "all", args: [.int(1), .int(2)], expected: .int(0))
        let ctx = octaveCallContext(for: family(paramNames: ["a", "b"]), case: c)
        #expect(ctx.declBlock == "a = 1;\nb = 2;\n\n")
        #expect(ctx.callArgs == "a, b")
    }

    /// An omission in the middle ends the list. The later argument is not
    /// passed, even though it is provided.
    @Test func theFirstOmittedArgumentEndsTheArgumentList() {
        let c = PatternCase(
            key: "c1", label: "gap", args: [.int(1), .int(2), .int(3)], expected: .int(0),
            argsProvided: [true, false, true])
        let ctx = octaveCallContext(for: family(paramNames: ["a", "b", "c"]), case: c)
        #expect(ctx.callArgs == "a")
        #expect(ctx.declBlock == "a = 1;\n\n")
        #expect(ctx.inputLine.contains("\"a=\""))
        #expect(!ctx.inputLine.contains("\"c=\""))
    }

    @Test func anArgumentThatReferencesAVariableIsBoundFromThatVariable() {
        let c = PatternCase(
            key: "c1", label: "ref", args: [.string("$limit")], expected: .int(0),
            argVarRefs: ["limit"])
        let ctx = octaveCallContext(for: family(paramNames: ["n"]), case: c)
        #expect(ctx.declBlock == "n = limit;\n\n")
        #expect(ctx.callArgs == "n")
        #expect(ctx.inputLine.contains("\"n=\" chickadee.format(n)"))
    }

    @Test func aCaseWithNoArgumentsSaysSoInItsInputLine() {
        let c = PatternCase(key: "c1", label: "none", args: [], expected: .int(0))
        let ctx = octaveCallContext(for: family(paramNames: []), case: c)
        #expect(ctx.declBlock.isEmpty)
        #expect(ctx.callArgs.isEmpty)
        #expect(ctx.inputLine.contains("(no input)"))
    }

    /// Two arguments are separated by ", " in the failure message, and the
    /// line ends with a newline.
    @Test func theInputLineSeparatesTheArgumentsWithACommaAndASpace() {
        let c = PatternCase(key: "c1", label: "two", args: [.int(1), .int(2)], expected: .int(0))
        let ctx = octaveCallContext(for: family(paramNames: ["a", "b"]), case: c)
        #expect(
            ctx.inputLine
                == "\"\(GeneratedMessage.input)\" \"a=\" chickadee.format(a) \", \" "
                + "\"b=\" chickadee.format(b) \"\\n\" ...")
    }

    // MARK: - Expected value

    @Test func anExpectedVariableReferenceIsReadByName() {
        let c = PatternCase(
            key: "c1", label: "ref", args: [], expected: .int(42), expectedVarRef: "target_value")
        #expect(octaveExpectedExpression(for: c) == "target_value")
    }

    /// An empty reference is not a reference. The literal is used.
    @Test func anEmptyExpectedVariableReferenceFallsBackToTheLiteral() {
        let c = PatternCase(key: "c1", label: "ref", args: [], expected: .int(42), expectedVarRef: "")
        #expect(octaveExpectedExpression(for: c) == "42")
    }

    // MARK: - Per-student preamble and case layout

    /// Each per-student name that the case uses is read from
    /// `chickadee.inputs()`. A missing value fails the case with a message.
    /// The header, the variable block and the preamble are separated by one
    /// blank line each.
    @Test func aPerStudentReferenceGetsAPreambleThatFailsClosed() throws {
        let c = PatternCase(
            key: "c1", label: "personal", args: [.string("$dose")], expected: .int(0),
            argVarRefs: ["dose"], expectedVarRef: "target_value")
        let script = renderOctavePatternCase(
            family: family(paramNames: ["d"]), case: c,
            sectionVariables: [FamilyVariable(name: "rows", value: .int(3))],
            specHash: "h", perStudentNames: ["dose", "target_value", "unused"])

        #expect(script.contains("ck_inputs_values = chickadee.inputs();\n"))
        for name in ["dose", "target_value"] {
            let key = JSONValue.string(name).octaveLiteral
            #expect(script.contains("if !isKey(ck_inputs_values, \(key))\n"))
            #expect(script.contains("Personalization input '\(name)' is unavailable"))
            #expect(script.contains("\(name) = ck_inputs_values(\(key));"))
        }
        // Only the names the case uses are bound.
        #expect(!script.contains("unused"))
        #expect(script.contains("chickadee = test_runtime();\n\nrows = 3;\n\n% Per-student"))
        let preamble = try #require(script.range(of: "dose = ck_inputs_values"))
        let body = try #require(script.range(of: "chickadee.load_student()"))
        #expect(preamble.lowerBound < body.lowerBound)
    }

    // MARK: - Existence guard

    /// The guard fails, and does not error, when the name is missing or is
    /// not a function. It accepts every kind of function that `exist` reports.
    @Test func theExistenceGuardFailsForAMissingOrNonFunctionTarget() throws {
        let fam = PatternFamily(
            id: "fam", name: "Family", kind: .boundaryEquality, functionName: "double_it",
            paramNames: ["x"],
            cases: [PatternCase(key: "01", label: "Case 1", args: [.int(1)], expected: .int(2))])
        let script = renderOctaveExistenceGuard(family: fam, specHash: "h")

        #expect(script.contains("function_name = \(JSONValue.string("double_it").octaveLiteral);"))
        #expect(script.contains("if !is_function_handle(candidate)\n"))
        #expect(script.contains("elseif !any(exist(function_name) == [2, 3, 5, 103])\n"))
        #expect(script.contains("chickadee.failed([\"`\" function_name \"` is not defined"))
        #expect(!script.contains("errored"))
        #expect(script.hasSuffix("chickadee.passed([\"`\" function_name \"` is defined\"]);"))
    }
}
