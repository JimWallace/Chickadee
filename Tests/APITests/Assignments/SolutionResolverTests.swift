// Every question about an assignment's reference solution searches the same
// sources (#2488).
//
// Four functions used to search for the solution, over three different source
// lists. With only the unvalidated draft on disk, the `afterDue` guard said
// there was a solution and the reveal page served the draft, but MCP
// `get_solution` said there was none.

import Core
import Fluent
import Foundation
import Testing
import Vapor

@testable import APIServer

@Suite(.serialized) struct SolutionResolverTests {

    private let draftNotebook = #"""
        {"nbformat":4,"nbformat_minor":5,"metadata":{},"cells":[
        {"cell_type":"code","metadata":{},"source":["answer = 42\n"],"outputs":[],"execution_count":null}
        ]}
        """#

    /// An assignment whose only solution is the draft written by "create
    /// solution".
    private func draftOnlyAssignment(on app: Application) async throws -> (APIAssignment, APITestSetup) {
        let course = try await makeTestCourse(on: app, code: "CS246", name: "OOP")
        let courseID = try course.requireID()
        let tester = try await makeTestUser(on: app, username: "tester", role: "instructor")
        try await makeTestEnrollment(on: app, userID: tester.requireID(), courseID: courseID)
        let setup = try await makeTestSetup(on: app, id: "setup_draft_sol", courseID: courseID)
        let assignment = try await makeTestAssignment(
            on: app, testSetupID: "setup_draft_sol", courseID: courseID, title: "Lab")
        _ = try ensureDraftNotebookDirectory(
            testSetupsDirectory: app.testSetupsDirectory, setupID: "setup_draft_sol")
        try Data(draftNotebook.utf8).write(
            to: URL(
                fileURLWithPath: draftSolutionNotebookPath(
                    testSetupsDirectory: app.testSetupsDirectory, setupID: "setup_draft_sol")))
        return (assignment, setup)
    }

    @Test func aDraftOnlySolutionIsFoundByEveryReader() async throws {
        try await withTestApp { app in
            let (assignment, setup) = try await draftOnlyAssignment(on: app)

            #expect(
                try await assignmentHasSolution(
                    assignment: assignment, db: app.db, testSetupsDirectory: app.testSetupsDirectory))
            let served = try await solutionNotebookData(
                for: assignment, setup: setup, db: app.db, testSetupsDirectory: app.testSetupsDirectory)
            #expect(!served.isEmpty)

            let output = try await GetSolutionTool().execute(
                GetSolutionTool.Input(assignmentPublicID: assignment.publicID),
                mcpContext(app, scopes: [.read]))
            #expect(output.cellCount == 1)
        }
    }

    /// A validation run uses only a validation submission, never the draft.
    @Test func aValidationRunDoesNotUseTheDraft() async throws {
        try await withTestApp { app in
            let (assignment, _) = try await draftOnlyAssignment(on: app)
            #expect(try await loadExistingSolution(assignment: assignment, on: app.db) == nil)
        }
    }

    /// The search order is fixed: the linked validation run wins over the
    /// draft.
    @Test func theLinkedValidationRunComesBeforeTheDraft() async throws {
        try await withTestApp { app in
            let (assignment, _) = try await draftOnlyAssignment(on: app)
            let path = app.submissionsDirectory + "sub_linked.ipynb"
            try Data(draftNotebook.utf8).write(to: URL(fileURLWithPath: path))
            try await APISubmission(
                id: "sub_linked", testSetupID: "setup_draft_sol", zipPath: path, attemptNumber: 1,
                filename: "validated.ipynb", userID: nil, kind: APISubmission.Kind.validation
            ).save(on: app.db)
            assignment.validationSubmissionID = "sub_linked"
            try await assignment.save(on: app.db)

            let found = try #require(
                try await resolveSolution(
                    at: SolutionLocation(assignment), sources: SolutionSource.any, db: app.db,
                    testSetupsDirectory: app.testSetupsDirectory))
            #expect(found.source == .linkedValidation)
            #expect(found.filename == "validated.ipynb")
        }
    }

    /// `existingSolutionFilename` with no linked run takes a validation
    /// submission of this setup. A validation run of another setup
    /// and a student submission of this setup are not solutions.
    @Test func theFallbackFilenameIsAValidationRunOfThisSetupOnly() async throws {
        try await withTestApp { app in
            let (assignment, _) = try await draftOnlyAssignment(on: app)
            _ = try await makeTestSetup(on: app, id: "setup_other_sol", courseID: assignment.courseID)
            try await APISubmission(
                id: "sub_other_setup", testSetupID: "setup_other_sol", zipPath: "", attemptNumber: 1,
                filename: "other.ipynb", userID: nil, kind: APISubmission.Kind.validation
            ).save(on: app.db)
            try await APISubmission(
                id: "sub_student", testSetupID: "setup_draft_sol", zipPath: "", attemptNumber: 1,
                filename: "student.ipynb", userID: nil, kind: APISubmission.Kind.student
            ).save(on: app.db)

            #expect(try await existingSolutionFilename(assignment: assignment, on: app.db) == nil)

            try await APISubmission(
                id: "sub_own_validation", testSetupID: "setup_draft_sol", zipPath: "", attemptNumber: 1,
                filename: "mine.ipynb", userID: nil, kind: APISubmission.Kind.validation
            ).save(on: app.db)
            #expect(try await existingSolutionFilename(assignment: assignment, on: app.db) == "mine.ipynb")
        }
    }

    /// Either field that records a validation run is enough to say there is a
    /// solution. With neither, and nothing on file, there is none.
    @Test func eitherValidationFieldAloneMeansThereIsASolution() async throws {
        try await withTestApp { app in
            let course = try await makeTestCourse(on: app, code: "CS246", name: "OOP")
            let courseID = try course.requireID()
            _ = try await makeTestSetup(on: app, id: "setup_no_sol", courseID: courseID)
            let assignment = try await makeTestAssignment(
                on: app, testSetupID: "setup_no_sol", courseID: courseID, title: "Lab")
            let directory = app.testSetupsDirectory

            #expect(
                try await !assignmentHasSolution(
                    assignment: assignment, db: app.db, testSetupsDirectory: directory))

            assignment.validationStatus = "passed"
            #expect(
                try await assignmentHasSolution(
                    assignment: assignment, db: app.db, testSetupsDirectory: directory))

            assignment.validationStatus = nil
            assignment.validationSubmissionID = "sub_not_on_file"
            #expect(
                try await assignmentHasSolution(
                    assignment: assignment, db: app.db, testSetupsDirectory: directory))
        }
    }
}
