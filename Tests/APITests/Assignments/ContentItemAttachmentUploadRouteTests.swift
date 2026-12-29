// Tests/APITests/Assignments/ContentItemAttachmentUploadRouteTests.swift
//
// The web content-item handlers (CourseAdminRoutes+ContentItems) on paths that
// ContentItemRoutesTests does not walk: a multipart upload of hosted
// attachments (stored, refused by type, empty part ignored), a malformed or
// unknown item or attachment id, the URL rule on an edit, the course scope
// of a write (an instructor of one course cannot edit another course's item),
// the cleanup after a file write fails, the add-lecture-notebook form and a
// reorder by an admin who has no active course.

import Core
import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import APIServer

@Suite(.serialized) final class ContentItemAttachmentUploadRouteTests {

    let app: Application

    init() async throws {
        self.app = try await makeTestApp(prefix: "chickadee-content-upload")
    }

    // MARK: - Helpers

    // swiftlint:disable large_tuple
    /// One uploaded file part. The route stores attachment bytes as sent, so
    /// every part is `application/octet-stream`.
    private static func file(
        _ name: String, _ filename: String, _ data: Data
    ) -> (name: String, filename: String, contentType: String, data: Data) {
        (name, filename, "application/octet-stream", data)
    }
    // swiftlint:enable large_tuple

    /// An instructor of a new `.auto` course with an active course and a
    /// fresh CSRF token. Returns the course id, the token and the cookie.
    private func instructorSession(
        code: String, username: String
    ) async throws -> (courseID: UUID, token: String, cookie: String) {
        let course = try await makeTestCourse(on: app, code: code, mode: .auto)
        let cookie = try await loginUser(username: username, password: "pw", role: "instructor", on: app)
        try await promoteToInstructor(username, on: app)
        let (token, newCookie) = try await csrfFields(for: "/instructor", cookie: cookie, on: app)
        return (try course.requireID(), token, newCookie)
    }

    private func makeItem(courseID: UUID, title: String = "Reading") async throws -> APICourseContentItem {
        let item = APICourseContentItem(
            courseID: courseID, sectionID: nil, sortOrder: 1, title: title,
            kind: .link, links: [ContentLink(label: "Site", url: "https://example.com")],
            isPublished: true)
        try await item.save(on: app.db)
        return item
    }

    private func postMultipart(
        _ path: String, fields: [(String, String)],
        // swiftlint:disable:next large_tuple
        files: [(name: String, filename: String, contentType: String, data: Data)] = [],
        cookie: String
    ) async throws -> HTTPStatus {
        try await postMultipartForm(
            path, cookie: cookie, fields: fields, files: files,
            boundary: "content-upload-\(UUID().uuidString)", on: app
        ).status
    }

    private func postForm(_ path: String, fields: [String: String], cookie: String) async throws -> HTTPStatus {
        var status = HTTPStatus.internalServerError
        try await app.asyncTest(
            .POST, path,
            beforeRequest: { req in
                req.headers.add(name: .cookie, value: cookie)
                try req.content.encode(fields, as: .urlEncodedForm)
            },
            afterResponse: { res in status = res.status })
        return status
    }

    private func editFields(token: String, url: String = "https://example.com") -> [(String, String)] {
        [
            ("_csrf", token), ("title", "Reading"), ("kind", "link"),
            ("linkLabels[]", "Site"), ("linkURLs[]", url),
            ("isPublished", "true"),
        ]
    }

    // MARK: - Upload on create

    @Test func createStoresAnUploadedAttachmentOnTheItemAndOnDisk() async throws {
        try await withApp(app) { _ in
            let session = try await instructorSession(code: "CIU_CREATE", username: "ciu_create")
            let pdf = Data("%PDF-1.4 reading\n".utf8)
            let status = try await postMultipart(
                "/instructor/content-items",
                fields: [
                    ("_csrf", session.token), ("title", "Week 1 notes"),
                    ("kind", "document"), ("isPublished", "true"),
                ],
                files: [Self.file("attachmentFiles", "notes.pdf", pdf)],
                cookie: session.cookie)
            #expect(status == .seeOther)

            let item = try #require(
                try await APICourseContentItem.query(on: app.db)
                    .filter(\.$courseID == session.courseID).first())
            let itemID = try item.requireID()
            #expect(item.title == "Week 1 notes")
            #expect(item.attachments.count == 1)
            let attachment = try #require(item.attachments.first)
            #expect(attachment.originalName == "notes.pdf")
            #expect(attachment.sizeBytes == pdf.count)
            #expect(attachment.sortOrder == 1)
            let onDisk = ContentAttachmentStore.path(app, itemID: itemID, attachmentID: attachment.id)
            #expect(FileManager.default.contents(atPath: onDisk) == pdf)
        }
    }

    /// A create with a refused file returns 400 and keeps no item: the
    /// uploads are checked before the item is saved (#3214).
    @Test func aCreateWithARefusedFileKeepsNoItem() async throws {
        try await withApp(app) { _ in
            let session = try await instructorSession(code: "CIU_CREATE_BAD", username: "ciu_create_bad")
            let status = try await postMultipart(
                "/instructor/content-items",
                fields: [
                    ("_csrf", session.token), ("title", "Week 2 notes"),
                    ("kind", "document"), ("isPublished", "true"),
                ],
                files: [
                    Self.file("attachmentFiles[]", "ok.txt", Data("ok".utf8)),
                    Self.file("attachmentFiles[]", "setup.exe", Data("MZ".utf8)),
                ],
                cookie: session.cookie)
            #expect(status == .badRequest)

            let items = try await APICourseContentItem.query(on: app.db)
                .filter(\.$courseID == session.courseID).all()
            #expect(items.isEmpty)
        }
    }

    // MARK: - Upload on edit

    @Test func editAppendsAfterTheExistingAttachments() async throws {
        try await withApp(app) { _ in
            let session = try await instructorSession(code: "CIU_APPEND", username: "ciu_append")
            let item = try await makeItem(courseID: session.courseID)
            let existing = ContentAttachment(
                id: UUID(), originalName: "old.txt", sizeBytes: 3, sortOrder: 4, label: nil)
            item.attachments = [existing]
            try await item.save(on: app.db)
            let itemID = try item.requireID()

            // Two files as the repeated `File[]` shape. A part named without
            // the brackets decodes to the last file only (see the PR body).
            let status = try await postMultipart(
                "/instructor/content-items/\(itemID.uuidString)/edit",
                fields: editFields(token: session.token),
                files: [
                    Self.file("attachmentFiles[]", "data.csv", Data("a,b\n1,2\n".utf8)),
                    Self.file("attachmentFiles[]", "notes.md", Data("# Notes\n".utf8)),
                ],
                cookie: session.cookie)
            #expect(status == .seeOther)

            let reloaded = try #require(try await APICourseContentItem.find(itemID, on: app.db))
            #expect(reloaded.attachments.map(\.originalName) == ["old.txt", "data.csv", "notes.md"])
            #expect(reloaded.attachments.map(\.sortOrder) == [4, 5, 6])
        }
    }

    @Test func aDisallowedFileTypeIsRefusedAndNothingIsWritten() async throws {
        try await withApp(app) { _ in
            let session = try await instructorSession(code: "CIU_TYPE", username: "ciu_type")
            let item = try await makeItem(courseID: session.courseID)
            let itemID = try item.requireID()

            // One good file and one bad one: the whole batch is checked first.
            let status = try await postMultipart(
                "/instructor/content-items/\(itemID.uuidString)/edit",
                fields: editFields(token: session.token),
                files: [
                    Self.file("attachmentFiles[]", "ok.txt", Data("ok".utf8)),
                    Self.file("attachmentFiles[]", "setup.exe", Data("MZ".utf8)),
                ],
                cookie: session.cookie)
            #expect(status == .badRequest)

            let reloaded = try #require(try await APICourseContentItem.find(itemID, on: app.db))
            #expect(reloaded.attachments.isEmpty)
            let directory = ContentAttachmentStore.directory(app, itemID: itemID)
            #expect(!FileManager.default.fileExists(atPath: directory))
        }
    }

    @Test func anEmptyFilePartIsIgnored() async throws {
        try await withApp(app) { _ in
            let session = try await instructorSession(code: "CIU_EMPTY", username: "ciu_empty")
            let item = try await makeItem(courseID: session.courseID)
            let itemID = try item.requireID()

            // An untouched file input posts a part with no bytes.
            let status = try await postMultipart(
                "/instructor/content-items/\(itemID.uuidString)/edit",
                fields: editFields(token: session.token),
                files: [Self.file("attachmentFiles", "", Data())],
                cookie: session.cookie)
            #expect(status == .seeOther)

            let reloaded = try #require(try await APICourseContentItem.find(itemID, on: app.db))
            #expect(reloaded.attachments.isEmpty)
        }
    }

    // MARK: - URL rule on edit

    @Test(arguments: ["javascript:alert(1)", "data:text/html,x", "mailto:a@example.com", "ftp://example.com/f"])
    func editRefusesALinkThatIsNotHTTPOrSiteRelative(url: String) async throws {
        try await withApp(app) { _ in
            let session = try await instructorSession(code: "CIU_URL", username: "ciu_url")
            let item = try await makeItem(courseID: session.courseID)
            let itemID = try item.requireID()

            let status = try await postMultipart(
                "/instructor/content-items/\(itemID.uuidString)/edit",
                fields: editFields(token: session.token, url: url), cookie: session.cookie)
            #expect(status == .badRequest)

            let reloaded = try #require(try await APICourseContentItem.find(itemID, on: app.db))
            #expect(reloaded.links.map(\.url) == ["https://example.com"])
        }
    }

    // MARK: - Malformed and unknown ids

    @Test func aMalformedOrUnknownItemIDIsNotFound() async throws {
        try await withApp(app) { _ in
            let session = try await instructorSession(code: "CIU_ID", username: "ciu_id")
            let form = ["_csrf": session.token]
            for id in ["not-a-uuid", UUID().uuidString] {
                #expect(
                    try await postForm("/instructor/content-items/\(id)/delete", fields: form, cookie: session.cookie)
                        == .notFound)
                #expect(
                    try await postForm(
                        "/instructor/content-items/\(id)/visibility",
                        fields: form.merging(["isPublished": "false"]) { $1 }, cookie: session.cookie)
                        == .notFound)
            }
        }
    }

    @Test func aMalformedAttachmentIDIsNotFoundAndKeepsTheAttachments() async throws {
        try await withApp(app) { _ in
            let session = try await instructorSession(code: "CIU_ATT", username: "ciu_att")
            let item = try await makeItem(courseID: session.courseID)
            let attachment = ContentAttachment(
                id: UUID(), originalName: "keep.pdf", sizeBytes: 1, sortOrder: 1, label: nil)
            item.attachments = [attachment]
            try await item.save(on: app.db)
            let itemID = try item.requireID()

            let status = try await postForm(
                "/instructor/content-items/\(itemID.uuidString)/attachments/not-a-uuid/delete",
                fields: ["_csrf": session.token], cookie: session.cookie)
            #expect(status == .notFound)

            let reloaded = try #require(try await APICourseContentItem.find(itemID, on: app.db))
            #expect(reloaded.attachments.map(\.id) == [attachment.id])
        }
    }

    // MARK: - Course scope

    @Test func anInstructorCannotEditAnotherCoursesItem() async throws {
        try await withApp(app) { _ in
            let session = try await instructorSession(code: "CIU_MINE", username: "ciu_mine")
            let other = try await makeTestCourse(on: app, code: "CIU_THEIRS", name: "Other")
            let foreign = try await makeItem(courseID: try other.requireID(), title: "Theirs")
            let foreignID = try foreign.requireID()

            let edit = try await postMultipart(
                "/instructor/content-items/\(foreignID.uuidString)/edit",
                fields: editFields(token: session.token), cookie: session.cookie)
            #expect(edit == .forbidden || edit == .notFound)
            let delete = try await postForm(
                "/instructor/content-items/\(foreignID.uuidString)/delete",
                fields: ["_csrf": session.token], cookie: session.cookie)
            #expect(delete == .forbidden || delete == .notFound)

            let reloaded = try #require(try await APICourseContentItem.find(foreignID, on: app.db))
            #expect(reloaded.title == "Theirs")
        }
    }

    // MARK: - A failed file write on create

    /// The upload passes the checks, but the file cannot be written. The
    /// create is all or nothing, so the new item is removed again.
    @Test func aCreateWhoseFileWriteFailsKeepsNoItem() async throws {
        try await withApp(app) { _ in
            let session = try await instructorSession(code: "CIU_WRITE_FAIL", username: "ciu_write_fail")
            // A regular file where the attachments directory should be, so
            // the item directory under it cannot be made.
            let blocker = NSTemporaryDirectory() + "ciu-blocker-\(UUID().uuidString)"
            #expect(FileManager.default.createFile(atPath: blocker, contents: Data("x".utf8)))
            defer { try? FileManager.default.removeItem(atPath: blocker) }
            app.contentFilesDirectory = blocker + "/"

            let status = try await postMultipart(
                "/instructor/content-items",
                fields: [
                    ("_csrf", session.token), ("title", "Week 3 notes"),
                    ("kind", "document"), ("isPublished", "true"),
                ],
                files: [Self.file("attachmentFiles", "notes.txt", Data("notes".utf8))],
                cookie: session.cookie)
            #expect(status != .seeOther)

            let items = try await APICourseContentItem.query(on: app.db)
                .filter(\.$courseID == session.courseID).all()
            #expect(items.isEmpty)
        }
    }

    // MARK: - Add a lecture notebook

    private func lectureFields(
        token: String, language: String?, sectionID: UUID? = nil, isPublished: String? = nil
    ) -> [(String, String)] {
        var fields = [("_csrf", token), ("title", "Lecture 4: Joins")]
        if let language { fields.append(("language", language)) }
        if let sectionID { fields.append(("sectionID", sectionID.uuidString)) }
        if let isPublished { fields.append(("isPublished", isPublished)) }
        return fields
    }

    private func lectures(in courseID: UUID) async throws -> [APICourseContentItem] {
        try await APICourseContentItem.query(on: app.db).filter(\.$courseID == courseID).all()
    }

    private func notebookText(of item: APICourseContentItem) async throws -> String {
        let setupID = try #require(item.lectureTestSetupID)
        let setup = try #require(try await APITestSetup.find(setupID, on: app.db))
        return try String(contentsOfFile: try #require(setup.notebookPath), encoding: .utf8)
    }

    /// With no file, the form makes a blank notebook in the chosen section.
    /// A lecture is hidden unless the form says to show it.
    @Test func theLectureFormMakesAHiddenBlankNotebookInTheSection() async throws {
        try await withApp(app) { _ in
            let session = try await instructorSession(code: "CIU_LECTURE", username: "ciu_lecture")
            let section = APICourseSection(name: "Lectures", sortOrder: 1, courseID: session.courseID)
            try await section.save(on: app.db)
            let sectionID = try section.requireID()

            let status = try await postMultipart(
                "/instructor/content-items/lecture",
                fields: lectureFields(token: session.token, language: "python", sectionID: sectionID),
                cookie: session.cookie)
            #expect(status == .seeOther)

            let item = try #require(try await lectures(in: session.courseID).first)
            #expect(item.kind == .notebook)
            #expect(item.title == "Lecture 4: Joins")
            #expect(item.sectionID == sectionID)
            #expect(item.isPublished == false)
            #expect(try await notebookText(of: item).contains("Lecture 4: Joins"))
        }
    }

    @Test func theLectureFormStoresAnUploadedNotebook() async throws {
        try await withApp(app) { _ in
            let session = try await instructorSession(code: "CIU_LECTURE_UP", username: "ciu_lecture_up")
            let cells = #"[{"cell_type":"markdown","metadata":{},"source":["Uploaded marker 4417"]}]"#
            let notebook = Data(#"{"cells":\#(cells),"metadata":{},"nbformat":4,"nbformat_minor":5}"#.utf8)

            let status = try await postMultipart(
                "/instructor/content-items/lecture",
                fields: lectureFields(token: session.token, language: "python", isPublished: "true"),
                files: [Self.file("notebookFile", "lecture.ipynb", notebook)],
                cookie: session.cookie)
            #expect(status == .seeOther)

            let item = try #require(try await lectures(in: session.courseID).first)
            #expect(item.isPublished)
            #expect(try await notebookText(of: item).contains("Uploaded marker 4417"))
        }
    }

    /// The language has no default, and it must have an editor kernel.
    @Test func theLectureFormRefusesAMissingUnknownOrKernelessLanguage() async throws {
        try await withApp(app) { _ in
            let session = try await instructorSession(code: "CIU_LECTURE_LANG", username: "ciu_lecture_lang")
            let kerneless = try #require(AssignmentLanguage.allCases.first { !LectureNotebookService.hasEditor($0) })
            for language in [nil, "cobol", kerneless.rawValue] {
                let status = try await postMultipart(
                    "/instructor/content-items/lecture",
                    fields: lectureFields(token: session.token, language: language), cookie: session.cookie)
                #expect(status == .badRequest, "language \(language ?? "absent")")
            }
            #expect(try await lectures(in: session.courseID).isEmpty)
            #expect(try await APITestSetup.query(on: app.db).count() == 0)
        }
    }

    @Test func theLectureFormRefusesAFileThatIsNotANotebook() async throws {
        try await withApp(app) { _ in
            let session = try await instructorSession(code: "CIU_LECTURE_BAD", username: "ciu_lecture_bad")
            let status = try await postMultipart(
                "/instructor/content-items/lecture",
                fields: lectureFields(token: session.token, language: "python"),
                files: [Self.file("notebookFile", "lecture.ipynb", Data("not json".utf8))],
                cookie: session.cookie)
            #expect(status == .badRequest)
            #expect(try await lectures(in: session.courseID).isEmpty)
            #expect(try await APITestSetup.query(on: app.db).count() == 0)
        }
    }

    // MARK: - Reorder with no active course

    /// An admin passes the staff gate with no active course. The reorder
    /// then has no course to act on: it answers 200 and changes nothing,
    /// not even the items of an archived course.
    @Test func aReorderByAnAdminWithNoActiveCourseChangesNothing() async throws {
        try await withApp(app) { _ in
            let archived = try await makeTestCourse(on: app, code: "CIU_ARCHIVED", archived: true)
            let first = try await makeItem(courseID: try archived.requireID(), title: "First")
            let second = APICourseContentItem(
                courseID: try archived.requireID(), sectionID: nil, sortOrder: 2, title: "Second",
                kind: .link, links: [ContentLink(label: "Site", url: "https://example.com")], isPublished: true)
            try await second.save(on: app.db)
            let cookie = try await loginUser(username: "ciu_admin", password: "pw", role: "admin", on: app)
            let (csrf, sessionCookie) = try await csrfFields(for: "/", cookie: cookie, on: app)
            let ids = [try second.requireID(), try first.requireID()].map { "\"\($0.uuidString)\"" }

            var status = HTTPStatus.internalServerError
            try await app.asyncTest(
                .POST, "/instructor/content-items/reorder",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: sessionCookie)
                    req.headers.add(name: "x-csrf-token", value: csrf)
                    req.headers.contentType = .json
                    req.body = ByteBuffer(string: #"{"itemIDs":["# + ids.joined(separator: ",") + "]}")
                },
                afterResponse: { res in status = res.status })
            #expect(status == .ok)

            #expect(try #require(try await APICourseContentItem.find(first.id, on: app.db)).sortOrder == 1)
            #expect(try #require(try await APICourseContentItem.find(second.id, on: app.db)).sortOrder == 2)
        }
    }
}
