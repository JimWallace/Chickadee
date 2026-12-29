// VariableEqualityNameFromArgsTests.swift
//
// A `variable_equality` case carries its variable name in `args[0]`. The
// validator requires it there and does not check `functionName`, and MCP
// `create_pattern_family` tells agents to omit `function` for this kind. The
// Python, R, Lua and Octave renderers read `args[0]`; the C++, Racket and Java
// renderers read `functionName`, so a family authored as the MCP guidance says
// rendered an empty variable name, and the C++ and Java tests did not compile.
//
// These build each family the way an MCP agent does — `functionName` empty,
// the name in `args[0]` — and check the name reaches the rendered test.

import ChickadeeTestSupport
import Core
import Testing

@testable import APIServer

@Suite(.timeLimit(.minutes(5))) struct VariableEqualityNameFromArgsTests {

    /// A family shaped as MCP `create_pattern_family` builds it: no
    /// `function`, so `functionName` is empty, and the variable in `args[0]`.
    private static func family(variable: String, functionName: String = "") -> PatternFamily {
        PatternFamily(
            id: "vars", name: "Module variables", kind: .variableEquality,
            functionName: functionName, paramNames: ["variable"],
            defaults: PatternDefaults(tier: .pub, points: 1, hint: nil),
            cases: [
                PatternCase(
                    key: "01", label: "threshold", args: [.string(variable)], expected: .int(42))
            ])
    }

    /// Java has no free variables, so its name is a qualified `Class.field`,
    /// the same rule its call targets follow.
    private static func variable(for language: AssignmentLanguage) -> String {
        language == .java ? "Solution.threshold" : "threshold"
    }

    private static func render(_ language: AssignmentLanguage) throws -> String {
        let family = Self.family(variable: variable(for: language))
        return try #require(renderPatternFamily(family, language: language).first).source
    }

    @Test(arguments: [AssignmentLanguage.cpp, .racket, .java])
    func theRenderedTestNamesTheVariableFromArgs(language: AssignmentLanguage) throws {
        let source = try Self.render(language)
        let name = Self.variable(for: language)
        #expect(source.contains("`\(name)`"), "\(language): \(source)")
        #expect(!source.contains("``"), "\(language) rendered an empty variable name: \(source)")
    }

    @Test func cppComparesTheGlobalNamedInArgs() throws {
        let source = try Self.render(.cpp)
        #expect(source.contains("ck::equal(threshold, expected)"), "\(source)")
        #expect(!source.contains("ck::equal(, expected)"), "\(source)")
    }

    @Test func racketReadsTheBindingNamedInArgs() throws {
        let source = try Self.render(.racket)
        #expect(source.contains("(chickadee-defined? ns 'threshold)"), "\(source)")
        #expect(source.contains("(chickadee-value ns 'threshold)"), "\(source)")
    }

    @Test func javaComparesTheFieldNamedInArgs() throws {
        let source = try Self.render(.java)
        #expect(source.contains("ck.equal(Solution.threshold, expected)"), "\(source)")
        #expect(!source.contains("ck.equal(, expected)"), "\(source)")
    }

    /// The other four languages already read `args[0]`; they stay that way.
    @Test(arguments: [AssignmentLanguage.python, .r, .lua, .octave])
    func theOtherLanguagesStillReadArgs(language: AssignmentLanguage) throws {
        let source = try Self.render(language)
        #expect(source.contains("threshold"), "\(language): \(source)")
        #expect(!source.contains("<unset>"), "\(language): \(source)")
    }

    // MARK: - Validation

    /// The MCP-shaped family saves in each of the three languages.
    @Test(arguments: [AssignmentLanguage.cpp, .racket, .java])
    func theMCPShapedFamilyValidates(language: AssignmentLanguage) throws {
        let family = Self.family(variable: Self.variable(for: language))
        try validatePatternFamilies([family], testSuites: [], language: language)
    }

    /// A bare Java name renders a reference no generated class can resolve, so
    /// it is refused at save instead of failing to compile at grading.
    @Test func javaRefusesABareVariableName() {
        let family = Self.family(variable: "threshold")
        #expect(throws: AuthoringValidationError.self) {
            try validatePatternFamilies([family], testSuites: [], language: .java)
        }
    }

    // MARK: - A Java family saved before the fix

    /// Before the fix a Java family could save only with the qualified name in
    /// `functionName` and a bare name in `args[0]`, since a dot was refused
    /// there. A stored family of that shape still saves and renders the
    /// qualified name, so an unrelated suite save on its assignment is not
    /// refused.
    @Test func aJavaFamilyOfTheOldShapeStillValidatesAndRenders() throws {
        let family = Self.family(variable: "threshold", functionName: "Solution.threshold")
        try validatePatternFamilies([family], testSuites: [], language: .java)
        let source = try #require(renderPatternFamily(family, language: .java).first).source
        #expect(source.contains("ck.equal(Solution.threshold, expected)"), "\(source)")
    }

    /// The validation message names the Java shape, not a bare identifier.
    @Test func theJavaRefusalNamesTheQualifiedShape() {
        let error = AuthoringValidationError.variableEqualityInvalidName(
            familyID: "vars", caseKey: "01", name: "threshold", language: .java)
        #expect(error.description.contains("Class.field"), "\(error.description)")
    }

    // MARK: - Compiled

    /// Compiles and runs the C++ test against a submission that defines the
    /// global, so an empty name (a compile error) cannot pass.
    @Test(.requiresGpp)
    func cppTestCompilesAndPasses() async throws {
        let script = try Self.render(.cpp)
        let good = try await CppRendererExecutionTests.execute(
            script: script, submission: "int threshold = 42;\n")
        #expect(good.code == 0, "\(good.stdout) \(good.stderr)")
        let bad = try await CppRendererExecutionTests.execute(
            script: script, submission: "int threshold = 7;\n")
        #expect(bad.code == 1, "\(bad.stdout) \(bad.stderr)")
    }

    @Test(.requiresJavac)
    func javaTestCompilesAndPasses() async throws {
        let script = try Self.render(.java)
        let good = try await JavaRendererExecutionTests.execute(
            script: script,
            submission: JavaRendererExecutionTests.solution("static final int threshold = 42;"))
        #expect(good.code == 0, "\(good.stdout) \(good.stderr)")
        let bad = try await JavaRendererExecutionTests.execute(
            script: script,
            submission: JavaRendererExecutionTests.solution("static final int threshold = 7;"))
        #expect(bad.code == 1, "\(bad.stdout) \(bad.stderr)")
    }
}
