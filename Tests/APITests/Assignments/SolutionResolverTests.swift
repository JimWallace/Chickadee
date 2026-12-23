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

@Suite(.serialized, .timeLimit(.minutes(2))) struct SolutionResolverTests {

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
            // The draft is on disk under this setups directory, and the
            // validation sources still do not search it.
            #expect(
                try await resolveSolution(
                    at: SolutionLocation(assignment), sources: SolutionSource.validationRuns, db: app.db,
                    testSetupsDirectory: app.testSetupsDirectory) == nil)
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

    /// Stores a submission of `kind` whose file holds `contents`, submitted
    /// `secondsAgo` seconds ago.
    private func storeSubmission(
        _ id: String, setupID: String, kind: String, filename: String, contents: String,
        secondsAgo: Double, on app: Application
    ) async throws {
        let path = app.submissionsDirectory + "\(id).ipynb"
        try Data(contents.utf8).write(to: URL(fileURLWithPath: path))
        try await APISubmission(
            id: id, testSetupID: setupID, zipPath: path, attemptNumber: 1,
            filename: filename, userID: nil, kind: kind
        ).save(on: app.db)
        try await APISubmission.query(on: app.db).filter(\.$id == id)
            .set(\.$submittedAt, to: Date().addingTimeInterval(-secondsAgo)).update()
    }

    /// With no linked run, a validation run uses the newest validation
    /// submission of this setup. An older one, a newer student submission and
    /// a newer validation run of another setup are not it.
    @Test func theNewestValidationRunOfThisSetupIsTheFallback() async throws {
        try await withTestApp { app in
            let (assignment, _) = try await draftOnlyAssignment(on: app)
            _ = try await makeTestSetup(on: app, id: "setup_other_sol", courseID: assignment.courseID)
            let validation = APISubmission.Kind.validation
            try await storeSubmission(
                "sub_old", setupID: "setup_draft_sol", kind: validation, filename: "old.ipynb",
                contents: draftNotebook, secondsAgo: 300, on: app)
            try await storeSubmission(
                "sub_new", setupID: "setup_draft_sol", kind: validation, filename: "new.ipynb",
                contents: draftNotebook, secondsAgo: 200, on: app)
            try await storeSubmission(
                "sub_student", setupID: "setup_draft_sol", kind: APISubmission.Kind.student,
                filename: "student.ipynb", contents: draftNotebook, secondsAgo: 100, on: app)
            try await storeSubmission(
                "sub_other", setupID: "setup_other_sol", kind: validation, filename: "other.ipynb",
                contents: draftNotebook, secondsAgo: 50, on: app)

            let found = try #require(
                try await resolveSolution(
                    at: SolutionLocation(assignment), sources: SolutionSource.validationRuns, db: app.db,
                    testSetupsDirectory: app.testSetupsDirectory))
            #expect(found.source == .newestValidation)
            #expect(found.filename == "new.ipynb")
        }
    }

    /// An empty file is not a solution, in any source: the search goes on to
    /// the next source.
    @Test func anEmptyFileIsNotASolution() async throws {
        try await withTestApp { app in
            let (assignment, setup) = try await draftOnlyAssignment(on: app)
            let draftURL = URL(
                fileURLWithPath: draftSolutionNotebookPath(
                    testSetupsDirectory: app.testSetupsDirectory, setupID: "setup_draft_sol"))
            try Data().write(to: draftURL)
            try await writeZipFixture(
                at: setup.zipPath, entries: [("test.sh", "exit 0\n"), ("solution.ipynb", "")])
            try await storeSubmission(
                "sub_empty", setupID: "setup_draft_sol", kind: APISubmission.Kind.validation,
                filename: "empty.ipynb", contents: "", secondsAgo: 10, on: app)
            assignment.validationSubmissionID = "sub_empty"
            try await assignment.save(on: app.db)

            #expect(
                try await resolveSolution(
                    at: SolutionLocation(assignment), sources: SolutionSource.any, db: app.db,
                    testSetupsDirectory: app.testSetupsDirectory) == nil)

            try Data(draftNotebook.utf8).write(to: draftURL)
            let found = try #require(
                try await resolveSolution(
                    at: SolutionLocation(assignment), sources: SolutionSource.any, db: app.db,
                    testSetupsDirectory: app.testSetupsDirectory))
            #expect(found.source == .draft)
        }
    }

    /// From the setup zip, only an entry named `solution.*` is the solution,
    /// not the first entry. `zip -r` takes the order from the file system;
    /// on APFS `data.csv` comes first, so the test sees a "first entry" bug.
    @Test func theZipSolutionIsTheEntryNamedSolution() async throws {
        try await withTestApp { app in
            let (assignment, setup) = try await draftOnlyAssignment(on: app)
            try await writeZipFixture(
                at: setup.zipPath, entries: [("data.csv", "a,b\n1,2\n"), ("solution.ipynb", draftNotebook)])

            let found = try #require(
                try await resolveSolution(
                    at: SolutionLocation(assignment), setup: setup, sources: [.setupZip], db: app.db,
                    testSetupsDirectory: app.testSetupsDirectory))
            #expect(found.filename == "solution.ipynb")
            #expect(found.data == Data(draftNotebook.utf8))
        }
    }

    /// The search order is fixed by `SolutionSource`, not by the order in
    /// which a caller lists the sources.
    @Test func theCallersOrderDoesNotChangeTheSearchOrder() async throws {
        try await withTestApp { app in
            let (assignment, _) = try await draftOnlyAssignment(on: app)
            try await storeSubmission(
                "sub_linked_order", setupID: "setup_draft_sol", kind: APISubmission.Kind.validation,
                filename: "validated.ipynb", contents: draftNotebook, secondsAgo: 10, on: app)
            assignment.validationSubmissionID = "sub_linked_order"
            try await assignment.save(on: app.db)

            let found = try #require(
                try await resolveSolution(
                    at: SolutionLocation(assignment), sources: [.draft, .linkedValidation], db: app.db,
                    testSetupsDirectory: app.testSetupsDirectory))
            #expect(found.source == .linkedValidation)
        }
    }
}
