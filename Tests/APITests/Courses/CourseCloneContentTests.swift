// Tests/APITests/Courses/CourseCloneContentTests.swift
//
// The admin clone route copies every part of an assignment that
// `cloneAssignment` copies, and every course setting the clone keeps (#2170).
// `CourseCloneTests` pins the resets and the "not copied" list; the parts
// below were pinned only through direct calls or the MCP tool, so a
// regression in the course loop would have passed.

import Core
import Fluent
import Foundation
import Testing
import VaporTesting

@testable import APIServer

private let supportManifest =
    #"{"schemaVersion":1,"gradingMode":"worker","requiredFiles":[],"testSuites":[{"tier":"public","script":"test_a.sh"}],"timeLimitSeconds":10}"#

private let starterNotebook = #"""
    {"nbformat":4,"nbformat_minor":5,"metadata":{"kernelspec":{"name":"xpython","language":"python"},"language_info":{"name":"python"}},"cells":[{"cell_type":"markdown","metadata":{},"source":["# Lab 1\n"]}]}
    """#

private let solutionNotebook = #"""
    {"nbformat":4,"nbformat_minor":5,"metadata":{"kernelspec":{"name":"xpython","language":"python"},"language_info":{"name":"python"}},"cells":[{"cell_type":"code","metadata":{},"source":["def answer():\n","    return 42\n"]}]}
    """#

@Suite(.serialized, .timeLimit(.minutes(10))) final class CourseCloneContentTests {

    let app: Application

    init() async throws {
        self.app = try await makeTestApp(prefix: "chickadee-course-clone-content")
    }

    private func postClone(
        _ sourceID: UUID, form: [String: String], cookie: String
    ) async throws -> String? {
        let path = "/admin/courses/\(sourceID.uuidString)"
        let (token, boundCookie) = try await csrfFields(for: path, cookie: cookie, on: app)
        var fields = form
        fields["_csrf"] = token
        var location: String?
        try await app.asyncTest(
            .POST, path + "/clone",
            beforeRequest: { req in
                req.headers.add(name: .cookie, value: boundCookie)
                try req.content.encode(fields, as: .urlEncodedForm)
            },
            afterResponse: { res in
                #expect(res.status == .seeOther)
                location = res.headers.first(name: .location)
            })
        return location
    }

    /// One assignment with a starter notebook, a support file in its zip, a
    /// reference solution that exists only as a validation submission, and
    /// both policies the clone test leaves unset; a course with all four
    /// slip-day fields set away from their defaults.
    @Test func cloneCopiesEveryPartThroughTheRoute() async throws {
        try await withApp(app) { app in
            let cookie = try await loginAsAdmin("clone_content_admin", on: app)
            let course = APICourse(
                code: "CLC1", name: "Content Source", enrollmentMode: .closed,
                term: AcademicTerm(year: 2026, season: .fall))
            course.slipDaysEnabled = true
            course.slipDaysPerStudent = 4
            course.slipDayExtensionHours = 36
            course.slipDayReleaseRevealHold = false
            try await course.save(on: app.db)
            let courseID = try course.requireID()

            let zipPath = app.testSetupsDirectory + "setup_clc_src.zip"
            try await writeSetupZip(at: zipPath)
            let notebookPath = app.testSetupsDirectory + "setup_clc_src.ipynb"
            try starterNotebook.write(toFile: notebookPath, atomically: true, encoding: .utf8)
            let sourceSetup = APITestSetup(
                id: "setup_clc_src", manifest: supportManifest, zipPath: zipPath,
                notebookPath: notebookPath, courseID: courseID)
            try await sourceSetup.save(on: app.db)
            let source = try await makeTestAssignment(
                on: app, testSetupID: "setup_clc_src", courseID: courseID, title: "Lab 1")
            let author = try await makeTestUser(on: app, username: "clc_author", role: "admin")
            let solution = try await makeTestSubmission(
                on: app, id: "sub_clc_soln", setupID: "setup_clc_src",
                userID: try author.requireID(), kind: APISubmission.Kind.validation,
                filename: "solution.ipynb")
            try solutionNotebook.write(toFile: solution.zipPath, atomically: true, encoding: .utf8)
            source.validationSubmissionID = try solution.requireID()
            source.secretRevealEnabled = true
            source.brightspaceSyncExcluded = true
            try await source.save(on: app.db)

            _ = try await postClone(
                courseID,
                form: ["code": "CLC1", "name": "Content Target", "termYear": "2027", "termSeason": "winter"],
                cookie: cookie)

            let clone = try #require(
                try await APICourse.query(on: app.db)
                    .filter(\.$code == "CLC1").filter(\.$id != courseID).first())
            let cloneID = try clone.requireID()
            #expect(clone.slipDaysEnabled == true)
            #expect(clone.slipDaysPerStudent == 4)
            #expect(clone.slipDayExtensionHours == 36)
            #expect(clone.slipDayReleaseRevealHold == false)

            let cloned = try #require(
                try await APIAssignment.query(on: app.db).filter(\.$courseID == cloneID).first())
            #expect(cloned.secretRevealEnabled == true)
            #expect(cloned.brightspaceSyncExcluded == true)

            // The starter notebook, byte for byte, under the new setup id.
            let clonedSetup = try #require(try await APITestSetup.find(cloned.testSetupID, on: app.db))
            let clonedNotebookPath = try #require(clonedSetup.notebookPath)
            #expect(clonedNotebookPath != notebookPath)
            #expect(try String(contentsOfFile: clonedNotebookPath, encoding: .utf8) == starterNotebook)

            // The reference solution, as a new validation submission with its own file.
            let clonedSolutionID = try #require(cloned.validationSubmissionID)
            #expect(clonedSolutionID != "sub_clc_soln")
            let clonedSolution = try #require(try await APISubmission.find(clonedSolutionID, on: app.db))
            #expect(clonedSolution.kind == APISubmission.Kind.validation)
            #expect(clonedSolution.zipPath != solution.zipPath)
            #expect(try String(contentsOfFile: clonedSolution.zipPath, encoding: .utf8) == solutionNotebook)

            // The shared support directory and the solution source in it.
            let shared = app.testSetupsDirectory + "shared/\(cloned.testSetupID)/"
            #expect(FileManager.default.fileExists(atPath: shared + "data.csv"))
            let solutionSource = try String(contentsOfFile: shared + "solution.py", encoding: .utf8)
            #expect(solutionSource.contains("def answer"))

            // Version 1, with the clone origin.
            let versions = try await APIAssignmentVersion.query(on: app.db)
                .filter(\.$testSetupID == cloned.testSetupID)
                .all()
            #expect(versions.count == 1)
            #expect(versions.first?.origin == AssignmentVersionOrigin.clone)
        }
    }

    private func cloneDirectly(_ source: APICourse, code: String) async throws -> CourseCloneResult {
        try await CourseCloneService.clone(
            source: source,
            target: CourseCloneTarget(
                code: code, name: "Direct Target", term: AcademicTerm(year: 2027, season: .winter)),
            directories: AuthoringDirectories(setups: app.testSetupsDirectory, submissions: app.submissionsDirectory),
            contentFilesDirectory: app.contentFilesDirectory, on: app.db)
    }

    /// The service copies the fields of a content item and each section's
    /// order. An assignment with no order takes its place in the source's
    /// list, and the result counts the copied assignments.
    @Test func cloneCopiesEachFieldOfASectionAndAContentItem() async throws {
        try await withApp(app) { app in
            let course = APICourse(
                code: "CLC2", name: "Field Source", enrollmentMode: .closed,
                term: AcademicTerm(year: 2026, season: .fall))
            try await course.save(on: app.db)
            let courseID = try course.requireID()
            let readings = APICourseSection(name: "Readings", sortOrder: 7, courseID: courseID)
            try await readings.save(on: app.db)
            try await makeTestSetup(on: app, id: "setup_clc2_a", courseID: courseID)
            try await makeTestSetup(on: app, id: "setup_clc2_b", courseID: courseID)
            let ordered = try await makeTestAssignment(
                on: app, testSetupID: "setup_clc2_a", courseID: courseID, title: "Lab 1")
            ordered.sortOrder = 4
            try await ordered.save(on: app.db)
            // No order: Postgres sorts a null last, so it is at index 1.
            try await makeTestAssignment(on: app, testSetupID: "setup_clc2_b", courseID: courseID, title: "Lab 2")
            let link = ContentLink(label: "Slides", url: "https://example.com/week1.pdf")
            let item = APICourseContentItem(
                courseID: courseID, sectionID: try readings.requireID(), sortOrder: 9,
                title: "Week 1 slides", kind: .slides, itemDescription: "Chapter 1 and 2.",
                links: [link], updatedLabel: "Updated 5 January", isPublished: false)
            try await item.save(on: app.db)

            let result = try await cloneDirectly(course, code: "CLC2")
            #expect(result.assignmentCount == 2)
            let cloneID = try result.course.requireID()

            let sections = try await APICourseSection.query(on: app.db).filter(\.$courseID == cloneID).all()
            #expect(sections.map(\.name) == ["Readings"])
            #expect(sections.map(\.sortOrder) == [7])

            let assignments = try await APIAssignment.query(on: app.db)
                .filter(\.$courseID == cloneID).sort(\.$title).all()
            #expect(assignments.map(\.title) == ["Lab 1", "Lab 2"])
            #expect(assignments.map(\.sortOrder) == [4, 1])

            let copied = try #require(
                try await APICourseContentItem.query(on: app.db).filter(\.$courseID == cloneID).first())
            #expect(copied.id != item.id)
            #expect(copied.sectionID == sections.first?.id)
            #expect(copied.sortOrder == 9)
            #expect(copied.title == "Week 1 slides")
            #expect(copied.kind == .slides)
            #expect(copied.itemDescription == "Chapter 1 and 2.")
            #expect(copied.links == [link])
            #expect(copied.updatedLabel == "Updated 5 January")
            #expect(copied.isPublished == false)
            #expect(copied.lectureTestSetupID == nil)
            #expect(copied.assignmentID == nil)
        }
    }

    /// A lecture notebook gets its own copy of its setup in the new course,
    /// with the notebook file. The source item keeps its setup.
    @Test func cloneCopiesALectureNotebookIntoANewSetup() async throws {
        try await withApp(app) { app in
            let course = APICourse(
                code: "CLC3", name: "Lecture Source", enrollmentMode: .closed,
                term: AcademicTerm(year: 2026, season: .fall))
            try await course.save(on: app.db)
            let courseID = try course.requireID()
            let draft = try ContentItemDraft(
                title: "Lecture 1", kind: ContentItemKind.notebook.rawValue, links: [], description: nil,
                updatedLabel: nil, isPublished: true)
            let lecture = try await LectureNotebookService.create(
                draft, language: .python, notebookData: nil, in: (courseID, nil),
                setupsDirectory: app.testSetupsDirectory, on: app.db)
            let sourceSetupID = try #require(lecture.lectureTestSetupID)

            let result = try await cloneDirectly(course, code: "CLC3")
            let cloneID = try result.course.requireID()
            #expect(result.assignmentCount == 0)

            let copied = try #require(
                try await APICourseContentItem.query(on: app.db).filter(\.$courseID == cloneID).first())
            let copiedSetupID = try #require(copied.lectureTestSetupID)
            #expect(copiedSetupID != sourceSetupID)
            let copiedSetup = try #require(try await APITestSetup.find(copiedSetupID, on: app.db))
            #expect(copiedSetup.courseID == cloneID)
            let notebookPath = try #require(copiedSetup.notebookPath)
            #expect(FileManager.default.fileExists(atPath: notebookPath))
            let sourceAfter = try #require(try await APICourseContentItem.find(lecture.id, on: app.db))
            #expect(sourceAfter.lectureTestSetupID == sourceSetupID)
        }
    }
}
