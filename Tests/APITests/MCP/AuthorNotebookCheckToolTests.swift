// Tests for AuthorNotebookCheckTool (create/replace a notebook check), backed by
// a real test database.

import ChickadeeTestSupport
import Core
import Fluent
import Foundation
import Testing
import Vapor

@testable import APIServer

@Suite struct AuthorNotebookCheckToolTests {
    private let emptyManifest =
        TestManifests.pythonDeclaredEmpty

    private func fixture(on app: Application) async throws -> APIAssignment {
        let assignment = try await seedMCPAssignment(
            on: app, setupID: "setup_nc", manifest: emptyManifest)
        try await pfWriteEmptyZip(at: app.testSetupsDirectory + "setup_nc.zip")
        return assignment
    }

    private func reloadCheck(
        _ assignment: APIAssignment, id: String, on db: any Database
    ) async throws -> NotebookCheck {
        let reloaded = try #require(try await APITestSetup.find(assignment.testSetupID, on: db))
        let items = await buildSuitePayload(fromManifest: reloaded.manifest).items
        return try #require(items.compactMap(\.check).first { $0.id == id })
    }

    @Test func createsADataFrameShapeCheckAndCloses() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            #expect(assignment.visibility == .open)

            let out = try await AuthorNotebookCheckTool().execute(
                .init(
                    assignmentPublicID: assignment.publicID, id: "df_shape", kind: "data_frame_shape",
                    variable: "df", expectedRows: 250, expectedCols: 13),
                mcpContext(app))
            #expect(out.created)
            #expect(out.kind == "data_frame_shape")
            #expect(out.assignmentClosed)

            let check = try await reloadCheck(assignment, id: "df_shape", on: app.db)
            #expect(check.variable == "df")
            #expect(check.expectedRows == 250)
            #expect(check.expectedCols == 13)

            let reloaded = try #require(try await APIAssignment.find(assignment.id, on: app.db))
            #expect(reloaded.visibility == .closed)
        }
    }

    @Test func replacesAnExistingCheckByID() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            _ = try await AuthorNotebookCheckTool().execute(
                .init(
                    assignmentPublicID: assignment.publicID, id: "df_shape", kind: "data_frame_shape",
                    variable: "df", expectedRows: 1, expectedCols: 1),
                mcpContext(app))

            let out = try await AuthorNotebookCheckTool().execute(
                .init(
                    assignmentPublicID: assignment.publicID, id: "df_shape", kind: "data_frame_shape",
                    variable: "df", expectedRows: 9, expectedCols: 2),
                mcpContext(app))
            #expect(!out.created)

            let check = try await reloadCheck(assignment, id: "df_shape", on: app.db)
            #expect(check.expectedRows == 9)
            #expect(check.expectedCols == 2)

            // Replace, not append: still exactly one check row.
            let setup = try #require(try await APITestSetup.find(assignment.testSetupID, on: app.db))
            await #expect(buildSuitePayload(fromManifest: setup.manifest).items.compactMap(\.check).count == 1)
        }
    }

    @Test func figureCountCheck() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            let out = try await AuthorNotebookCheckTool().execute(
                .init(assignmentPublicID: assignment.publicID, id: "figs", kind: "figure_count", minFigures: 2),
                mcpContext(app))
            #expect(out.created)
            let check = try await reloadCheck(assignment, id: "figs", on: app.db)
            #expect(check.minFigures == 2)
        }
    }

    @Test func setsCheckTimeLimitAndSurfacesInGetSuite() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            _ = try await AuthorNotebookCheckTool().execute(
                .init(
                    assignmentPublicID: assignment.publicID, id: "figs", kind: "figure_count",
                    timeLimitSeconds: 45, minFigures: 2),
                mcpContext(app))
            let check = try await reloadCheck(assignment, id: "figs", on: app.db)
            #expect(check.timeLimitSeconds == 45)

            // get_suite returns the value on the check spec.
            let readCtx = mcpContext(app, scopes: [.read])
            let suite = try await GetSuiteTool().execute(
                GetSuiteTool.Input(assignmentPublicID: assignment.publicID), readCtx)
            let row = try #require(suite.items.compactMap(\.check).first { $0.id == "figs" })
            #expect(row.timeLimitSeconds == 45)
        }
    }

    @Test func rejectsOutOfRangeCheckTimeLimit() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            await #expect(throws: MCPToolError.self) {
                _ = try await AuthorNotebookCheckTool().execute(
                    .init(
                        assignmentPublicID: assignment.publicID, id: "figs", kind: "figure_count",
                        timeLimitSeconds: 601, minFigures: 1),
                    mcpContext(app))
            }
        }
    }

    @Test func rejectsUnknownKind() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            await #expect(throws: MCPToolError.self) {
                _ = try await AuthorNotebookCheckTool().execute(
                    .init(assignmentPublicID: assignment.publicID, id: "x", kind: "not_a_kind"),
                    mcpContext(app))
            }
        }
    }

    @Test func rejectsMalformedSpec() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            // data_frame_shape requires variable + expectedRows + expectedCols; omit them.
            await #expect(throws: MCPToolError.self) {
                _ = try await AuthorNotebookCheckTool().execute(
                    .init(assignmentPublicID: assignment.publicID, id: "bad", kind: "data_frame_shape"),
                    mcpContext(app))
            }
        }
    }

    private func invalidArgumentsDetail(
        _ input: AuthorNotebookCheckTool.Input, on app: Application
    ) async throws -> String {
        let error = await #expect(throws: MCPToolError.self) {
            _ = try await AuthorNotebookCheckTool().execute(input, mcpContext(app))
        }
        guard case .invalidArguments(let detail) = error else {
            throw IssueRecorded("expected invalidArguments, got \(String(describing: error))")
        }
        return detail
    }

    /// An id of only spaces is refused before anything is saved.
    @Test func rejectsABlankCheckID() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            let detail = try await invalidArgumentsDetail(
                .init(assignmentPublicID: assignment.publicID, id: "   ", kind: "figure_count", minFigures: 1),
                on: app)
            #expect(detail == "Check id must not be empty.")
        }
    }

    /// A section must exist before a check is placed in it.
    @Test func rejectsAnUnknownSection() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            let detail = try await invalidArgumentsDetail(
                .init(
                    assignmentPublicID: assignment.publicID, id: "figs", kind: "figure_count",
                    sectionID: "no-such-section", minFigures: 1),
                on: app)
            #expect(detail.hasPrefix("No section with id \"no-such-section\"."))
            let setup = try #require(try await APITestSetup.find(assignment.testSetupID, on: app.db))
            #expect(await buildSuitePayload(fromManifest: setup.manifest).items.isEmpty, "nothing was saved")
        }
    }

    /// A new check goes directly after the last row of its section, so the
    /// section stays one block, and it keeps the tier and column match it
    /// was given.
    @Test func aNewCheckJoinsTheEndOfItsSection() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            let section = try await CreateSuiteSectionTool().execute(
                .init(assignmentPublicID: assignment.publicID, name: "Question 1"), mcpContext(app))
            _ = try await AuthorNotebookCheckTool().execute(
                .init(
                    assignmentPublicID: assignment.publicID, id: "first", kind: "figure_count",
                    sectionID: section.sectionID, minFigures: 1),
                mcpContext(app))
            _ = try await AuthorNotebookCheckTool().execute(
                .init(assignmentPublicID: assignment.publicID, id: "loose", kind: "figure_count", minFigures: 1),
                mcpContext(app))
            _ = try await AuthorNotebookCheckTool().execute(
                .init(
                    assignmentPublicID: assignment.publicID, id: "cols", kind: "data_frame_columns",
                    tier: "release", sectionID: section.sectionID, variable: "df",
                    expectedColumns: ["a", "b"], columnMatch: "superset"),
                mcpContext(app))

            let setup = try #require(try await APITestSetup.find(assignment.testSetupID, on: app.db))
            let checks = await buildSuitePayload(fromManifest: setup.manifest).items.compactMap(\.check)
            #expect(checks.map(\.id) == ["first", "cols", "loose"])
            let cols = try #require(checks.first { $0.id == "cols" })
            #expect(cols.sectionID == section.sectionID)
            #expect(cols.tier == .release)
            #expect(cols.columnMatch == .superset)
        }
    }

    /// A tier or a column match that is not a known value is refused.
    @Test(arguments: [("secretive", nil), (nil, "loose")] as [(String?, String?)])
    func rejectsAnUnknownTierOrColumnMatch(tier: String?, columnMatch: String?) async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            await #expect(throws: MCPToolError.self) {
                _ = try await AuthorNotebookCheckTool().execute(
                    .init(
                        assignmentPublicID: assignment.publicID, id: "cols", kind: "data_frame_columns",
                        tier: tier, variable: "df", expectedColumns: ["a"], columnMatch: columnMatch),
                    mcpContext(app))
            }
        }
    }

    @Test func setsCheckFailureDetailAndSurfacesInGetSuite() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            _ = try await AuthorNotebookCheckTool().execute(
                .init(
                    assignmentPublicID: assignment.publicID, id: "figs", kind: "figure_count",
                    failureDetail: "verdictOnly", minFigures: 2),
                mcpContext(app))
            let check = try await reloadCheck(assignment, id: "figs", on: app.db)
            #expect(check.failureDetail == .verdictOnly)

            let readCtx = mcpContext(app, scopes: [.read])
            let suite = try await GetSuiteTool().execute(
                GetSuiteTool.Input(assignmentPublicID: assignment.publicID), readCtx)
            let row = try #require(suite.items.first { $0.check?.id == "figs" })
            #expect(row.failureDetail == "verdictOnly")
        }
    }
}
