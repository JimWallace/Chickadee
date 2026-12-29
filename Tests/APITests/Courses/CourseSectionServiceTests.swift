// Tests/APITests/Courses/CourseSectionServiceTests.swift
//
// The course-section rules that the web routes and the MCP tools share through
// `CourseSectionService` (#2769), tested once at the service. A section carries
// only a name: no grading mode and no type (docs/assignment-types.md).

import Core
import Fluent
import Foundation
import Testing
import Vapor

@testable import APIServer

@Suite(.serialized) struct CourseSectionServiceTests {

    // MARK: - Field rules

    @Test func draftTrimsTheName() throws {
        #expect(try CourseSectionDraft(name: "  Labs ").name == "Labs")
        #expect(try CourseSectionEdit(name: " Exams").name == "Exams")
        // A pasted name can carry a line break; it is trimmed like a space.
        #expect(try CourseSectionDraft(name: "\n Labs\t\n").name == "Labs")
    }

    @Test func aBlankNameIsRefused() {
        #expect(throws: CourseSectionError.emptyName) {
            _ = try CourseSectionDraft(name: "  ")
        }
        #expect(throws: CourseSectionError.emptyName) {
            _ = try CourseSectionEdit(name: " ")
        }
    }

    // MARK: - Writes

    @Test func createAppendsAfterTheExistingSections() async throws {
        try await withTestApp { app in
            let courseID = try await makeTestCourse(on: app, code: "CSS_CREATE").requireID()
            let first = try await CourseSectionService.create(
                try CourseSectionDraft(name: "Labs"), courseID: courseID, on: app.db)
            let second = try await CourseSectionService.create(
                try CourseSectionDraft(name: "Exams"), courseID: courseID, on: app.db)
            #expect(second.sortOrder == first.sortOrder + 1)
        }
    }

    /// The first section of a course is number 1, and the sections of another
    /// course do not move it.
    @Test func createNumbersEachCourseOnItsOwn() async throws {
        try await withTestApp { app in
            let firstCourse = try await makeTestCourse(on: app, code: "CSS_ORDER_A").requireID()
            let otherCourse = try await makeTestCourse(on: app, code: "CSS_ORDER_B").requireID()
            let first = try await CourseSectionService.create(
                try CourseSectionDraft(name: "Labs"), courseID: firstCourse, on: app.db)
            _ = try await CourseSectionService.create(
                try CourseSectionDraft(name: "Exams"), courseID: firstCourse, on: app.db)
            let other = try await CourseSectionService.create(
                try CourseSectionDraft(name: "Labs"), courseID: otherCourse, on: app.db)
            #expect(first.sortOrder == 1)
            #expect(other.sortOrder == 1)
        }
    }

    @Test func updateRenames() async throws {
        try await withTestApp { app in
            let courseID = try await makeTestCourse(on: app, code: "CSS_UPDATE").requireID()
            let section = try await CourseSectionService.create(
                try CourseSectionDraft(name: "Labs"), courseID: courseID, on: app.db)
            try await CourseSectionService.update(section, with: try CourseSectionEdit(name: "Exams"), on: app.db)
            let stored = try #require(try await APICourseSection.find(section.id, on: app.db))
            #expect(stored.name == "Exams")
        }
    }

    @Test func deleteRemovesTheSection() async throws {
        try await withTestApp { app in
            let courseID = try await makeTestCourse(on: app, code: "CSS_DELETE").requireID()
            let section = try await CourseSectionService.create(
                try CourseSectionDraft(name: "Labs"), courseID: courseID, on: app.db)
            let ungrouped = try await CourseSectionService.delete(section, on: app.db)
            #expect(ungrouped == 0)
            #expect(try await APICourseSection.find(section.id, on: app.db) == nil)
        }
    }

    /// The count is the assignments of the deleted section only. They stay, and
    /// lose the link; an assignment in another section keeps its own.
    @Test func deleteCountsOnlyTheAssignmentsItUngroups() async throws {
        try await withTestApp { app in
            let courseID = try await makeTestCourse(on: app, code: "CSS_UNGROUP").requireID()
            let labs = try await CourseSectionService.create(
                try CourseSectionDraft(name: "Labs"), courseID: courseID, on: app.db)
            let exams = try await CourseSectionService.create(
                try CourseSectionDraft(name: "Exams"), courseID: courseID, on: app.db)
            var labIDs: [UUID] = []
            for (index, section) in [labs, labs, exams].enumerated() {
                let setup = try await makeTestSetup(on: app, id: "css_ungroup_\(index)", courseID: courseID)
                let assignment = APIAssignment(
                    testSetupID: try setup.requireID(), title: "Item \(index)", sortOrder: index + 1,
                    sectionID: try section.requireID(), courseID: courseID)
                try await assignment.save(on: app.db)
                if section === labs { labIDs.append(try assignment.requireID()) }
            }

            let ungrouped = try await CourseSectionService.delete(labs, on: app.db)

            #expect(ungrouped == 2)
            let remaining = try await APIAssignment.query(on: app.db).filter(\.$courseID == courseID).all()
            #expect(remaining.count == 3)
            for assignment in remaining {
                let wasALab = try labIDs.contains(assignment.requireID())
                #expect(assignment.sectionID == (wasALab ? nil : exams.id))
            }
        }
    }
}
