// Tests/APITests/Assignments/ContentAttachmentTests.swift
//
// Hosted file attachments on course content items (PR B): the storage helper's
// validation, the enrollment-gated download route, draft visibility, lifecycle
// deletion, and the MCP SSRF guard on URL-fetched attachments.

import Core
import Fluent
import Foundation
import Testing
import VaporTesting

@testable import APIServer

@Suite(.serialized) final class ContentAttachmentTests {

    let app: Application

    init() async throws {
        self.app = try await makeTestApp(prefix: "chickadee-attach")
    }

    // MARK: - Helpers

    private func req() -> Request {
        makeTestRequest(on: app)
    }

    /// Creates a content item and stores one attachment (bytes on disk +
    /// metadata on the item), returning both ids.
    private func makeItemWithAttachment(
        courseID: UUID, isPublished: Bool = true, name: String = "notes.pdf",
        bytes: Data = Data("hello pdf".utf8)
    ) async throws -> (item: APICourseContentItem, attachmentID: UUID) {
        let item = APICourseContentItem(
            courseID: courseID, sortOrder: 1, title: "Material", kind: .document,
            isPublished: isPublished)
        try await item.save(on: app.db)
        let itemID = try item.requireID()
        let attachment = try await ContentAttachmentStore.store(
            bytes: bytes, originalName: name, label: nil, sortOrder: 1, itemID: itemID, on: req())
        item.attachments = [attachment]
        try await item.save(on: app.db)
        return (item, attachment.id)
    }

    // MARK: - Store validation

    @Test func storeWritesFileAndMetadata() async throws {
        try await withApp(app) { _ in
            let course = try await makeTestCourse(on: app, code: "AT_STORE", mode: .auto)
            let (item, attachmentID) = try await makeItemWithAttachment(
                courseID: try course.requireID(), name: "lecture.pdf")
            let itemID = try item.requireID()
            let path = ContentAttachmentStore.path(app, itemID: itemID, attachmentID: attachmentID)
            #expect(FileManager.default.fileExists(atPath: path))
            let reloaded = try #require(try await APICourseContentItem.find(itemID, on: app.db))
            #expect(reloaded.attachments.count == 1)
            #expect(reloaded.attachments.first?.originalName == "lecture.pdf")
        }
    }

    /// The stored metadata keeps the trimmed name and label, the byte count
    /// and the sort order. A blank label is no label.
    @Test func storeTrimsTheNameAndLabelAndKeepsSizeAndOrder() async throws {
        try await withApp(app) { _ in
            let itemID = UUID()
            let bytes = Data("twelve bytes".utf8)

            let labelled = try await ContentAttachmentStore.store(
                bytes: bytes, originalName: "  lecture.pdf\n", label: "  Week 3 slides ", sortOrder: 7,
                itemID: itemID, on: req())
            let blank = try await ContentAttachmentStore.store(
                bytes: bytes, originalName: "notes.txt", label: "   ", sortOrder: 8, itemID: itemID, on: req())

            #expect(labelled.originalName == "lecture.pdf")
            #expect(labelled.label == "Week 3 slides")
            #expect(labelled.sizeBytes == 12)
            #expect(labelled.sortOrder == 7)
            #expect(blank.label == nil)
            #expect(blank.sortOrder == 8)
        }
    }

    /// Removing one attachment's file keeps the item's other files.
    @Test func removeFileRemovesOnlyThatAttachment() async throws {
        try await withApp(app) { _ in
            let itemID = UUID()
            let removed = try await ContentAttachmentStore.store(
                bytes: Data("a".utf8), originalName: "a.pdf", label: nil, sortOrder: 1, itemID: itemID, on: req())
            let kept = try await ContentAttachmentStore.store(
                bytes: Data("b".utf8), originalName: "b.pdf", label: nil, sortOrder: 2, itemID: itemID, on: req())

            ContentAttachmentStore.removeFile(app, itemID: itemID, attachmentID: removed.id)

            #expect(
                !FileManager.default.fileExists(
                    atPath: ContentAttachmentStore.path(app, itemID: itemID, attachmentID: removed.id)))
            #expect(
                FileManager.default.fileExists(
                    atPath: ContentAttachmentStore.path(app, itemID: itemID, attachmentID: kept.id)))
        }
    }

    // MARK: - Gated serving

    @Test func enrolledStudentDownloadsAttachment() async throws {
        try await withApp(app) { _ in
            let course = try await makeTestCourse(on: app, code: "AT_SERVE", mode: .auto)
            let (item, attachmentID) = try await makeItemWithAttachment(
                courseID: try course.requireID(), bytes: Data("PDF-BYTES".utf8))
            let itemID = try item.requireID()
            // Auto-enroll a student on login into the .auto course.
            let cookie = try await loginUser(username: "at_student", password: "pw", role: "student", on: app)

            try await app.asyncTest(
                .GET, "/content-files/\(itemID)/\(attachmentID)",
                beforeRequest: { req in req.headers.add(name: .cookie, value: cookie) },
                afterResponse: { res in
                    #expect(res.status == .ok)
                    #expect(res.body.string == "PDF-BYTES")
                    #expect((res.headers.first(name: .contentDisposition) ?? "").contains("attachment"))
                })
        }
    }

    /// An attachment ID that the item does not hold is 404 for an enrolled
    /// student, on both the download and the view route. An attachment of
    /// another item is not served through this item.
    @Test func anAttachmentTheItemDoesNotHoldIsNotFound() async throws {
        try await withApp(app) { _ in
            let course = try await makeTestCourse(on: app, code: "AT_MISS", mode: .auto)
            let courseID = try course.requireID()
            let (item, _) = try await makeItemWithAttachment(courseID: courseID)
            let (_, otherAttachmentID) = try await makeItemWithAttachment(
                courseID: courseID, bytes: Data("OTHER-ITEM".utf8))
            let itemID = try item.requireID()
            let cookie = try await loginUser(username: "at_miss_student", password: "pw", role: "student", on: app)

            for attachmentID in [UUID(), otherAttachmentID] {
                for suffix in ["", "/view"] {
                    try await app.asyncTest(
                        .GET, "/content-files/\(itemID)/\(attachmentID)\(suffix)",
                        beforeRequest: { req in req.headers.add(name: .cookie, value: cookie) },
                        afterResponse: { res in
                            #expect(res.status == .notFound, "\(attachmentID)\(suffix)")
                            #expect(!res.body.string.contains("OTHER-ITEM"))
                        })
                }
            }
        }
    }

    @Test func outsiderIsDeniedAttachment() async throws {
        try await withApp(app) { _ in
            // The item's course is CLOSED so a stranger isn't auto-enrolled.
            let course = APICourse(code: "AT_OUT", name: "Closed", enrollmentMode: .closed)
            try await course.save(on: app.db)
            let (item, attachmentID) = try await makeItemWithAttachment(courseID: try course.requireID())
            let itemID = try item.requireID()
            let cookie = try await loginUser(username: "at_outsider", password: "pw", role: "student", on: app)

            try await app.asyncTest(
                .GET, "/content-files/\(itemID)/\(attachmentID)",
                beforeRequest: { req in req.headers.add(name: .cookie, value: cookie) },
                afterResponse: { res in
                    #expect(res.status == .forbidden || res.status == .notFound)
                })
        }
    }

    @Test func draftAttachmentHiddenFromStudentButVisibleToStaff() async throws {
        try await withApp(app) { _ in
            let course = try await makeTestCourse(on: app, code: "AT_DRAFT", mode: .auto)
            let courseID = try course.requireID()
            let (item, attachmentID) = try await makeItemWithAttachment(
                courseID: courseID, isPublished: false)
            let itemID = try item.requireID()
            let path = "/content-files/\(itemID)/\(attachmentID)"

            let studentCookie = try await loginUser(
                username: "at_draft_student", password: "pw", role: "student", on: app)
            try await app.asyncTest(
                .GET, path,
                beforeRequest: { req in req.headers.add(name: .cookie, value: studentCookie) },
                afterResponse: { res in #expect(res.status == .notFound) })

            let staffCookie = try await loginUser(
                username: "at_draft_staff", password: "pw", role: "instructor", on: app)
            try await promoteToInstructor("at_draft_staff", on: app)
            try await app.asyncTest(
                .GET, path,
                beforeRequest: { req in req.headers.add(name: .cookie, value: staffCookie) },
                afterResponse: { res in #expect(res.status == .ok) })
        }
    }

    // MARK: - Lifecycle

    @Test func deletingItemRemovesAttachmentFiles() async throws {
        try await withApp(app) { _ in
            let course = try await makeTestCourse(on: app, code: "AT_DELETE", mode: .auto)
            let (item, attachmentID) = try await makeItemWithAttachment(courseID: try course.requireID())
            let itemID = try item.requireID()
            let path = ContentAttachmentStore.path(app, itemID: itemID, attachmentID: attachmentID)
            #expect(FileManager.default.fileExists(atPath: path))

            ContentAttachmentStore.removeDirectory(app, itemID: itemID)
            #expect(!FileManager.default.fileExists(atPath: path))
        }
    }

    // MARK: - MCP SSRF guard

    @Test func mcpAttachRejectsPrivateAddress() async throws {
        try await withApp(app) { app in
            let course = try await makeTestCourse(on: app, code: "AT_MCP", mode: .auto)
            let courseID = try course.requireID()
            let tester = try await makeTestUser(on: app, username: "at_mcp", role: "instructor")
            try await makeTestEnrollment(on: app, userID: tester.requireID(), courseID: courseID)
            let context = ToolContext(
                request: req(), subject: "at_mcp", grantedScopes: [.write])

            // A loopback URL is refused by the SSRF guard before any fetch.
            await #expect(throws: MCPToolError.self) {
                _ = try await CreateContentItemTool().execute(
                    .init(
                        courseCode: "AT_MCP", title: "Doc", kind: "document", links: nil,
                        attachments: [.init(label: nil, sourceUrl: "https://127.0.0.1/secret.pdf")],
                        description: nil, updatedLabel: nil, courseSectionID: nil, isPublished: nil),
                    context)
            }
        }
    }
}

/// `ContentAttachmentStore.validate` reads no app state, so these tests need
/// no app.
@Suite struct ContentAttachmentValidationTests {
    @Test func storeRejectsDisallowedType() {
        #expect(throws: ContentAttachmentStore.StoreError.self) {
            _ = try ContentAttachmentStore.validate(
                bytes: Data("x".utf8), originalName: "malware.exe")
        }
    }

    @Test func storeRejectsUnsafeName() {
        #expect(throws: ContentAttachmentStore.StoreError.self) {
            _ = try ContentAttachmentStore.validate(
                bytes: Data("x".utf8), originalName: "../escape.pdf")
        }
    }

    /// Each hosted type is accepted, in any case, and the name comes back as
    /// it was given. The list is written out here so that a type dropped
    /// from `allowedExtensions` fails.
    @Test(arguments: [
        "pdf", "ipynb", "png", "jpg", "jpeg", "gif", "svg", "webp",
        "txt", "md", "csv", "tsv", "json", "py", "docx", "pptx", "xlsx",
    ])
    func eachAllowedTypeIsAcceptedInAnyCase(ext: String) throws {
        for name in ["file.\(ext)", "File.\(ext.uppercased())"] {
            #expect(try ContentAttachmentStore.validate(bytes: Data("x".utf8), originalName: name) == name)
        }
    }

    @Test func surroundingWhitespaceIsTrimmedFromTheName() throws {
        let name = try ContentAttachmentStore.validate(bytes: Data("x".utf8), originalName: " \tnotes.pdf \n")
        #expect(name == "notes.pdf")
    }

    @Test func aFileOfExactlyTheCapIsAccepted() throws {
        let atCap = Data(count: ContentAttachmentStore.maxFileBytes)
        #expect(try ContentAttachmentStore.validate(bytes: atCap, originalName: "big.pdf") == "big.pdf")
    }

    @Test func storeRejectsOversize() {
        let tooBig = Data(count: ContentAttachmentStore.maxFileBytes + 1)
        #expect(throws: ContentAttachmentStore.StoreError.self) {
            _ = try ContentAttachmentStore.validate(bytes: tooBig, originalName: "big.pdf")
        }
    }
}
