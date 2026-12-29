// Tests/APITests/PatternFamilies/PatternFamilyRendererTests.swift
//
// Split from PatternFamilyTests.swift.  See PatternFamilyTestCase.swift
// for shared family fixtures (bmiFamily, approxFamily,
// notebookVariablesFamily, helloPrintsFamily) and the Fixture plumbing
// helpers (makeFixture, writeEmptyZip, etc.).

import ChickadeeTestSupport
import Core
import Fluent
import Foundation
import Testing
import Vapor

@testable import APIServer

@Suite(.timeLimit(.minutes(2))) struct PatternFamilyRendererTests {

    // MARK: - JSONValue

    @Test func jSONValueRoundTripForEachVariant() throws {
        let samples: [JSONValue] = [
            .null,
            .bool(true), .bool(false),
            .int(0), .int(-42),
            .double(18.49), .double(-0.5),
            .string("hello"), .string("needs \"escaping\" & newline\n"),
            .array([.int(1), .string("x"), .null]),
            .object(["k": .int(1), "a": .array([.bool(true)])]),
        ]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let decoder = JSONDecoder()
        for sample in samples {
            let data = try encoder.encode(sample)
            let back = try decoder.decode(JSONValue.self, from: data)
            #expect(sample == back, "round-trip mismatch for \(sample)")
        }
    }

    @Test func jSONValuePythonLiteralForScalars() throws {
        #expect(JSONValue.null.pythonLiteral == "None")
        #expect(JSONValue.bool(true).pythonLiteral == "True")
        #expect(JSONValue.bool(false).pythonLiteral == "False")
        #expect(JSONValue.int(42).pythonLiteral == "42")
        #expect(JSONValue.double(18.49).pythonLiteral == "18.49")
        #expect(JSONValue.string("hi").pythonLiteral == "\"hi\"")
        #expect(JSONValue.string("a\"b").pythonLiteral == "\"a\\\"b\"")
        #expect(JSONValue.string("line\nbreak").pythonLiteral == "\"line\\nbreak\"")
    }

    @Test func jSONValuePythonLiteralForArraysAndObjects() throws {
        #expect(JSONValue.array([.int(1), .int(2), .int(3)]).pythonLiteral == "[1, 2, 3]")
        #expect(
            JSONValue.object(["b": .int(2), "a": .int(1)]).pythonLiteral == #"{"a": 1, "b": 2}"#,
            "Object keys must be emitted in sorted order for determinism")
    }

    // MARK: - Renderer

    @Test func rendererIsDeterministic() throws {
        let family = pfBMIFamily()
        let first = renderPatternFamily(family, language: .python)
        let second = renderPatternFamily(family, language: .python)
        #expect(first == second, "Same input must produce byte-identical output")
    }

    @Test func rendererSkipsDisabledCases() throws {
        var cases = pfBMIFamily().cases
        cases[1] = PatternCase(
            key: cases[1].key, label: cases[1].label,
            args: cases[1].args, expected: cases[1].expected,
            enabled: false
        )
        let family = PatternFamily(
            id: "bmi", name: "BMI", kind: .boundaryEquality,
            functionName: "bmi_category", paramNames: ["bmi"],
            cases: cases
        )
        let rendered = renderPatternFamily(family, language: .python)
        #expect(rendered.count == 2)
        #expect(rendered.map(\.caseKey).contains(cases[1].key) == false)
    }

    @Test func rendererFilenameFormat() throws {
        let rendered = renderPatternFamily(pfBMIFamily(), language: .python)
        #expect(rendered[0].filename == "publictest_bmi_category_01.py")
        #expect(rendered[1].filename == "publictest_bmi_category_02.py")
        #expect(rendered[2].filename == "publictest_bmi_category_03.py")
    }

    @Test func rendererPerCaseTierOverrideDrivesFilenamePrefix() throws {
        let family = PatternFamily(
            id: "mix", name: "Mixed tiers", kind: .boundaryEquality,
            functionName: "f", paramNames: ["x"],
            defaults: PatternDefaults(tier: .pub),
            cases: [
                PatternCase(key: "a", label: "pub", args: [.int(1)], expected: .int(1)),
                PatternCase(key: "b", label: "secret", args: [.int(2)], expected: .int(2), tier: .secret),
            ]
        )
        let rendered = renderPatternFamily(family, language: .python)
        #expect(rendered[0].filename == "publictest_mix_a.py")
        #expect(rendered[1].filename == "secrettest_mix_b.py")
    }

    @Test func rendererSourceContainsRichFeedbackElements() throws {
        let rendered = renderPatternFamily(pfBMIFamily(), language: .python)
        let src = rendered[0].source
        // Test: label first so test_runtime's label picker finds it.
        #expect(src.hasPrefix("# Test: BMI < 18.5 is underweight\n"))
        // Provenance comment on second line.
        #expect(src.contains("Generated from pattern family"))
        #expect(src.contains("[bmi_category]"))
        #expect(src.contains("spec_hash="))
        // Rich feedback shape mirrors Phase 1 templates.
        #expect(src.contains("bmi = 18.49"))
        #expect(src.contains("expected = \"underweight\""))
        #expect(src.contains("student_module.bmi_category(bmi)"))
        #expect(src.contains("input:    bmi={bmi!r}"))
        // Hints are no longer baked into the generated script (v0.4.229) —
        // they're surfaced as a "💡 Hint" display callout instead.
        #expect(!src.contains("Hint:"))
        #expect(src.contains("unexpected exception"))
        #expect(src.contains("wrong value"))
    }

    // v0.4.229: hints (case override + family default) are no longer baked
    // into the generated Python.  They're carried on the spec and surfaced as
    // a "💡 Hint" display callout (the case/default resolution is exercised by
    // `HintSurfacingTests.buildHintByFilename`).  The generated source must
    // contain no hint text regardless of where the hint was authored.
    @Test func rendererDoesNotBakeHintsIntoSource() throws {
        let family = PatternFamily(
            id: "h", name: "h", kind: .boundaryEquality,
            functionName: "f", paramNames: ["x"],
            defaults: PatternDefaults(hint: "default hint"),
            cases: [
                PatternCase(key: "01", label: "a", args: [.int(1)], expected: .int(1)),
                PatternCase(
                    key: "02", label: "b", args: [.int(2)], expected: .int(2),
                    hint: "override hint"),
            ]
        )
        let rendered = renderPatternFamily(family, language: .python)
        #expect(!rendered[0].source.contains("Hint:"))
        #expect(!rendered[0].source.contains("default hint"))
        #expect(!rendered[1].source.contains("Hint:"))
        #expect(!rendered[1].source.contains("override hint"))
    }

    @Test func rendererDisplayNameMatchesCaseLabel() throws {
        let rendered = renderPatternFamily(pfBMIFamily(), language: .python)
        #expect(rendered[0].displayName == "BMI < 18.5 is underweight")
    }

    @Test func specHashChangesWithSpecAndIsStableOtherwise() throws {
        let a = pfBMIFamily()
        let aHash = patternFamilySpecHash(a)
        #expect(aHash == patternFamilySpecHash(pfBMIFamily()), "Hash must be stable")
        let b = pfBMIFamily(id: "bmi_category_v2")
        #expect(aHash != patternFamilySpecHash(b))
        let c = pfBMIFamily(hint: "different hint")
        #expect(aHash != patternFamilySpecHash(c))
    }

    @Test func renderedSourceIsValidPythonSyntax() async throws {
        // ast.parse rejects syntactically invalid Python, catches
        // quote-escape mishaps in the renderer.
        let rendered = renderPatternFamily(pfBMIFamily(), language: .python)
        for generated in rendered {
            try await pfAssertValidPythonSyntax(generated.source, label: generated.filename)
        }
    }

    // MARK: - v0.4.94 — default-valued parameters (argsProvided)

    /// When a case leaves a defaulted param empty (`argsProvided[i] == false`),
    /// the generated Python must:
    ///   1. NOT declare a variable for that param (Python's own default is used)
    ///   2. Call the function positionally while the leading run is contiguous,
    ///      switch to kwargs the moment an arg is omitted.
    /// Regression guard for the "every arg required" pre-v0.4.94 behaviour
    /// and the user-reported `def f(dob: str, currentDate: str = "...")` case.
    @Test func renderer_defaultedTrailingArgOmitted_positionalCall() async throws {
        let family = PatternFamily(
            id: "dobcheck", name: "DOB Check", kind: .boundaryEquality,
            functionName: "check_dob", paramNames: ["dob", "currentDate"],
            defaults: PatternDefaults(tier: .pub, points: 1),
            cases: [
                PatternCase(
                    key: "01", label: "default currentDate",
                    args: [.string("20260422"), .null],
                    expected: .bool(true),
                    argsProvided: [true, false]
                )
            ]
        )
        let rendered = renderPatternFamily(family, language: .python)
        #expect(rendered.count == 1)
        let src = rendered[0].source

        #expect(
            src.contains("dob = \"20260422\""),
            "Provided arg must be declared: \(src)")
        #expect(src.contains("currentDate =") == false, "Omitted defaulted arg must NOT be declared: \(src)")
        #expect(
            src.contains("check_dob(dob)"),
            "Call should be positional over the leading run: \(src)")
        #expect(
            src.contains("check_dob(dob, currentDate)") == false, "Call must not reference an undeclared local: \(src)")
        try await pfAssertValidPythonSyntax(src, label: rendered[0].filename)
    }

    /// Middle-arg omission must switch subsequent provided args to kwargs,
    /// otherwise Python rejects the call as "positional after keyword".
    @Test func renderer_defaultedMiddleArgOmitted_usesKwargs() async throws {
        let family = PatternFamily(
            id: "middlemissing", name: "Middle missing", kind: .boundaryEquality,
            functionName: "three_args", paramNames: ["a", "b", "c"],
            defaults: PatternDefaults(tier: .pub, points: 1),
            cases: [
                PatternCase(
                    key: "01", label: "skip middle",
                    args: [.int(1), .null, .int(3)],
                    expected: .int(4),
                    argsProvided: [true, false, true]
                )
            ]
        )
        let rendered = renderPatternFamily(family, language: .python)
        let src = rendered[0].source
        #expect(
            src.contains("three_args(a, c=c)"),
            "Expected kwarg form after middle gap: \(src)")
        #expect(src.contains("b =") == false, "Omitted middle arg must not be declared: \(src)")
        try await pfAssertValidPythonSyntax(src, label: rendered[0].filename)
    }

    /// Pre-v0.4.94 families have no `argsProvided` array in their spec.
    /// The decoder lands them with an empty `argsProvided`, and the
    /// renderer must treat that as "all args provided" — same output as
    /// before.  No behaviour change for existing families.
    @Test func renderer_emptyArgsProvided_behavesAsAllProvided() throws {
        let rendered = renderPatternFamily(pfBMIFamily(), language: .python)
        let src = rendered[0].source
        #expect(src.contains("bmi = 18.49"))
        #expect(src.contains("bmi_category(bmi)"))
    }

    // MARK: - v0.4.94 — family variables

    /// A family with one dict variable: the rendered test prepends the
    /// assignment, and a case referencing the variable via argVarRefs
    /// emits the bare identifier (no literal) in the param declaration.
    @Test func renderer_familyVariable_prependedAndReferencedInCase() async throws {
        let patients: JSONValue = .object([
            "p01": .object(["dob": .string("20000101"), "exempt": .bool(false)]),
            "p02": .object(["dob": .string("19950515"), "exempt": .bool(true)]),
        ])
        let family = PatternFamily(
            id: "lookup", name: "Patient lookup", kind: .boundaryEquality,
            functionName: "lookup", paramNames: ["db", "pid"],
            defaults: PatternDefaults(tier: .pub, points: 1),
            cases: [
                PatternCase(
                    key: "01", label: "known patient",
                    args: [.null, .string("p01")],
                    expected: .string("20000101"),
                    argsProvided: [true, true],
                    argVarRefs: ["patients", nil]
                )
            ],
            variables: [FamilyVariable(name: "patients", value: patients)]
        )
        let rendered = renderPatternFamily(family, language: .python)
        #expect(rendered.count == 1)
        let src = rendered[0].source

        #expect(
            src.contains("patients = {"),
            "Family variable must be declared at module scope: \(src)")
        #expect(
            src.contains("db = patients"),
            "Arg cell $ref must emit a bare identifier assignment: \(src)")
        #expect(
            src.contains("pid = \"p01\""),
            "Literal arg must still render as a literal: \(src)")
        #expect(
            src.contains("lookup(db, pid)"),
            "Call site must use the declared param names: \(src)")
        try await pfAssertValidPythonSyntax(src, label: rendered[0].filename)
    }

    /// The validator rejects a case arg that references a variable name
    /// the family doesn't declare.  Prevents dangling `$foo` refs from
    /// sneaking into generated Python as a NameError.
    @Test func validation_rejectsUnknownVariableReference() throws {
        let family = PatternFamily(
            id: "f", name: "f", kind: .boundaryEquality,
            functionName: "f", paramNames: ["x"],
            cases: [
                PatternCase(
                    key: "01", label: "case",
                    args: [.null], expected: .int(0),
                    argsProvided: [true],
                    argVarRefs: ["does_not_exist"]
                )
            ],
            variables: []
        )
        #expect { try validatePatternFamilies([family], testSuites: [], language: .python) } throws: { error in
            let msg = "\(error)"
            #expect(
                msg.contains("does_not_exist") && msg.contains("unknown"),
                "Expected unknown-var erroror, got: \(msg)")

            return true
        }
    }

    /// Variable names must be valid Python identifiers + not collide with
    /// any param name (otherwise the generated test would shadow the
    /// variable when it assigns the per-case arg).
    @Test func validation_rejectsVariableCollidingWithParamName() throws {
        let family = PatternFamily(
            id: "f", name: "f", kind: .boundaryEquality,
            functionName: "f", paramNames: ["x"],
            cases: [
                PatternCase(key: "01", label: "case", args: [.int(1)], expected: .int(1))
            ],
            variables: [FamilyVariable(name: "x", value: .int(99))]
        )
        #expect { try validatePatternFamilies([family], testSuites: [], language: .python) } throws: { error in
            #expect(
                "\(error)".contains("collides with a parameter name"),
                "Expected collision erroror, got: \(error)")

            return true
        }
    }

    /// Spec-hash must change when the family's variables change so the
    /// regeneration diff flips every generated file — ensuring the
    /// auto-retest loop picks up variable edits.
    @Test func variables_affectSpecHash() throws {
        let base = PatternFamily(
            id: "f", name: "f", kind: .boundaryEquality,
            functionName: "f", paramNames: ["x"],
            cases: [PatternCase(key: "01", label: "a", args: [.int(1)], expected: .int(1))]
        )
        let withVar = PatternFamily(
            id: "f", name: "f", kind: .boundaryEquality,
            functionName: "f", paramNames: ["x"],
            cases: [PatternCase(key: "01", label: "a", args: [.int(1)], expected: .int(1))],
            variables: [FamilyVariable(name: "lookup", value: .object(["k": .int(1)]))]
        )
        #expect(
            patternFamilySpecHash(base) != patternFamilySpecHash(withVar),
            "Adding a family variable must bust the spec hash")
    }

    // MARK: - Validation

    @Test func validation_rejectsDuplicateFamilyID() throws {
        let f1 = pfBMIFamily(id: "x")
        let f2 = pfBMIFamily(id: "x")
        #expect { try validatePatternFamilies([f1, f2], testSuites: [], language: .python) } throws: { error in
            #expect("\(error)".contains("Duplicate pattern family id"))

            return true
        }
    }

    @Test func validation_rejectsDuplicateCaseKey() throws {
        var cases = pfBMIFamily().cases
        cases[1] = PatternCase(
            key: cases[0].key, label: cases[1].label,
            args: cases[1].args, expected: cases[1].expected
        )
        let family = PatternFamily(
            id: "f", name: "f", kind: .boundaryEquality,
            functionName: "foo", paramNames: ["x"], cases: cases
        )
        #expect { try validatePatternFamilies([family], testSuites: [], language: .python) } throws: { error in
            #expect("\(error)".contains("duplicate case key"))

            return true
        }
    }

    @Test func validation_rejectsInvalidPythonIdentifierForFunction() throws {
        let family = PatternFamily(
            id: "f", name: "f", kind: .boundaryEquality,
            functionName: "2bad", paramNames: ["x"],
            cases: [PatternCase(key: "01", label: "a", args: [.int(1)], expected: .int(1))]
        )
        #expect(throws: (any Error).self) { try validatePatternFamilies([family], testSuites: [], language: .python) }
    }

    @Test func validation_rejectsPythonKeywordAsParameterName() throws {
        let family = PatternFamily(
            id: "f", name: "f", kind: .boundaryEquality,
            functionName: "foo", paramNames: ["class"],
            cases: [PatternCase(key: "01", label: "a", args: [.int(1)], expected: .int(1))]
        )
        #expect(throws: (any Error).self) { try validatePatternFamilies([family], testSuites: [], language: .python) }
    }

    @Test func validation_rejectsArgCountMismatch() throws {
        let family = PatternFamily(
            id: "f", name: "f", kind: .boundaryEquality,
            functionName: "foo", paramNames: ["x", "y"],
            cases: [PatternCase(key: "01", label: "a", args: [.int(1)], expected: .int(1))]
        )
        #expect { try validatePatternFamilies([family], testSuites: [], language: .python) } throws: { error in
            #expect("\(error)".contains("arg(s) but family declares"))

            return true
        }
    }

    @Test func validation_rejectsGeneratedFilenameCollisionWithRawScript() throws {
        let family = pfBMIFamily()
        let rawClash = TestSuiteEntry(
            tier: .pub,
            script: "publictest_bmi_category_01.py",
            generatedBy: nil
        )
        #expect { try validatePatternFamilies([family], testSuites: [rawClash], language: .python) } throws: { error in
            #expect("\(error)".contains("hand-written script with that name already exists"))

            return true
        }
    }

    /// Only family-vs-hand-written was checked, so two families could claim the
    /// same generated filename and one silently overwrote the other on apply —
    /// an instructor losing a family's cases with no error (#1350). The stem is
    /// `<familyID>_<caseKey>`, so the separator squashes: `a_b`/`c` and
    /// `a`/`b_c` both render `publictest_a_b_c.py`.
    @Test func validation_rejectsGeneratedFilenameCollisionBetweenFamilies() throws {
        let first = PatternFamily(
            id: "a_b", name: "first", kind: .boundaryEquality,
            functionName: "foo", paramNames: ["x"],
            cases: [PatternCase(key: "c", label: "a", args: [.int(1)], expected: .int(1))]
        )
        let second = PatternFamily(
            id: "a", name: "second", kind: .boundaryEquality,
            functionName: "bar", paramNames: ["x"],
            cases: [PatternCase(key: "b_c", label: "a", args: [.int(1)], expected: .int(1))]
        )
        #expect {
            try validatePatternFamilies([first, second], testSuites: [], language: .python)
        } throws: { error in
            #expect("\(error)".contains("would both generate"))
            return true
        }
    }

    /// The reference is embedded in a QUOTED heredoc, so `$`/backtick/backslash
    /// are inert — but a line that IS the delimiter ends it early and the rest
    /// runs as shell (#1350).
    @Test func validation_rejectsAReferenceThatClosesTheHeredoc() throws {
        let family = PatternFamily(
            id: "d", name: "d", kind: .differential,
            functionName: "foo", paramNames: ["x"],
            cases: [PatternCase(key: "01", label: "a", args: [.int(1)], expected: .null)],
            referenceImplementation: """
                int ck_ref_foo(int x) { return x; }
                CHICKADEE_GENERATED_SOURCE
                echo pwned
                """
        )
        #expect {
            try validatePatternFamilies([family], testSuites: [], language: .cpp)
        } throws: { error in
            #expect("\(error)".contains("terminate the generated script's heredoc"))
            return true
        }
    }

    @Test func validation_emptySpecIsValid() throws {
        try validatePatternFamilies([], testSuites: [], language: .python)
    }

    // MARK: - Personalization (per-student inputs, #461)

    private func perStudentBoundaryFamily() -> PatternFamily {
        let c = PatternCase(
            key: "01", label: "Adults", args: [.null], expected: .null,
            argVarRefs: ["patients"], expectedVarRef: "adults_expected")
        return PatternFamily(
            id: "adults", name: "Adults", kind: .boundaryEquality,
            functionName: "countAdults", paramNames: ["patients"], cases: [c])
    }

    @Test func rendererEmitsPerStudentPreambleAndExpectedRef() async throws {
        let scripts = renderPatternFamily(
            perStudentBoundaryFamily(), perStudentNames: ["patients", "adults_expected"], language: .python)
        let src = try #require(scripts.first).source
        // The full generated script (preamble + body) must be valid Python.
        try await pfAssertValidPythonSyntax(src, label: "adults_01")
        // Loads per-student inputs by path from the reserved file.
        #expect(src.contains("_ck_inputs.py"))
        #expect(src.contains("spec_from_file_location"))
        // Binds both referenced per-student names from _ck.
        #expect(src.contains(#"patients = _ck["patients"]"#))
        #expect(src.contains(#"adults_expected = _ck["adults_expected"]"#))
        // Fails closed when a value is missing (no seed).
        #expect(src.contains("Personalization input"))
        // Expected is the bare per-student ref, not a baked literal.
        #expect(src.contains("expected = adults_expected"))
        #expect(!src.contains("expected = None"))
        // The arg is passed from the bound name and the function is called.
        #expect(src.contains("patients = patients"))
        #expect(src.contains("student_module.countAdults(patients)"))
    }

    /// Runtime contract (not just ast.parse): the generated preamble must
    /// actually load `_ck_inputs.py`, bind the referenced per-student names,
    /// and grade against them — passing when the student's result matches the
    /// resolved expected, failing when it doesn't, and failing *closed* (no
    /// crash) when the seed (hence `_ck_inputs.py`) is absent.  Exercises the
    /// exact file the worker / browser write, so a renderer/runtime contract
    /// drift on either side is caught here.
    @Test(.requiresPython3) func perStudentScriptGradesAgainstCkInputsAtRuntime() async throws {
        let scripts = renderPatternFamily(
            perStudentBoundaryFamily(), perStudentNames: ["patients", "adults_expected"], language: .python)
        let body = try #require(scripts.first).source

        // Byte-for-byte the shape `RunnerDaemon+JobProcessing` emits: a `_ck`
        // dict of Python literals (here a list of dicts + an int).
        let ckInputs = """
            # Auto-generated per-student grading inputs (issue #461). Do not edit.
            _ck = {
                "adults_expected": 2,
                "patients": [{'age': 40}, {'age': 17}, {'age': 65}],
            }
            """
        let correct = "def countAdults(patients):\n    return sum(1 for p in patients if p['age'] >= 18)"
        let buggy = "def countAdults(patients):\n    return len(patients)"

        // Correct student matches the resolved expected (2 adults) → pass.
        #expect(try await pfRunGeneratedCase(body: body, ckInputs: ckInputs, student: correct) == .pass)
        // Buggy student returns 3 → fail.
        #expect(try await pfRunGeneratedCase(body: body, ckInputs: ckInputs, student: buggy) == .fail)
        // No `_ck_inputs.py` (no seed resolved) → fail closed, not crash.
        #expect(try await pfRunGeneratedCase(body: body, ckInputs: nil, student: correct) == .fail)
    }

    @Test func rendererOmitsPreambleWhenNoPerStudentRefs() throws {
        // A normal family renders unchanged even when the assignment declares
        // per-student names the family doesn't reference.
        let scripts = renderPatternFamily(pfBMIFamily(), perStudentNames: ["patients"], language: .python)
        let src = try #require(scripts.first).source
        #expect(!src.contains("_ck_inputs.py"))
        #expect(!src.contains("Personalization input"))
        #expect(src.contains("expected = \"underweight\""))
    }

    @Test func validation_acceptsPerStudentArgAndExpectedRefs() throws {
        try validatePatternFamilies(
            [perStudentBoundaryFamily()], testSuites: [], language: .python,
            perStudentExpressionNames: ["patients", "adults_expected"])
    }

    @Test func validation_rejectsUnknownExpectedRef() throws {
        let c = PatternCase(
            key: "01", label: "Adults", args: [.int(1)], expected: .null,
            expectedVarRef: "not_declared")
        let family = PatternFamily(
            id: "adults", name: "Adults", kind: .boundaryEquality,
            functionName: "countAdults", paramNames: ["x"], cases: [c])
        #expect {
            try validatePatternFamilies(
                [family], testSuites: [], language: .python, perStudentExpressionNames: ["patients"])
        } throws: { error in
            #expect("\(error)".contains("must name a per-student input"))
            return true
        }
    }

    @Test func validation_rejectsPerStudentRefOnUnsupportedKind() throws {
        // performance_threshold has no personalization preamble, so a per-student
        // arg ref is still rejected (the equality kinds are the supported set).
        let c = PatternCase(
            key: "01", label: "X", args: [.null], expected: .double(100.0),
            argVarRefs: ["patients"])
        let family = PatternFamily(
            id: "perf", name: "Perf", kind: .performanceThreshold,
            functionName: "f", paramNames: ["patients"], cases: [c])
        #expect {
            try validatePatternFamilies(
                [family], testSuites: [], language: .python, perStudentExpressionNames: ["patients"])
        } throws: { error in
            #expect(
                "\(error)".contains(
                    "only supported in boundary_equality, approximate_equality, unordered_equality, and differential"
                ))
            return true
        }
    }

    // MARK: - Personalization for variableEquality

    private func perStudentVariableFamily() -> PatternFamily {
        let c = PatternCase(
            key: "01", label: "sd_systolic", args: [.string("sd_systolic")], expected: .null,
            expectedVarRef: "sd_expected")
        return PatternFamily(
            id: "sd", name: "Standard deviation", kind: .variableEquality,
            functionName: "", paramNames: [], cases: [c])
    }

    /// The simplest personalization there is — "this student's variable equals
    /// this student's value". Previously rejected, which forced an author to
    /// reshape a variable exercise into a function purely to get a per-student
    /// answer.
    @Test func variableEqualityEmitsPerStudentPreambleAndExpectedRef() async throws {
        let scripts = renderPatternFamily(
            perStudentVariableFamily(), perStudentNames: ["sd_expected"], language: .python)
        let src = try #require(scripts.first).source
        try await pfAssertValidPythonSyntax(src, label: "sd_01")
        #expect(src.contains("_ck_inputs.py"))
        #expect(src.contains(#"sd_expected = _ck["sd_expected"]"#))
        #expect(src.contains("Personalization input"))  // fails closed when missing
        // Expected is the bare per-student ref; the variable NAME stays literal.
        #expect(src.contains("expected      = sd_expected"))
        #expect(src.contains(#"variable_name = "sd_systolic""#))
        #expect(!src.contains("expected      = None"))
    }

    /// A family with no per-student refs must render exactly as before — the
    /// preamble is "" and the expected is the same baked literal. Generated
    /// bytes feed spec_hash / TestSetupCache keys, so any drift here would
    /// invalidate every existing variable_equality family's cache.
    @Test func variableEqualityWithoutRefsIsByteIdentical() throws {
        let c = PatternCase(
            key: "01", label: "answer", args: [.string("answer")], expected: .int(42))
        let family = PatternFamily(
            id: "ans", name: "Answer", kind: .variableEquality,
            functionName: "", paramNames: [], cases: [c])
        // Rendered with and without a per-student name in scope: neither case
        // references one, so both must be identical, and neither may carry a
        // preamble.
        let bare = try #require(renderPatternFamily(family, language: .python).first).source
        let withNames = try #require(
            renderPatternFamily(family, perStudentNames: ["unrelated"], language: .python).first
        ).source
        #expect(bare == withNames)
        #expect(!bare.contains("_ck_inputs.py"))
        #expect(bare.contains("expected      = 42"))
    }

    /// An arg ref stays rejected for this kind: args[0] is the *name* of the
    /// variable to inspect and is baked in as a literal, so a bound value
    /// would be silently ignored rather than personalizing anything.
    @Test func variableEqualityStillRejectsPerStudentArgRefs() throws {
        // args[0] is a valid literal name, so the kind's own structural check
        // passes and the per-student arg-ref gate is what rejects this.
        let c = PatternCase(
            key: "01", label: "X", args: [.string("sd_systolic")], expected: .int(1),
            argVarRefs: ["which_var"])
        let family = PatternFamily(
            id: "v", name: "V", kind: .variableEquality,
            functionName: "", paramNames: ["name"], cases: [c])
        #expect {
            try validatePatternFamilies(
                [family], testSuites: [], language: .python, perStudentExpressionNames: ["which_var"])
        } throws: { error in
            #expect(
                "\(error)".contains(
                    "only supported in boundary_equality, approximate_equality, unordered_equality, and differential"
                ))
            return true
        }
    }

    /// A kind with no preamble at all still refuses a per-student expected,
    /// and the message names the wider expected-capable set.
    @Test func unsupportedKindStillRejectsPerStudentExpected() throws {
        let c = PatternCase(
            key: "01", label: "X", args: [.null], expected: .string("int"),
            expectedVarRef: "t_expected")
        let family = PatternFamily(
            id: "rt", name: "RT", kind: .returnTypeCheck,
            functionName: "f", paramNames: ["x"], cases: [c])
        #expect {
            try validatePatternFamilies(
                [family], testSuites: [], language: .python, perStudentExpressionNames: ["t_expected"])
        } throws: { error in
            #expect("\(error)".contains("uses a per-student expected"))
            #expect("\(error)".contains("and variable_equality"))
            return true
        }
    }

    // MARK: - Personalization for approximateEquality (Slice E)

    private func perStudentApproxFamily() -> PatternFamily {
        let c = PatternCase(
            key: "01", label: "Average", args: [.null], expected: .null,
            argVarRefs: ["patients"], expectedVarRef: "avg_expected")
        return PatternFamily(
            id: "avg", name: "Average Age", kind: .approximateEquality,
            functionName: "averageAge", paramNames: ["patients"], cases: [c])
    }

    @Test func validation_acceptsPerStudentRefsForApproximate() throws {
        try validatePatternFamilies(
            [perStudentApproxFamily()], testSuites: [], language: .python,
            perStudentExpressionNames: ["patients", "avg_expected"])
    }

    @Test func approximateRendererEmitsPerStudentPreambleAndExpectedRef() async throws {
        let scripts = renderPatternFamily(
            perStudentApproxFamily(), perStudentNames: ["patients", "avg_expected"], language: .python)
        let src = try #require(scripts.first).source
        try await pfAssertValidPythonSyntax(src, label: "avg_01")
        #expect(src.contains("_ck_inputs.py"))
        #expect(src.contains(#"patients = _ck["patients"]"#))
        #expect(src.contains(#"avg_expected = _ck["avg_expected"]"#))
        // Expected is the bare per-student ref, not a baked literal; tolerance kept.
        #expect(src.contains("expected = avg_expected"))
        #expect(src.contains("tolerance ="))
        #expect(src.contains("student_module.averageAge(patients)"))
    }

    @Test func approximateRendererOmitsPreambleWhenNoPerStudentRefs() throws {
        // A normal approximate family with a literal expected renders unchanged
        // (no preamble) even when the assignment declares per-student names.
        let c = PatternCase(key: "01", label: "x", args: [.double(2.0)], expected: .double(4.0))
        let family = PatternFamily(
            id: "sq", name: "Square", kind: .approximateEquality,
            functionName: "square", paramNames: ["x"], cases: [c])
        let src = try #require(renderPatternFamily(family, perStudentNames: ["patients"], language: .python).first)
            .source
        #expect(!src.contains("_ck_inputs.py"))
        #expect(src.contains("expected = 4.0"))
    }

    @Test(.requiresPython3) func perStudentApproxGradesAgainstCkInputsAtRuntime() async throws {
        let scripts = renderPatternFamily(
            perStudentApproxFamily(), perStudentNames: ["patients", "avg_expected"], language: .python)
        let body = try #require(scripts.first).source
        let ckInputs = """
            # Auto-generated per-student grading inputs (issue #461). Do not edit.
            _ck = {
                "avg_expected": 40.0,
                "patients": [{'age': 40}, {'age': 20}, {'age': 60}],
            }
            """
        let correct = "def averageAge(patients):\n    return sum(p['age'] for p in patients) / len(patients)"
        let buggy = "def averageAge(patients):\n    return sum(p['age'] for p in patients)"
        #expect(try await pfRunGeneratedCase(body: body, ckInputs: ckInputs, student: correct) == .pass)
        #expect(try await pfRunGeneratedCase(body: body, ckInputs: ckInputs, student: buggy) == .fail)
        #expect(try await pfRunGeneratedCase(body: body, ckInputs: nil, student: correct) == .fail)
    }

    // MARK: - unorderedEquality (Slice F)

    private func unorderedFamily() -> PatternFamily {
        let c = PatternCase(
            key: "01", label: "Pick", args: [.array([.int(3), .int(1), .int(2)])],
            expected: .array([.int(1), .int(2), .int(3)]))
        return PatternFamily(
            id: "pick", name: "Pick", kind: .unorderedEquality,
            functionName: "pick", paramNames: ["xs"], cases: [c])
    }

    private func unorderedPerStudentFamily() -> PatternFamily {
        let c = PatternCase(
            key: "01", label: "Find", args: [.null], expected: .null,
            argVarRefs: ["patients"], expectedVarRef: "matches")
        return PatternFamily(
            id: "find", name: "Find", kind: .unorderedEquality,
            functionName: "findByDiag", paramNames: ["patients"], cases: [c])
    }

    @Test func unorderedRendererEmitsCanonicalComparison() async throws {
        let src = try #require(renderPatternFamily(unorderedFamily(), perStudentNames: [], language: .python).first)
            .source
        try await pfAssertValidPythonSyntax(src, label: "pick_01")
        #expect(src.contains("_ck_canon"))
        #expect(src.contains("sort_keys=True"))
        #expect(src.contains("student_module.pick("))
    }

    @Test(.requiresPython3) func unorderedGradesOrderInsensitivelyAtRuntime() async throws {
        let body = try #require(renderPatternFamily(unorderedFamily(), perStudentNames: [], language: .python).first)
            .source
        // Same elements, original (different) order → pass: order is ignored.
        let reordered = "def pick(xs):\n    return list(xs)"
        let sortedFn = "def pick(xs):\n    return sorted(xs)"
        let missing = "def pick(xs):\n    return xs[:2]"
        let notList = "def pick(xs):\n    return 5"
        #expect(try await pfRunGeneratedCase(body: body, ckInputs: nil, student: reordered) == .pass)
        #expect(try await pfRunGeneratedCase(body: body, ckInputs: nil, student: sortedFn) == .pass)
        #expect(try await pfRunGeneratedCase(body: body, ckInputs: nil, student: missing) == .fail)
        #expect(try await pfRunGeneratedCase(body: body, ckInputs: nil, student: notList) == .fail)
    }

    @Test(.requiresPython3) func unorderedPerStudentGradesAtRuntime() async throws {
        let scripts = renderPatternFamily(
            unorderedPerStudentFamily(), perStudentNames: ["patients", "matches"], language: .python)
        let body = try #require(scripts.first).source
        // `matches` lists the two 'A' patients in a different order than the
        // student's filter will produce — order-insensitive compare → pass.
        let ckInputs = """
            _ck = {
                "patients": [{'mrn': '1', 'dx': 'A'}, {'mrn': '2', 'dx': 'B'}, {'mrn': '3', 'dx': 'A'}],
                "matches": [{'mrn': '3', 'dx': 'A'}, {'mrn': '1', 'dx': 'A'}],
            }
            """
        let correct = "def findByDiag(patients):\n    return [p for p in patients if p['dx'] == 'A']"
        let buggy = "def findByDiag(patients):\n    return patients"
        #expect(try await pfRunGeneratedCase(body: body, ckInputs: ckInputs, student: correct) == .pass)
        #expect(try await pfRunGeneratedCase(body: body, ckInputs: ckInputs, student: buggy) == .fail)
        #expect(try await pfRunGeneratedCase(body: body, ckInputs: nil, student: correct) == .fail)
    }

    @Test func validation_unorderedRequiresListExpected() throws {
        let c = PatternCase(key: "01", label: "x", args: [.int(1)], expected: .int(5))
        let family = PatternFamily(
            id: "u", name: "U", kind: .unorderedEquality,
            functionName: "f", paramNames: ["x"], cases: [c])
        #expect {
            try validatePatternFamilies([family], testSuites: [], language: .python)
        } throws: { error in
            #expect("\(error)".contains("must be a list"))
            return true
        }
    }

    @Test func validation_acceptsPerStudentRefsForUnordered() throws {
        try validatePatternFamilies(
            [unorderedPerStudentFamily()], testSuites: [], language: .python,
            perStudentExpressionNames: ["patients", "matches"])
    }

    // MARK: - returnTypeCheck

    private func returnTypeFamily(
        paramNames: [String], args: [JSONValue], expected: JSONValue = .string("int"),
        variables: [FamilyVariable] = []
    ) -> PatternFamily {
        PatternFamily(
            id: "rt", name: "RT", kind: .returnTypeCheck, functionName: "f", paramNames: paramNames,
            cases: [PatternCase(key: "01", label: "t", args: args, expected: expected)],
            variables: variables)
    }

    /// The authored type name is free text, and the `expected_type_name`
    /// declaration puts it in a Python string literal. Without the escape, a
    /// quote in the name ends that literal early. This test reads only that
    /// line: the type check of a name that is not built in interpolates the
    /// name without an escape (`pythonTypeCheckExpression`), so the whole
    /// script is not valid Python for this name.
    @Test func returnTypeCheckEscapesTheTypeNameInItsLiteral() throws {
        let family = returnTypeFamily(paramNames: ["x"], args: [.int(1)], expected: .string(#"Say "hi""#))
        let src = try #require(renderPatternFamily(family, language: .python).first).source
        #expect(src.contains(#"expected_type_name = "Say \"hi\"""#))
        #expect(!src.contains(#"expected_type_name = "Say "hi"""#))
    }

    /// The family variables come first, as Python assignments, with one blank
    /// line between them and the argument declarations. The golden of this
    /// kind has no variables, so only this test reads that block.
    @Test func returnTypeCheckDeclaresTheFamilyVariablesBeforeTheArguments() async throws {
        let family = returnTypeFamily(
            paramNames: ["x"], args: [.int(1)], variables: [FamilyVariable(name: "limit", value: .int(3))])
        let src = try #require(renderPatternFamily(family, language: .python).first).source
        try await pfAssertValidPythonSyntax(src, label: "rt_01")
        #expect(src.contains("limit = 3\n\nx = 1\nexpected_type_name = \"int\""))
    }

    /// A function with no parameters has no argument declarations. The script
    /// says so in a comment where they would be, and calls the function with
    /// no arguments.
    @Test func returnTypeCheckWithNoArgumentsSaysSoInAComment() async throws {
        let family = returnTypeFamily(paramNames: [], args: [])
        let src = try #require(renderPatternFamily(family, language: .python).first).source
        try await pfAssertValidPythonSyntax(src, label: "rt_01")
        #expect(src.contains("\n# (no input arguments)\nexpected_type_name = \"int\""))
        #expect(src.contains("result = student_module.f()"))
    }

    // MARK: - Shared Python template helpers

    /// Each provided argument gets one declaration line, and the call, the
    /// input line and the echo join the arguments with ", ". The input line
    /// and the echo show each value with `!r`, so a string shows its quotes.
    @Test func theCallContextJoinsTheArgumentsWithACommaAndASpace() {
        let family = PatternFamily(
            id: "two", name: "Two", kind: .boundaryEquality, functionName: "f", paramNames: ["a", "b"])
        let c = PatternCase(key: "01", label: "one", args: [.int(1), .string("x")], expected: .int(0))
        let context = callContext(for: family, case: c)
        #expect(context.declLines == "a = 1\nb = \"x\"")
        #expect(context.callArgs == "a, b")
        #expect(context.inputLineLiteral == "f\"\(GeneratedMessage.input)a={a!r}, b={b!r}\\n\"")
        #expect(context.callReprExpr == "{a!r}, {b!r}")
    }

    /// A case with no arguments still has an input line: a plain string that
    /// says there is no input.
    @Test func aCallWithNoArgumentsSaysThereIsNoInput() {
        let family = PatternFamily(id: "none", name: "None", kind: .boundaryEquality, functionName: "f")
        let c = PatternCase(key: "01", label: "one", args: [], expected: .int(0))
        let context = callContext(for: family, case: c)
        #expect(context.declLines.isEmpty)
        #expect(context.callArgs.isEmpty)
        #expect(context.inputLineLiteral == "\"\(GeneratedMessage.input)(no input)\\n\"")
        #expect(context.callReprExpr.isEmpty)
    }

    /// A family variable and a section variable with the same name: the family
    /// line comes last, so it wins (family > section > global).
    @Test func aFamilyVariableIsDeclaredAfterASectionVariableOfTheSameName() {
        let family = PatternFamily(
            id: "v", name: "V", kind: .boundaryEquality, functionName: "f",
            variables: [FamilyVariable(name: "limit", value: .int(2))])
        let decls = combinedVariableDecls(
            sectionVariables: [FamilyVariable(name: "limit", value: .int(1))], family: family, language: .python)
        #expect(decls == "limit = 1\nlimit = 2")
    }

    /// The header escapes a quote in the family name, so the provenance line
    /// stays one well-formed comment.
    @Test func theCaseHeaderEscapesTheFamilyName() {
        let family = PatternFamily(id: "say", name: #"Say "hi""#, kind: .boundaryEquality, functionName: "f")
        let c = PatternCase(key: "01", label: "greets", args: [], expected: .int(0))
        let header = generatedCaseHeader(family: family, case: c, specHash: "abc123")
        #expect(
            header == """
                # Test: greets
                # Generated from pattern family "Say \\"hi\\"" [say] spec_hash=abc123 — edit the family, not this file.
                """)
    }

    /// An empty expected reference is not a reference: the case keeps its
    /// literal expected value.
    @Test func anEmptyExpectedReferenceKeepsTheLiteral() {
        let c = PatternCase(key: "01", label: "one", args: [], expected: .int(7), expectedVarRef: "")
        #expect(expectedExpression(for: c) == "7")
        let bound = PatternCase(key: "02", label: "two", args: [], expected: .int(7), expectedVarRef: "total")
        #expect(expectedExpression(for: bound) == "total")
    }

    /// Only the names that are per-student expressions count, from the
    /// argument references and the expected reference alike, and the result
    /// is sorted.
    @Test func thePerStudentReferencesAreOnlyPerStudentNamesInSortedOrder() {
        let c = PatternCase(
            key: "01", label: "one", args: [.null, .null, .null, .null], expected: .null,
            argVarRefs: ["zeta", "limit", "alpha", nil], expectedVarRef: "mid")
        #expect(perStudentRefsForCase(c, perStudentNames: ["zeta", "alpha", "mid"]) == ["alpha", "mid", "zeta"])
        #expect(perStudentRefsForCase(c, perStudentNames: ["zeta"]) == ["zeta"])
        #expect(perStudentRefsForCase(c, perStudentNames: []).isEmpty)
    }

    /// One key is a one-element tuple (with its trailing comma), so the check
    /// loop iterates over names, not over the letters of one name. Several
    /// keys are joined with ", ", and each binding is on its own line.
    @Test func thePreambleChecksAndBindsEachPerStudentName() {
        let one = PatternCase(key: "01", label: "one", args: [.null], expected: .null, argVarRefs: ["patients"])
        let single = personalizationPreambleForCase(one, perStudentNames: ["patients"])
        #expect(single.contains(#"for _ck_k in ("patients",):"#))
        #expect(single.contains(#"failed(f"Personalization input '{_ck_k}' is unavailable"#))

        let two = PatternCase(
            key: "02", label: "two", args: [.null], expected: .null,
            argVarRefs: ["patients"], expectedVarRef: "adults")
        let pair = personalizationPreambleForCase(two, perStudentNames: ["patients", "adults"])
        #expect(pair.contains(#"for _ck_k in ("adults", "patients"):"#))
        #expect(pair.hasSuffix("adults = _ck[\"adults\"]\npatients = _ck[\"patients\"]"))
    }

    /// The preamble writes each key as an escaped Python string literal.
    @Test func thePreambleEscapesEachKey() {
        let c = PatternCase(key: "01", label: "one", args: [.null], expected: .null, argVarRefs: [#"a"b"#])
        let preamble = personalizationPreambleForCase(c, perStudentNames: [#"a"b"#])
        #expect(preamble.contains(#"for _ck_k in ("a\"b",):"#))
        #expect(preamble.contains(#"_ck["a\"b"]"#))
    }

    // MARK: - boundaryEquality blocks the golden does not reach

    /// The per-student preamble comes first, then the section and family
    /// variables, then the argument declarations, each block followed by one
    /// blank line. This order is deliberate (see the header of
    /// PatternFamilyRenderer+BoundaryEquality.swift): the bytes feed
    /// `spec_hash`. The golden of this kind has no variables and no
    /// per-student input, so only this test pins the order of these blocks.
    @Test func boundaryEqualityPutsThePreambleBeforeTheVariablesAndTheArguments() async throws {
        let family = PatternFamily(
            id: "adults", name: "Adults", kind: .boundaryEquality,
            functionName: "countAdults", paramNames: ["patients"],
            cases: [
                PatternCase(
                    key: "01", label: "Adults", args: [.null], expected: .int(2),
                    argVarRefs: ["patients"])
            ],
            variables: [FamilyVariable(name: "limit", value: .int(3))])
        let src = try #require(
            renderPatternFamily(
                family, sectionVariables: [FamilyVariable(name: "cap", value: .int(9))],
                perStudentNames: ["patients"], language: .python
            ).first
        ).source
        try await pfAssertValidPythonSyntax(src, label: "adults_01")
        #expect(
            src.contains(
                "patients = _ck[\"patients\"]\n\ncap = 9\nlimit = 3\n\npatients = patients\nexpected = 2\n"))
    }

    /// A function with no parameters has no argument declarations. The script
    /// says so in a comment where they would be, and calls the function with
    /// no arguments.
    @Test func boundaryEqualityWithNoArgumentsSaysSoInAComment() async throws {
        let family = PatternFamily(
            id: "none", name: "None", kind: .boundaryEquality, functionName: "f",
            cases: [PatternCase(key: "01", label: "one", args: [], expected: .int(0))])
        let src = try #require(renderPatternFamily(family, language: .python).first).source
        try await pfAssertValidPythonSyntax(src, label: "none_01")
        #expect(src.contains("\n# (no input arguments)\nexpected = 0\n"))
        #expect(src.contains("result = student_module.f()"))
    }

    // MARK: - unorderedEquality blocks the golden does not reach

    /// `unorderedEquality` puts its blocks in the same order as
    /// `boundaryEquality`: the per-student preamble, then the section and
    /// family variables, then the argument declarations, each block followed
    /// by one blank line. A per-student `expected` is the bare name that the
    /// preamble binds. The golden of this kind has no variables and no
    /// per-student input, so only this test pins the order of these blocks.
    @Test func unorderedEqualityPutsThePreambleBeforeTheVariablesAndTheArguments() async throws {
        let family = PatternFamily(
            id: "find", name: "Find", kind: .unorderedEquality,
            functionName: "findByDiag", paramNames: ["patients"],
            cases: [
                PatternCase(
                    key: "01", label: "Find", args: [.null], expected: .null,
                    argVarRefs: ["patients"], expectedVarRef: "matches")
            ],
            variables: [FamilyVariable(name: "limit", value: .int(3))])
        let src = try #require(
            renderPatternFamily(
                family, sectionVariables: [FamilyVariable(name: "cap", value: .int(9))],
                perStudentNames: ["patients", "matches"], language: .python
            ).first
        ).source
        try await pfAssertValidPythonSyntax(src, label: "find_01")
        #expect(
            src.contains(
                "matches = _ck[\"matches\"]\npatients = _ck[\"patients\"]\n\ncap = 9\nlimit = 3\n\n"
                    + "patients = patients\nexpected = matches\n"))
    }

    /// An `unorderedEquality` function with no parameters has no argument
    /// declarations. The script says so in a comment where they would be,
    /// and calls the function with no arguments.
    @Test func unorderedEqualityWithNoArgumentsSaysSoInAComment() async throws {
        let family = PatternFamily(
            id: "none", name: "None", kind: .unorderedEquality, functionName: "f",
            cases: [PatternCase(key: "01", label: "one", args: [], expected: .array([.int(1)]))])
        let src = try #require(renderPatternFamily(family, language: .python).first).source
        try await pfAssertValidPythonSyntax(src, label: "none_01")
        #expect(src.contains("\n# (no input arguments)\nexpected = [1]\n"))
        #expect(src.contains("result = student_module.f()"))
    }

}
