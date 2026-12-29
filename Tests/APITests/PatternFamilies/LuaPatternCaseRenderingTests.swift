// Tests/APITests/PatternFamilies/LuaPatternCaseRenderingTests.swift
//
// The per-language parts of the Lua pattern-family renderer that the golden
// and matrix suites do not reach: the type-name table behind
// `return_type_check`, a positional `nil` for an omitted middle argument, a
// case argument bound from a family variable, a case with no arguments,
// the per-student personalization preamble, the `input:` line of a failure,
// the expected binding, and the order of section and family variables.

import Core
import Foundation
import Testing

@testable import APIServer

@Suite struct LuaPatternCaseRenderingTests {

    private func family(
        kind: PatternKind = .boundaryEquality, paramNames: [String] = [], cases: [PatternCase] = []
    ) -> PatternFamily {
        PatternFamily(
            id: "fam", name: "Family", kind: kind, functionName: "target",
            paramNames: paramNames, cases: cases)
    }

    // MARK: - luaTypeCheckExpression

    @Test(arguments: [
        ("int", "math.type(v) == \"integer\""),
        ("Integer", "math.type(v) == \"integer\""),
        ("float", "type(v) == \"number\""),
        ("numeric", "type(v) == \"number\""),
        ("str", "type(v) == \"string\""),
        ("character", "type(v) == \"string\""),
        ("bool", "type(v) == \"boolean\""),
        ("logical", "type(v) == \"boolean\""),
        ("list", "type(v) == \"table\""),
        ("dict", "type(v) == \"table\""),
        ("callable", "type(v) == \"function\""),
        ("None", "v == nil"),
        ("null", "v == nil"),
        ("any", "true"),
        ("object", "true"),
    ])
    func aKnownTypeNameMapsToItsLuaPredicate(typeName: String, expected: String) {
        #expect(luaTypeCheckExpression(typeName: typeName, valueExpr: "v") == expected)
    }

    /// The aliases the table above does not reach. Each one is its own `case`
    /// label, and a label dropped from the `switch` falls to the default
    /// branch, which compares against `type()` by name: `type(v) == "double"`
    /// is never true, so a `double` check would fail every answer (mutation
    /// batch 99). A Lua type's own name ("string", "table") needs no row here:
    /// the default branch renders the same predicate for it.
    @Test(arguments: [
        ("double", "type(v) == \"number\""),
        ("array", "type(v) == \"table\""),
        ("nil", "v == nil"),
    ])
    func theOtherAliasesMapToTheirLuaPredicate(typeName: String, expected: String) {
        #expect(luaTypeCheckExpression(typeName: typeName, valueExpr: "v") == expected)
    }

    /// An unknown name is compared against `type()` in lower case, so it
    /// reports a mismatch instead of passing the way `any` does.
    @Test func anUnknownTypeNameIsComparedAgainstTypeInLowerCase() {
        #expect(luaTypeCheckExpression(typeName: "UserData", valueExpr: "r") == "type(r) == \"userdata\"")
    }

    @Test func aReturnTypeCaseEmbedsThePredicateForItsExpectedName() {
        let c = PatternCase(key: "c1", label: "returns an integer", args: [.int(3)], expected: .string("int"))
        let script = renderLuaPatternCase(
            family: family(kind: .returnTypeCheck, paramNames: ["n"], cases: [c]), case: c,
            sectionVariables: [], specHash: "h")
        #expect(script.contains("if not (math.type(result) == \"integer\") then"))
        #expect(script.contains("local expected_type_name = \"int\""))
    }

    // MARK: - luaCallContext

    /// Lua has no keyword arguments, so an omitted middle argument must stay
    /// in place as `nil`, and an omitted trailing argument is dropped.
    @Test func anOmittedMiddleArgumentIsANilAndATrailingOneIsDropped() {
        let c = PatternCase(
            key: "c1", label: "gap", args: [.int(1), .int(2), .int(3)], expected: .int(0),
            argsProvided: [true, false, false])
        let ctx = luaCallContext(for: family(paramNames: ["a", "b", "c"]), case: c)
        #expect(ctx.callArgsSuffix == ", a")
        #expect(ctx.declBlock == "local a = 1\n\n")

        let middle = PatternCase(
            key: "c2", label: "gap", args: [.int(1), .int(2), .int(3)], expected: .int(0),
            argsProvided: [true, false, true])
        let middleCtx = luaCallContext(for: family(paramNames: ["a", "b", "c"]), case: middle)
        #expect(middleCtx.callArgsSuffix == ", a, nil, c")
        #expect(!middleCtx.declBlock.contains("local b"))
    }

    @Test func anArgumentThatReferencesAVariableIsBoundFromThatVariable() {
        let c = PatternCase(
            key: "c1", label: "ref", args: [.string("$limit")], expected: .int(0),
            argVarRefs: ["limit"])
        let ctx = luaCallContext(for: family(paramNames: ["n"]), case: c)
        #expect(ctx.declBlock == "local n = limit\n\n")
        #expect(ctx.callArgsSuffix == ", n")
    }

    @Test func aCaseWithNoArgumentsSaysSoInItsInputLine() {
        let c = PatternCase(key: "c1", label: "none", args: [], expected: .int(0))
        let ctx = luaCallContext(for: family(), case: c)
        #expect(ctx.declBlock.isEmpty)
        #expect(ctx.callArgsSuffix.isEmpty)
        #expect(ctx.inputLine.contains("(no input)"))
    }

    /// The `input:` line names every argument, separated by ", " in the
    /// student's message, as the Python and R renderers do (mutation batch 99).
    @Test func theInputLineSeparatesTheArgumentsWithACommaAndASpace() {
        let c = PatternCase(key: "c1", label: "two", args: [.int(1), .int(2)], expected: .int(3))
        let ctx = luaCallContext(for: family(paramNames: ["a", "b"]), case: c)
        #expect(
            ctx.inputLine
                == "\"\(GeneratedMessage.input)\", \"a=\", chickadee.format(a), \", \", \"b=\", chickadee.format(b), \"\\n\","
        )
    }

    // MARK: - luaExpectedExpression

    /// A case that names a per-student value compares against that binding;
    /// an empty name is no name, so the literal stays (mutation batch 99).
    @Test func theExpectedValueIsTheNamedBindingOnlyWhenANameIsGiven() {
        let named = PatternCase(
            key: "c1", label: "named", args: [], expected: .int(7), expectedVarRef: "target_value")
        #expect(luaExpectedExpression(for: named) == "target_value")
        let empty = PatternCase(key: "c2", label: "empty", args: [], expected: .int(7), expectedVarRef: "")
        #expect(luaExpectedExpression(for: empty) == "7")
        let none = PatternCase(key: "c3", label: "none", args: [], expected: .int(7))
        #expect(luaExpectedExpression(for: none) == "7")
    }

    // MARK: - Variables

    /// The section's variables come first and the family's after, so a family
    /// variable of the same name shadows the section's one (`family > section`
    /// precedence). A renderer that dropped the section's variables, or put
    /// them last, would bind the wrong value (mutation batch 99).
    @Test func sectionVariablesComeBeforeTheFamilysSoTheFamilyWins() throws {
        let c = PatternCase(key: "c1", label: "vars", args: [.int(1)], expected: .int(1))
        let fam = PatternFamily(
            id: "fam", name: "Family", kind: .boundaryEquality, functionName: "target", paramNames: ["n"],
            cases: [c], variables: [FamilyVariable(name: "limit", value: .int(2))])
        let script = renderLuaPatternCase(
            family: fam, case: c, sectionVariables: [FamilyVariable(name: "limit", value: .int(1))],
            specHash: "h")
        let section = try #require(script.range(of: "local limit = 1\n"))
        let own = try #require(script.range(of: "local limit = 2\n"))
        #expect(section.lowerBound < own.lowerBound)
    }

    // MARK: - Personalization preamble

    @Test func aPerStudentReferenceGetsAPreambleThatFailsClosed() throws {
        let c = PatternCase(
            key: "c1", label: "personal", args: [.string("$dose")], expected: .int(0),
            argVarRefs: ["dose"], expectedVarRef: "target_value")
        let script = renderLuaPatternCase(
            family: family(paramNames: ["d"], cases: [c]), case: c, sectionVariables: [],
            specHash: "h", perStudentNames: ["dose", "target_value", "unused"])
        #expect(script.contains("local ck_inputs_values = chickadee.inputs()"))
        #expect(script.contains("local dose = ck_inputs_values[\"dose\"]"))
        #expect(script.contains("local target_value = ck_inputs_values[\"target_value\"]"))
        #expect(script.contains("Personalization input 'dose' is unavailable"))
        // Only the names the case uses are bound.
        #expect(!script.contains("ck_inputs_values[\"unused\"]"))
        // The bindings come before the case body that reads them.
        let preamble = try #require(script.range(of: "local dose = ck_inputs_values"))
        let body = try #require(script.range(of: "chickadee.load_student()"))
        #expect(preamble.lowerBound < body.lowerBound)
    }

    @Test func aCaseWithNoPerStudentReferenceHasNoPreamble() {
        let c = PatternCase(key: "c1", label: "plain", args: [.int(1)], expected: .int(1))
        let script = renderLuaPatternCase(
            family: family(paramNames: ["n"], cases: [c]), case: c, sectionVariables: [],
            specHash: "h", perStudentNames: ["dose"])
        #expect(!script.contains("chickadee.inputs()"))
    }
}
