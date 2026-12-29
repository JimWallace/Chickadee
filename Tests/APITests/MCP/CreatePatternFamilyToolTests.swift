// Tests for CreatePatternFamilyTool (creating a brand-new pattern family),
// backed by a real test database.

import ChickadeeTestSupport
import Core
import Fluent
import Foundation
import Testing
import Vapor

@testable import APIServer

@Suite struct CreatePatternFamilyToolTests {
    // Declared, because `create_assignment` requires a language and there is no
    // door that produces an assignment without an answer. A family save on an
    // assignment whose author chose "None" is refused, and that case has its own
    // test rather than being every test's accidental starting state.
    private let emptyManifest =
        TestManifests.pythonDeclaredEmpty

    /// Course + enrolled instructor + setup with an EMPTY suite + assignment.
    /// Optionally seeds global `=` expressions so personalized cases can resolve.
    private func fixture(
        on app: Application, expressions: [PersonalizationExpression] = []
    ) async throws -> APIAssignment {
        let assignment = try await seedMCPAssignment(on: app, setupID: "setup_pf", manifest: emptyManifest)
        let setup = try #require(try await APITestSetup.find("setup_pf", on: app.db))
        try await pfWriteEmptyZip(at: app.testSetupsDirectory + "setup_pf.zip")
        if !expressions.isEmpty {
            try await applyPatternFamilies(
                to: setup, nextFamilies: [], authoredItems: [],
                globalExpressions: expressions, on: app.db)
        }
        return assignment
    }

    private func reloadFamily(
        _ assignment: APIAssignment, id: String, on db: any Database
    ) async throws -> PatternFamily {
        let reloaded = try #require(try await APITestSetup.find(assignment.testSetupID, on: db))
        let items = await buildSuitePayload(fromManifest: reloaded.manifest).items
        return try #require(items.compactMap(\.family).first { $0.id == id })
    }

    @Test func createsANewBoundaryFamily() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            let output = try await CreatePatternFamilyTool().execute(
                CreatePatternFamilyTool.Input(
                    assignmentPublicID: assignment.publicID, id: "classify", name: "Classify",
                    kind: "boundary_equality", function: "classify", paramNames: ["x"],
                    defaultTier: "public", defaultPoints: 2, tolerance: nil, sectionID: nil,
                    dependsOn: nil, variables: nil,
                    cases: [
                        CreatePatternFamilyTool.CaseInput(
                            key: "01", label: "one", args: [.int(1)], expected: .string("one"),
                            argVarRefs: nil, argsProvided: nil, expectedVarRef: nil, points: nil,
                            tier: nil, enabled: nil)
                    ]),
                mcpContext(app))
            #expect(output.familyID == "classify")
            #expect(output.kind == "boundary_equality")
            #expect(output.caseKeys == ["01"])

            let family = try await reloadFamily(assignment, id: "classify", on: app.db)
            #expect(family.functionName == "classify")
            #expect(family.defaults.points == 2)
            #expect(family.cases.first?.expected == .string("one"))
            #expect(family.cases.first?.args == [.int(1)])
        }
    }

    /// Adding a family with graded cases closes a currently-open assignment so
    /// students can't submit against the not-yet-revalidated suite, and reports it.
    @Test func closesAnOpenAssignment() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            #expect(assignment.visibility == .open)  // makeTestAssignment defaults isOpen: true

            let output = try await CreatePatternFamilyTool().execute(
                CreatePatternFamilyTool.Input(
                    assignmentPublicID: assignment.publicID, id: "classify", name: "Classify",
                    kind: "boundary_equality", function: "classify", paramNames: ["x"],
                    cases: [
                        CreatePatternFamilyTool.CaseInput(
                            key: "01", args: [.int(1)], expected: .string("one"))
                    ]),
                mcpContext(app))
            #expect(output.assignmentClosed)

            let reloaded = try #require(try await APIAssignment.find(assignment.id, on: app.db))
            #expect(reloaded.visibility == .closed)
        }
    }

    /// Adding a family auto-re-grades existing student submissions against the
    /// new suite (the automatic equivalent of the "Retest all" button).
    @Test func reGradesExistingSubmissions() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            let student = try await makeTestUser(on: app, username: "stu", role: "student")
            try await makeTestSubmission(
                on: app, id: "sub_pf", setupID: assignment.testSetupID,
                userID: try student.requireID(), status: "complete")

            _ = try await CreatePatternFamilyTool().execute(
                CreatePatternFamilyTool.Input(
                    assignmentPublicID: assignment.publicID, id: "classify", name: "Classify",
                    kind: "boundary_equality", function: "classify", paramNames: ["x"],
                    cases: [
                        CreatePatternFamilyTool.CaseInput(
                            key: "01", args: [.int(1)], expected: .string("one"))
                    ]),
                mcpContext(app))

            let reloaded = try #require(try await APISubmission.find("sub_pf", on: app.db))
            #expect(reloaded.status == "pending")
        }
    }

    @Test func createsPersonalizedBoundaryFamily() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(
                on: app,
                expressions: [PersonalizationExpression(name: "exp_val", expression: "seed % 5")])
            _ = try await CreatePatternFamilyTool().execute(
                CreatePatternFamilyTool.Input(
                    assignmentPublicID: assignment.publicID, id: "perstud", name: "Per Student",
                    kind: "boundary_equality", function: "f", paramNames: ["x"],
                    defaultTier: nil, defaultPoints: nil, tolerance: nil, sectionID: nil,
                    dependsOn: nil, variables: nil,
                    cases: [
                        CreatePatternFamilyTool.CaseInput(
                            key: "01", label: nil, args: [.int(0)], expected: nil,
                            argVarRefs: nil, argsProvided: nil, expectedVarRef: "exp_val",
                            points: nil, tier: nil, enabled: nil)
                    ]),
                mcpContext(app))
            let family = try await reloadFamily(assignment, id: "perstud", on: app.db)
            #expect(family.cases.first?.expectedVarRef == "exp_val")
        }
    }

    @Test func createsFamilyWithDefaultAndPerCaseHints() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            _ = try await CreatePatternFamilyTool().execute(
                CreatePatternFamilyTool.Input(
                    assignmentPublicID: assignment.publicID, id: "hinted", name: "Hinted",
                    kind: "boundary_equality", function: "f", paramNames: ["x"],
                    defaultTier: "release", defaultPoints: 1, defaultHint: "mind the boundary",
                    cases: [
                        CreatePatternFamilyTool.CaseInput(
                            key: "01", label: "edge", args: [.int(1)], expected: .string("one"),
                            hint: "1 is the lower edge"),
                        CreatePatternFamilyTool.CaseInput(
                            key: "02", label: "plain", args: [.int(2)], expected: .string("two")),
                    ]),
                mcpContext(app))

            let family = try await reloadFamily(assignment, id: "hinted", on: app.db)
            #expect(family.defaults.hint == "mind the boundary")
            let c1 = try #require(family.cases.first { $0.key == "01" })
            #expect(c1.hint == "1 is the lower edge")
            #expect(c1.resolvedHint(defaults: family.defaults) == "1 is the lower edge")
            // Case 02 has no per-case hint; it inherits the family default.
            let c2 = try #require(family.cases.first { $0.key == "02" })
            #expect(c2.hint == nil)
            #expect(c2.resolvedHint(defaults: family.defaults) == "mind the boundary")
        }
    }

    @Test func createsFamilyWithDefaultAndPerCaseTimeLimits() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            _ = try await CreatePatternFamilyTool().execute(
                CreatePatternFamilyTool.Input(
                    assignmentPublicID: assignment.publicID, id: "timed", name: "Timed",
                    kind: "boundary_equality", function: "f", paramNames: ["x"],
                    defaultTimeLimitSeconds: 30,
                    cases: [
                        CreatePatternFamilyTool.CaseInput(
                            key: "01", args: [.int(1)], expected: .string("one"),
                            timeLimitSeconds: 120),
                        CreatePatternFamilyTool.CaseInput(
                            key: "02", args: [.int(2)], expected: .string("two")),
                    ]),
                mcpContext(app))

            let family = try await reloadFamily(assignment, id: "timed", on: app.db)
            #expect(family.defaults.timeLimitSeconds == 30)
            #expect(family.cases.first { $0.key == "01" }?.timeLimitSeconds == 120)
            // Case 02 has no override → resolves to the family default.
            let c2 = try #require(family.cases.first { $0.key == "02" })
            #expect(c2.timeLimitSeconds == nil)
            #expect(c2.resolvedTimeLimit(defaults: family.defaults) == 30)

            // get_suite surfaces the values on the returned family spec.
            let readCtx = mcpContext(app, scopes: [.read])
            let suite = try await GetSuiteTool().execute(
                GetSuiteTool.Input(assignmentPublicID: assignment.publicID), readCtx)
            let famRow = try #require(suite.items.compactMap(\.family).first { $0.id == "timed" })
            #expect(famRow.defaults.timeLimitSeconds == 30)
            #expect(famRow.cases.first { $0.key == "01" }?.timeLimitSeconds == 120)
        }
    }

    @Test func rejectsOutOfRangeTimeLimitOnCreate() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            await #expect(throws: MCPToolError.self) {
                _ = try await CreatePatternFamilyTool().execute(
                    CreatePatternFamilyTool.Input(
                        assignmentPublicID: assignment.publicID, id: "bad", name: "Bad",
                        kind: "boundary_equality", function: "f", paramNames: ["x"],
                        defaultTimeLimitSeconds: 9999,
                        cases: [
                            CreatePatternFamilyTool.CaseInput(
                                key: "01", args: [.int(1)], expected: .string("one"))
                        ]),
                    mcpContext(app))
            }
        }
    }

    @Test func blankPerCaseHintIsStoredAsNil() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            _ = try await CreatePatternFamilyTool().execute(
                CreatePatternFamilyTool.Input(
                    assignmentPublicID: assignment.publicID, id: "blank", name: "Blank",
                    kind: "boundary_equality", function: "f", paramNames: ["x"],
                    defaultHint: "",
                    cases: [
                        CreatePatternFamilyTool.CaseInput(
                            key: "01", args: [.int(1)], expected: .string("one"), hint: "")
                    ]),
                mcpContext(app))
            let family = try await reloadFamily(assignment, id: "blank", on: app.db)
            // An empty hint normalizes to nil rather than a blank "💡 Hint".
            #expect(family.defaults.hint == nil)
            #expect(family.cases.first?.hint == nil)
        }
    }

    @Test func rejectsDuplicateFamilyID() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            let make = {
                try await CreatePatternFamilyTool().execute(
                    CreatePatternFamilyTool.Input(
                        assignmentPublicID: assignment.publicID, id: "dup", name: "Dup",
                        kind: "boundary_equality", function: "f", paramNames: ["x"],
                        defaultTier: nil, defaultPoints: nil, tolerance: nil, sectionID: nil,
                        dependsOn: nil, variables: nil,
                        cases: [
                            CreatePatternFamilyTool.CaseInput(
                                key: "01", label: nil, args: [.int(1)], expected: .int(1),
                                argVarRefs: nil, argsProvided: nil, expectedVarRef: nil,
                                points: nil, tier: nil, enabled: nil)
                        ]),
                    mcpContext(app))
            }
            _ = try await make()
            await #expect(throws: MCPToolError.self) { _ = try await make() }
        }
    }

    @Test func duplicateCaseKeyThrows() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            await #expect(throws: MCPToolError.self) {
                _ = try await CreatePatternFamilyTool().execute(
                    CreatePatternFamilyTool.Input(
                        assignmentPublicID: assignment.publicID, id: "f", name: "F",
                        kind: "boundary_equality", function: "f", paramNames: ["x"],
                        defaultTier: nil, defaultPoints: nil, tolerance: nil, sectionID: nil,
                        dependsOn: nil, variables: nil,
                        cases: [
                            CreatePatternFamilyTool.CaseInput(
                                key: "01", label: nil, args: [.int(1)], expected: .int(1),
                                argVarRefs: nil, argsProvided: nil, expectedVarRef: nil,
                                points: nil, tier: nil, enabled: nil),
                            CreatePatternFamilyTool.CaseInput(
                                key: "01", label: nil, args: [.int(2)], expected: .int(2),
                                argVarRefs: nil, argsProvided: nil, expectedVarRef: nil,
                                points: nil, tier: nil, enabled: nil),
                        ]),
                    mcpContext(app))
            }
        }
    }

    @Test func wrongArgCountThrows() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            // Declares one param but the case passes two args — rejected by the
            // per-kind validation that runs on save (mapped from Vapor Abort).
            await #expect(throws: MCPToolError.self) {
                _ = try await CreatePatternFamilyTool().execute(
                    CreatePatternFamilyTool.Input(
                        assignmentPublicID: assignment.publicID, id: "arity", name: "Arity",
                        kind: "boundary_equality", function: "f", paramNames: ["x"],
                        defaultTier: nil, defaultPoints: nil, tolerance: nil, sectionID: nil,
                        dependsOn: nil, variables: nil,
                        cases: [
                            CreatePatternFamilyTool.CaseInput(
                                key: "01", label: nil, args: [.int(1), .int(2)], expected: .int(1),
                                argVarRefs: nil, argsProvided: nil, expectedVarRef: nil,
                                points: nil, tier: nil, enabled: nil)
                        ]),
                    mcpContext(app))
            }
        }
    }

    /// `argsProvided` and `argVarRefs` run parallel to `args`, one entry per
    /// argument. An array of another length is refused with the field named,
    /// before anything is saved.
    @Test(
        arguments: [
            ([false], nil, "argsProvided length (1) must match args length (2)"),
            (nil, ["n", nil, nil], "argVarRefs length (3) must match args length (2)"),
        ] as [([Bool]?, [String?]?, String)])
    func aParallelArrayOfAnotherLengthThrows(
        argsProvided: [Bool]?, argVarRefs: [String?]?, detail expected: String
    ) async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            let error = await #expect(throws: MCPToolError.self) {
                _ = try await CreatePatternFamilyTool().execute(
                    CreatePatternFamilyTool.Input(
                        assignmentPublicID: assignment.publicID, id: "par", name: "Par",
                        kind: "boundary_equality", function: "f", paramNames: ["x", "y"],
                        defaultTier: nil, defaultPoints: nil, tolerance: nil, sectionID: nil,
                        dependsOn: nil, variables: nil,
                        cases: [
                            CreatePatternFamilyTool.CaseInput(
                                key: "01", label: nil, args: [.int(1), .int(2)], expected: .int(3),
                                argVarRefs: argVarRefs, argsProvided: argsProvided, expectedVarRef: nil,
                                points: nil, tier: nil, enabled: nil)
                        ]),
                    mcpContext(app))
            }
            guard case .invalidArguments(let detail) = error else {
                Issue.record("expected invalidArguments, got \(String(describing: error))")
                return
            }
            #expect(detail == "case '01': \(expected).")
            let setup = try #require(try await APITestSetup.find(assignment.testSetupID, on: app.db))
            #expect(await buildSuitePayload(fromManifest: setup.manifest).items.isEmpty, "nothing was saved")
        }
    }

    /// Arrays of the right length are kept, entry for entry.
    @Test func parallelArraysOfTheRightLengthAreStored() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            _ = try await CreatePatternFamilyTool().execute(
                CreatePatternFamilyTool.Input(
                    assignmentPublicID: assignment.publicID, id: "par", name: "Par",
                    kind: "boundary_equality", function: "f", paramNames: ["x", "y"],
                    cases: [
                        CreatePatternFamilyTool.CaseInput(
                            key: "01", args: [.int(1), .int(2)], expected: .int(3),
                            argsProvided: [true, true])
                    ]),
                mcpContext(app))
            let family = try await reloadFamily(assignment, id: "par", on: app.db)
            let only = try #require(family.cases.first)
            #expect(only.argsProvided == [true, true])
            #expect(only.argVarRefs == [nil, nil])
        }
    }

    /// The input checks that run before the assignment is read: a blank
    /// family id, no cases, and a blank or repeated case key.
    @Test(
        arguments: [
            ("  ", ["01"], "Family id must not be empty."),
            ("fam", [], "Provide at least one case."),
            ("fam", ["01", " "], "A case key must not be empty."),
            ("fam", ["01", "01 "], "Duplicate case key \"01\"."),
        ] as [(String, [String], String)])
    func malformedInputIsRefusedByName(id: String, keys: [String], detail expected: String) async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            let error = await #expect(throws: MCPToolError.self) {
                _ = try await CreatePatternFamilyTool().execute(
                    CreatePatternFamilyTool.Input(
                        assignmentPublicID: assignment.publicID, id: id, name: "Fam",
                        kind: "boundary_equality", function: "f", paramNames: ["x"],
                        cases: keys.map {
                            CreatePatternFamilyTool.CaseInput(key: $0, args: [.int(1)], expected: .int(1))
                        }),
                    mcpContext(app))
            }
            guard case .invalidArguments(let detail) = error else {
                throw IssueRecorded("expected invalidArguments, got \(String(describing: error))")
            }
            #expect(detail == expected)
        }
    }

    @Test func unknownKindThrows() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            await #expect(throws: MCPToolError.self) {
                _ = try await CreatePatternFamilyTool().execute(
                    CreatePatternFamilyTool.Input(
                        assignmentPublicID: assignment.publicID, id: "k", name: "K",
                        kind: "bogus_kind", function: "f", paramNames: ["x"],
                        defaultTier: nil, defaultPoints: nil, tolerance: nil, sectionID: nil,
                        dependsOn: nil, variables: nil,
                        cases: [
                            CreatePatternFamilyTool.CaseInput(
                                key: "01", label: nil, args: [.int(1)], expected: .int(1),
                                argVarRefs: nil, argsProvided: nil, expectedVarRef: nil,
                                points: nil, tier: nil, enabled: nil)
                        ]),
                    mcpContext(app))
            }
        }
    }

    @Test func createsFamilyWithDefaultAndPerCaseFailureDetail() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            _ = try await CreatePatternFamilyTool().execute(
                CreatePatternFamilyTool.Input(
                    assignmentPublicID: assignment.publicID, id: "masked", name: "Masked",
                    kind: "boundary_equality", function: "f", paramNames: ["x"],
                    defaultFailureDetail: "actualOnly",
                    cases: [
                        CreatePatternFamilyTool.CaseInput(
                            key: "01", args: [.int(1)], expected: .string("one"),
                            failureDetail: "verdictOnly"),
                        CreatePatternFamilyTool.CaseInput(
                            key: "02", args: [.int(2)], expected: .string("two"),
                            failureDetail: "full"),
                    ]),
                mcpContext(app))
            let family = try await reloadFamily(assignment, id: "masked", on: app.db)
            #expect(family.defaults.failureDetail == .actualOnly)
            #expect(family.cases.first { $0.key == "01" }?.failureDetail == .verdictOnly)
            // "full" on a case means no per-case value, so the default applies.
            let c2 = try #require(family.cases.first { $0.key == "02" })
            #expect(c2.failureDetail == nil)
            #expect(c2.resolvedFailureDetail(defaults: family.defaults) == .actualOnly)
        }
    }

    /// A `program_io` family calls no function: it stores the comparison, one
    /// string arg per case (the stdin text) and a string expected.
    @Test func createsAProgramIOFamilyWithItsComparison() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            let output = try await CreatePatternFamilyTool().execute(
                CreatePatternFamilyTool.Input(
                    assignmentPublicID: assignment.publicID, id: "io", name: "Adds two numbers",
                    kind: "program_io", function: nil, paramNames: ["stdin"],
                    ioComparison: "included",
                    cases: [
                        CreatePatternFamilyTool.CaseInput(
                            key: "01", label: "sum", args: [.string("3\n4\n")], expected: .string("7"),
                            argVarRefs: nil, argsProvided: nil, expectedVarRef: nil, points: nil,
                            tier: nil, enabled: nil)
                    ]),
                mcpContext(app))
            #expect(output.kind == "program_io")

            let family = try await reloadFamily(assignment, id: "io", on: app.db)
            #expect(family.kind == .programIO)
            #expect(family.ioComparison == .included)
            #expect(family.cases.first?.args == [.string("3\n4\n")])
        }
    }

    @Test func rejectsAnUnknownIOComparison() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            await #expect(throws: (any Error).self) {
                try await CreatePatternFamilyTool().execute(
                    CreatePatternFamilyTool.Input(
                        assignmentPublicID: assignment.publicID, id: "io", name: "IO",
                        kind: "program_io", paramNames: ["stdin"], ioComparison: "fuzzy",
                        cases: [
                            CreatePatternFamilyTool.CaseInput(
                                key: "01", label: "sum", args: [.string("")], expected: .string("7"),
                                argVarRefs: nil, argsProvided: nil, expectedVarRef: nil, points: nil,
                                tier: nil, enabled: nil)
                        ]),
                    mcpContext(app))
            }
        }
    }
}
