// Tests for the course-section management MCP tools — rename_course_section,
// delete_course_section, and reorder_course_sections. Backed by a real test
// database. (Creation + assignment live in CourseSectionToolsTests.)

import Core
import Fluent
import Foundation
import Testing
import Vapor

@testable import APIServer

@Suite struct CourseSectionManagementToolsTests {
    /// Course + enrolled instructor.
    @discardableResult
    private func fixture(on app: Application) async throws -> APICourse {
        try await seedMCPCourse(on: app)
    }

    @discardableResult
    private func makeSection(
        on app: Application, name: String, order: Int, courseID: UUID
    ) async throws -> APICourseSection {
        let section = APICourseSection(
            name: name, sortOrder: order, courseID: courseID)
        try await section.save(on: app.db)
        return section
    }

    @Test func renamesASection() async throws {
        try await withTestApp { app in
            let course = try await fixture(on: app)
            let section = try await makeSection(
                on: app, name: "Labs", order: 1, courseID: course.requireID())
            let out = try await RenameCourseSectionTool().execute(
                .init(courseSectionID: section.requireID().uuidString, name: "Assignments"), mcpContext(app))
            #expect(out.name == "Assignments")

            let saved = try #require(try await APICourseSection.find(section.id, on: app.db))
            #expect(saved.name == "Assignments")
        }
    }

    @Test func renameRefusesABlankName() async throws {
        try await withTestApp { app in
            let course = try await fixture(on: app)
            let section = try await makeSection(
                on: app, name: "Labs", order: 1, courseID: course.requireID())
            await #expect(throws: MCPToolError.self) {
                _ = try await RenameCourseSectionTool().execute(
                    .init(courseSectionID: section.requireID().uuidString, name: "  "), mcpContext(app))
            }
        }
    }

    /// A rename names its section by id. An id that does not parse and an id
    /// that names no section are both refused with their own sentence, and
    /// the existing section keeps its name.
    @Test func renameRefusesABadOrUnknownSectionID() async throws {
        try await withTestApp { app in
            let course = try await fixture(on: app)
            let section = try await makeSection(
                on: app, name: "Labs", order: 1, courseID: course.requireID())
            let unknown = UUID().uuidString
            let cases = [
                ("not-a-uuid", #"courseSectionID "not-a-uuid" is not a valid id."#),
                (" \(unknown) ", #"No course section with id ""# + unknown + #""."#),
            ]
            for (id, sentence) in cases {
                await #expect(throws: MCPToolError.invalidArguments(detail: sentence)) {
                    _ = try await RenameCourseSectionTool().execute(
                        .init(courseSectionID: id, name: "Assignments"), mcpContext(app))
                }
            }
            let saved = try #require(try await APICourseSection.find(section.id, on: app.db))
            #expect(saved.name == "Labs")
        }
    }

    /// A delete with an id that does not parse is an error, not the
    /// idempotent no-op of an unknown id. Nothing is removed.
    @Test func deleteRefusesAMalformedSectionID() async throws {
        try await withTestApp { app in
            let course = try await fixture(on: app)
            let section = try await makeSection(
                on: app, name: "Labs", order: 1, courseID: course.requireID())
            await #expect(
                throws: MCPToolError.invalidArguments(detail: #"courseSectionID "labs" is not a valid id."#)
            ) {
                _ = try await DeleteCourseSectionTool().execute(.init(courseSectionID: "  labs "), mcpContext(app))
            }
            #expect(try await APICourseSection.find(section.id, on: app.db) != nil)
        }
    }

    @Test func deletesASectionAndUngroupsAssignments() async throws {
        try await withTestApp { app in
            let course = try await fixture(on: app)
            let courseID = try course.requireID()
            let section = try await makeSection(
                on: app, name: "Labs", order: 1, courseID: courseID)
            let sectionID = try section.requireID()
            try await makeTestSetup(on: app, id: "setup_csm", courseID: courseID)
            let assignment = try await makeTestAssignment(
                on: app, testSetupID: "setup_csm", courseID: courseID, title: "Lab")
            assignment.sectionID = sectionID
            try await assignment.save(on: app.db)

            let out = try await DeleteCourseSectionTool().execute(
                .init(courseSectionID: sectionID.uuidString), mcpContext(app))
            #expect(out.removed)
            #expect(out.ungroupedAssignmentCount == 1)

            #expect(try await APICourseSection.find(sectionID, on: app.db) == nil)
            let reloaded = try #require(try await APIAssignment.find(assignment.id, on: app.db))
            #expect(reloaded.sectionID == nil)
        }
    }

    @Test func deleteUnknownSectionIsIdempotent() async throws {
        try await withTestApp { app in
            _ = try await fixture(on: app)
            let out = try await DeleteCourseSectionTool().execute(
                .init(courseSectionID: UUID().uuidString), mcpContext(app))
            #expect(!out.removed)
            #expect(out.ungroupedAssignmentCount == 0)
        }
    }

    @Test func reordersSections() async throws {
        try await withTestApp { app in
            let course = try await fixture(on: app)
            let courseID = try course.requireID()
            let a = try await makeSection(on: app, name: "A", order: 1, courseID: courseID)
            let b = try await makeSection(on: app, name: "B", order: 2, courseID: courseID)
            let c = try await makeSection(on: app, name: "C", order: 3, courseID: courseID)

            let out = try await ReorderCourseSectionsTool().execute(
                .init(
                    courseCode: "CS246",
                    orderedSectionIDs: [
                        try c.requireID().uuidString, try a.requireID().uuidString,
                        try b.requireID().uuidString,
                    ]),
                mcpContext(app))
            #expect(out.sections.map(\.name) == ["C", "A", "B"])

            // Persisted order is reflected by list_course_sections.
            let listed = try await ListCourseSectionsTool().execute(.init(courseCode: "CS246"), mcpContext(app))
            #expect(listed.sections.map(\.name) == ["C", "A", "B"])
        }
    }

    @Test func reorderRejectsNonPermutation() async throws {
        try await withTestApp { app in
            let course = try await fixture(on: app)
            let courseID = try course.requireID()
            let a = try await makeSection(on: app, name: "A", order: 1, courseID: courseID)
            _ = try await makeSection(on: app, name: "B", order: 2, courseID: courseID)
            await #expect(throws: MCPToolError.self) {
                _ = try await ReorderCourseSectionsTool().execute(
                    .init(courseCode: "CS246", orderedSectionIDs: [try a.requireID().uuidString]),
                    mcpContext(app))
            }
        }
    }

    @Test func deniesForeignCourseSection() async throws {
        try await withTestApp { app in
            _ = try await fixture(on: app)  // tester enrolled only in CS246
            let other = try await makeTestCourse(on: app, code: "CS999", name: "Other")
            let foreign = try await makeSection(
                on: app, name: "X", order: 1, courseID: other.requireID())
            await #expect(throws: MCPToolError.self) {
                _ = try await RenameCourseSectionTool().execute(
                    .init(courseSectionID: foreign.requireID().uuidString, name: "Y"),
                    mcpContext(app))
            }
        }
    }
}
