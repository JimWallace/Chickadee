// Tests/APITests/MCP/LectureNotebookToolsTests.swift
//
// Lecture notebooks over MCP (docs/lecture-notebooks.md): create_content_item
// and update_content_item with `lectureNotebook`, list_content_items'
// `lectureNotebook` object, and get_lecture_notebook.

import Core
import Fluent
import Foundation
import Testing
import Vapor

@testable import APIServer

@Suite struct LectureNotebookToolsTests {

    private func notebook(_ markdown: String) -> JSONValue {
        .object([
            "nbformat": .int(4), "nbformat_minor": .int(5), "metadata": .object([:]),
            "cells": .array([
                .object([
                    "cell_type": .string("markdown"), "metadata": .object([:]),
                    "source": .array([.string(markdown)]),
                ])
            ]),
        ])
    }

    @Test func createListGetAndUpdateALectureNotebook() async throws {
        try await withTestApp { app in
            try await seedMCPCourse(on: app)
            let created = try await CreateContentItemTool().execute(
                .init(
                    courseCode: "CS246", title: "Lecture 4", isPublished: false,
                    lectureNotebook: .init(language: "python", notebook: notebook("Lecture four examples"))),
                mcpContext(app))
            #expect(created.kind == "notebook")
            let lecture = try #require(created.lectureNotebook)
            #expect(lecture.language == "python")
            #expect(lecture.notebookPath.hasSuffix("/notebook"))
            #expect(lecture.editPath.hasSuffix("/notebook?edit=1"))

            let listed = try await ListContentItemsTool().execute(.init(courseCode: "CS246"), mcpContext(app))
            #expect(listed.contentItems.first?.lectureNotebook?.language == "python")

            let read = try await GetLectureNotebookTool().execute(
                .init(contentItemID: created.contentItemID), mcpContext(app))
            #expect(read.language == "python")
            #expect(read.cellCount == 1)
            #expect("\(read.notebook)".contains("Lecture four examples"))

            _ = try await UpdateContentItemTool().execute(
                .init(
                    contentItemID: created.contentItemID,
                    lectureNotebook: .init(notebook: notebook("Revised examples"))),
                mcpContext(app))
            let reread = try await GetLectureNotebookTool().execute(
                .init(contentItemID: created.contentItemID), mcpContext(app))
            #expect("\(reread.notebook)".contains("Revised examples"))

            // No assignment exists for the setup.
            #expect(try await APIAssignment.query(on: app.db).count() == 0)
        }
    }

    @Test func createRefusesAMissingOrEditorlessLanguage() async throws {
        try await withTestApp { app in
            try await seedMCPCourse(on: app)
            await #expect(throws: MCPToolError.self) {
                _ = try await CreateContentItemTool().execute(
                    .init(courseCode: "CS246", title: "No language", lectureNotebook: .init()),
                    mcpContext(app))
            }
            for language in AssignmentLanguage.allCases where !LectureNotebookService.hasEditor(language) {
                await #expect(throws: MCPToolError.self) {
                    _ = try await CreateContentItemTool().execute(
                        .init(
                            courseCode: "CS246", title: "Upload-only",
                            lectureNotebook: .init(language: language.rawValue)),
                        mcpContext(app))
                }
            }
            await #expect(throws: MCPToolError.self) {
                _ = try await CreateContentItemTool().execute(
                    .init(
                        courseCode: "CS246", title: "Slides kind", kind: "slides",
                        lectureNotebook: .init(language: "python")),
                    mcpContext(app))
            }
            #expect(try await APICourseContentItem.query(on: app.db).count() == 0)
            #expect(try await APITestSetup.query(on: app.db).count() == 0)
        }
    }

    @Test func updateChangesTheLectureLanguage() async throws {
        try await withTestApp { app in
            try await seedMCPCourse(on: app)
            let created = try await CreateContentItemTool().execute(
                .init(
                    courseCode: "CS246", title: "Lecture 5",
                    lectureNotebook: .init(language: "python", notebook: notebook("Lecture five"))),
                mcpContext(app))
            let updated = try await UpdateContentItemTool().execute(
                .init(contentItemID: created.contentItemID, lectureNotebook: .init(language: "r")),
                mcpContext(app))
            #expect(updated.lectureNotebook?.language == "r")
            let read = try await GetLectureNotebookTool().execute(
                .init(contentItemID: created.contentItemID), mcpContext(app))
            #expect(read.language == "r")
            #expect("\(read.notebook)".contains("Lecture five"))
        }
    }

    @Test func updateRefusesAnEmptyOrUnknownLectureLanguageAndChangesNothing() async throws {
        try await withTestApp { app in
            try await seedMCPCourse(on: app)
            let created = try await CreateContentItemTool().execute(
                .init(
                    courseCode: "CS246", title: "Lecture 6",
                    lectureNotebook: .init(language: "python", notebook: notebook("Lecture six"))),
                mcpContext(app))
            let id = created.contentItemID

            await #expect(
                throws: MCPToolError.invalidArguments(
                    detail: "lectureNotebook needs a language or a notebook to change.")
            ) {
                _ = try await UpdateContentItemTool().execute(
                    .init(contentItemID: id, title: "Renamed", lectureNotebook: .init()), mcpContext(app))
            }
            await #expect(
                throws: MCPToolError.invalidArguments(
                    detail: CourseContentError.lectureLanguageRequired(given: "cobol").description)
            ) {
                _ = try await UpdateContentItemTool().execute(
                    .init(
                        contentItemID: id, title: "Renamed",
                        lectureNotebook: .init(language: "cobol", notebook: notebook("Replaced"))),
                    mcpContext(app))
            }
            for language in AssignmentLanguage.allCases where !LectureNotebookService.hasEditor(language) {
                await #expect(
                    throws: MCPToolError.invalidArguments(
                        detail: CourseContentError.lectureLanguageHasNoEditor(language).description)
                ) {
                    _ = try await UpdateContentItemTool().execute(
                        .init(contentItemID: id, lectureNotebook: .init(language: language.rawValue)),
                        mcpContext(app))
                }
            }

            // Each refusal came before any write.
            let read = try await GetLectureNotebookTool().execute(.init(contentItemID: id), mcpContext(app))
            #expect(read.language == "python")
            #expect("\(read.notebook)".contains("Lecture six"))
            let listed = try await ListContentItemsTool().execute(.init(courseCode: "CS246"), mcpContext(app))
            #expect(listed.contentItems.first?.title == "Lecture 6")
        }
    }

    @Test func anOrdinaryItemCannotBecomeALectureNotebook() async throws {
        try await withTestApp { app in
            try await seedMCPCourse(on: app)
            let link = try await CreateContentItemTool().execute(
                .init(courseCode: "CS246", title: "A link", links: [.init(label: "Site", url: "https://example.com")]),
                mcpContext(app))
            #expect(link.lectureNotebook == nil)
            await #expect(throws: MCPToolError.self) {
                _ = try await UpdateContentItemTool().execute(
                    .init(contentItemID: link.contentItemID, lectureNotebook: .init(language: "python")),
                    mcpContext(app))
            }
            await #expect(throws: MCPToolError.self) {
                _ = try await GetLectureNotebookTool().execute(
                    .init(contentItemID: link.contentItemID), mcpContext(app))
            }
        }
    }

    /// get_lecture_notebook names a malformed id and an unknown id as such,
    /// and reports a stored notebook that no longer parses instead of
    /// returning it.
    @Test func getRefusesABadIDAnUnknownItemAndAnUnreadableNotebook() async throws {
        try await withTestApp { app in
            try await seedMCPCourse(on: app)
            await #expect(throws: MCPToolError.invalidArguments(detail: #"contentItemID "nope" is not a valid id."#)) {
                _ = try await GetLectureNotebookTool().execute(.init(contentItemID: "  nope "), mcpContext(app))
            }
            let unknown = UUID().uuidString
            await #expect(throws: MCPToolError.invalidArguments(detail: "No content item with id \"\(unknown)\".")) {
                _ = try await GetLectureNotebookTool().execute(.init(contentItemID: unknown), mcpContext(app))
            }

            let created = try await CreateContentItemTool().execute(
                .init(
                    courseCode: "CS246", title: "Lecture 5", isPublished: false,
                    lectureNotebook: .init(language: "python", notebook: notebook("Lecture five"))),
                mcpContext(app))
            let item = try #require(
                try await APICourseContentItem.find(UUID(uuidString: created.contentItemID), on: app.db))
            let setup = try #require(try await LectureNotebookService.setup(of: item, on: app.db))
            let path = try #require(setup.notebookPath)
            try Data("not a notebook".utf8).write(to: URL(fileURLWithPath: path))

            await #expect(throws: MCPToolError.executionFailed(detail: "The stored notebook is not valid JSON.")) {
                _ = try await GetLectureNotebookTool().execute(
                    .init(contentItemID: created.contentItemID), mcpContext(app))
            }
        }
    }
}
