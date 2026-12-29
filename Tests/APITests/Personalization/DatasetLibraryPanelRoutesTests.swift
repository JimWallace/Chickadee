// Tests/APITests/Personalization/DatasetLibraryPanelRoutesTests.swift
//
// The course dataset library in the edit page's Files panel
// (docs/datasets-course-library.md §4.5, slice 5b). Attach copies the newest
// version with course scope, and the edit page then shows where the file
// comes from. Update moves to the newest version. The scope box sets the
// scope. Detach keeps the file, or removes it on request. Promote moves a CSV
// support file into the library, and only a CSV is offered. A dataset of
// another course cannot be attached, and a refusal is a 400 with its reason.

import Core
import Fluent
import Foundation
import Testing
import VaporTesting

@testable import APIServer

@Suite(.serialized, .timeLimit(.minutes(5))) final class DatasetLibraryPanelRoutesTests {

    let app: Application

    init() async throws {
        self.app = try await makeTestApp(prefix: "chickadee-ds-panel")
    }

    private static let libraryCSV = "id,ward,systolic\n1,A,120\n2,B,131\n3,A,118\n"
    private static let newerCSV = "id,ward,systolic\n1,A,121\n2,B,130\n"

    private var blobs: AssignmentVersionBlobStore {
        AssignmentVersionBlobStore(testSetupsDirectory: app.testSetupsDirectory)
    }

    private struct Fixture {
        let courseID: UUID
        let setupID: String
        let assignmentID: String
        let cookie: String
        let csrf: String
        let dataset: APICourseDataset

        var base: String { "/instructor/\(assignmentID)/datasets/library/" }
    }

    /// A course with one published assignment that bundles `cases.csv` and
    /// `notes.txt`, a library dataset `ward-cases` whose file is `lib.csv`,
    /// and an instructor session. `graderOnly` names the bundled files that
    /// the manifest marks grader-only.
    private func fixture(_ tag: String, graderOnly: [String] = []) async throws -> Fixture {
        let course = APICourse(code: "DLP\(tag)", name: "Library panel", enrollmentMode: .auto)
        try await course.save(on: app.db)
        let courseID = try course.requireID()

        let setupID = "dlp_\(UUID().uuidString.prefix(8))"
        try await writeZipFixture(
            at: app.testSetupsDirectory + setupID + ".zip",
            entries: [("cases.csv", "id,ward\n1,3A\n2,3B\n3,3A\n"), ("notes.txt", "notes")])
        let graderOnlyJSON = graderOnly.map { "\"\($0)\"" }.joined(separator: ",")
        try await makeTestSetup(
            on: app, id: setupID, courseID: courseID,
            manifest: #"{"schemaVersion":1,"requiredFiles":[],"testSuites":[],"timeLimitSeconds":10,"#
                + #""makefile":null,"graderOnlyFiles":["# + graderOnlyJSON + "]}",
            withNotebook: false, withZip: false)
        let assignment = try await makeTestAssignment(
            on: app, testSetupID: setupID, courseID: courseID, title: "Library lab")

        let dataset = try await CourseDatasetService.create(
            courseID: courseID, dataset: .init(name: "Ward cases", slug: "ward-cases"),
            upload: .init(filename: "lib.csv", bytes: Data(Self.libraryCSV.utf8)), blobs: blobs, on: app.db
        ).dataset

        let username = "dlp_inst_\(tag)"
        let cookie = try await loginUser(username: username, password: "pw", role: "user", on: app)
        try await promoteToInstructor(username, on: app)
        let (csrf, sessionCookie) = try await csrfFields(
            for: "/instructor/\(assignment.publicID)/edit", cookie: cookie, on: app)
        return Fixture(
            courseID: courseID, setupID: setupID, assignmentID: assignment.publicID, cookie: sessionCookie,
            csrf: csrf, dataset: dataset)
    }

    @discardableResult
    private func post(
        _ fx: Fixture, _ op: String, _ body: String, expect expected: HTTPStatus = .ok
    ) async throws -> String {
        var text = ""
        try await app.asyncTest(
            .POST, fx.base + op,
            beforeRequest: { req in
                req.headers.add(name: .cookie, value: fx.cookie)
                req.headers.add(name: "x-csrf-token", value: fx.csrf)
                req.headers.contentType = .json
                req.body = ByteBuffer(string: body)
            },
            afterResponse: { res in
                #expect(res.status == expected, "\(op) — got \(res.status): \(res.body.string)")
                text = res.body.string
            })
        return text
    }

    private func editPage(_ fx: Fixture) async throws -> String {
        var html = ""
        try await app.asyncTest(
            .GET, "/instructor/\(fx.assignmentID)/edit",
            beforeRequest: { req in req.headers.add(name: .cookie, value: fx.cookie) },
            afterResponse: { res in
                #expect(res.status == .ok)
                html = res.body.string
            })
        return html
    }

    /// The edit page's table row for `file`: the text from its `<tr` to its
    /// `</tr>`.
    private func row(_ file: String, in html: String) throws -> String {
        let rows = html.components(separatedBy: "<tr").filter { $0.contains(#"data-support-file="\#(file)""#) }
        try #require(rows.count == 1, "one row for \(file)")
        let end = try #require(rows[0].range(of: "</tr>"))
        return String(rows[0][..<end.lowerBound])
    }

    /// The scope box's `<input>` tag in `row`.
    private func scopeBox(in row: String) throws -> Substring {
        let start = try #require(row.range(of: "js-library-scope"))
        let end = try #require(row[start.upperBound...].firstIndex(of: ">"))
        return row[start.lowerBound..<end]
    }

    private func specs(_ fx: Fixture) async throws -> [String: DatasetSpec] {
        let setup = try #require(try await APITestSetup.find(fx.setupID, on: app.db))
        return setup.decodedManifest()?.datasetSpecsByFile ?? [:]
    }

    private func zipEntries(_ fx: Fixture) async -> Set<String> {
        Set(await listZipEntries(zipPath: app.testSetupsDirectory + fx.setupID + ".zip"))
    }

    // MARK: - Attach

    @Test func attachCopiesTheNewestVersionWithCourseScope() async throws {
        try await withApp(app) { _ in
            let fx = try await fixture("a")
            let before = try await editPage(fx)
            #expect(before.contains("Ward cases (v1)"), "the attach control lists the library")

            try await post(fx, "attach", #"{"slug":"ward-cases"}"#)
            let spec = try #require(try await specs(fx)["lib.csv"])
            #expect(spec.source == DatasetSource(slug: "ward-cases", version: 1))
            #expect(spec.scope == .course)
            #expect(spec.sampleSize == nil)
            #expect(await zipEntries(fx).contains("lib.csv"))

            let after = try await editPage(fx)
            // The attached file is a dataset: it leaves the Files table for
            // the Datasets table, named with the version it pins.
            let parts = after.components(separatedBy: #"id="assignment-datasets""#)
            try #require(parts.count == 2, "the Datasets block renders once")
            #expect(!parts[0].contains(#"data-support-file="lib.csv""#))
            #expect(parts[1].contains(#"data-support-file="lib.csv""#))
            #expect(parts[1].contains("Ward cases"))
            #expect(parts[1].contains(">v1<"))
            #expect(after.contains("js-library-scope"))
            #expect(after.contains("js-library-remove"))
        }
    }

    /// The Datasets row names the library entry with a link to its page,
    /// shows the version that the file pins (not the newest), checks the scope
    /// box only for course scope, and offers an update only when a newer
    /// version exists.
    @Test func theDatasetRowShowsTheEntryThePinnedVersionAndTheScope() async throws {
        try await withApp(app) { _ in
            let fx = try await fixture("k")
            try await post(fx, "attach", #"{"slug":"ward-cases"}"#)
            var attached = try row("lib.csv", in: try await editPage(fx))
            #expect(attached.contains(">Ward cases<"))
            #expect(attached.contains(#"href="/instructor/datasets/view?slug=ward-cases""#))
            #expect(attached.contains(">v1<"))
            #expect(try scopeBox(in: attached).contains("checked"))
            #expect(!attached.contains("js-library-update"), "v1 is the newest version")

            try await post(fx, "scope", #"{"file":"lib.csv","courseScoped":false}"#)
            _ = try await CourseDatasetService.addVersion(
                to: fx.dataset, upload: .init(filename: "lib.csv", bytes: Data(Self.newerCSV.utf8)), blobs: blobs,
                on: app.db)
            attached = try row("lib.csv", in: try await editPage(fx))
            #expect(!(try scopeBox(in: attached).contains("checked")))
            #expect(attached.contains(">v1<"), "the file still pins v1")
            #expect(!attached.contains(">v2<"))
            #expect(attached.contains("Update to v2"))
        }
    }

    /// A file whose library entry is gone keeps its row, named by the slug
    /// that the file pins, with no update to offer.
    @Test func anAttachmentWhoseDatasetIsGoneIsNamedBySlug() async throws {
        try await withApp(app) { _ in
            let fx = try await fixture("l")
            try await post(fx, "attach", #"{"slug":"ward-cases"}"#)
            try await APICourseDatasetVersion.query(on: app.db)
                .filter(\.$datasetID == fx.dataset.requireID())
                .delete()
            try await fx.dataset.delete(on: app.db)

            let html = try await editPage(fx)
            let attached = try row("lib.csv", in: html)
            #expect(attached.contains(">ward-cases<"))
            #expect(attached.contains(">v1<"))
            #expect(!attached.contains("js-library-update"))
            #expect(!html.contains("js-library-attach-select"), "the library is empty")
        }
    }

    @Test func aDatasetOfAnotherCourseCannotBeAttached() async throws {
        try await withApp(app) { _ in
            let fx = try await fixture("b")
            let other = try await makeTestCourse(on: app, code: "DLPX", name: "Other").requireID()
            _ = try await CourseDatasetService.create(
                courseID: other, dataset: .init(name: "Elsewhere", slug: "elsewhere"),
                upload: .init(filename: "far.csv", bytes: Data(Self.libraryCSV.utf8)), blobs: blobs, on: app.db)
            try await post(fx, "attach", #"{"slug":"elsewhere"}"#, expect: .notFound)
            #expect(try await specs(fx).isEmpty)
        }
    }

    @Test func aRefusedAttachIsABadRequestWithItsReason() async throws {
        try await withApp(app) { _ in
            let fx = try await fixture("c")
            let text = try await post(
                fx, "attach", #"{"slug":"ward-cases","filename":"cases.csv"}"#, expect: .badRequest)
            #expect(text.contains("cases.csv"))
        }
    }

    // MARK: - Update, scope, detach

    @Test func updateMovesToTheNewestVersion() async throws {
        try await withApp(app) { _ in
            let fx = try await fixture("d")
            try await post(fx, "attach", #"{"slug":"ward-cases"}"#)
            _ = try await CourseDatasetService.addVersion(
                to: fx.dataset, upload: .init(filename: "lib.csv", bytes: Data(Self.newerCSV.utf8)), blobs: blobs,
                on: app.db)
            #expect(try await editPage(fx).contains("Update to v2"))

            try await post(fx, "update", #"{"file":"lib.csv"}"#)
            #expect(try await specs(fx)["lib.csv"]?.source?.version == 2)
            let zip = app.testSetupsDirectory + fx.setupID + ".zip"
            #expect(await readScriptFromZip(zipPath: zip, filename: "lib.csv") == Self.newerCSV)
        }
    }

    @Test func theScopeBoxSetsTheScope() async throws {
        try await withApp(app) { _ in
            let fx = try await fixture("e")
            try await post(fx, "attach", #"{"slug":"ward-cases"}"#)
            try await post(fx, "scope", #"{"file":"lib.csv","courseScoped":false}"#)
            #expect(try await specs(fx)["lib.csv"]?.scope == .assignment)
            try await post(fx, "scope", #"{"file":"lib.csv","courseScoped":true}"#)
            #expect(try await specs(fx)["lib.csv"]?.scope == .course)
            // A file that is not attached has no scope to set.
            try await post(fx, "scope", #"{"file":"cases.csv","courseScoped":true}"#, expect: .badRequest)
        }
    }

    @Test func detachKeepsTheFileOrRemovesItOnRequest() async throws {
        try await withApp(app) { _ in
            let fx = try await fixture("f")
            try await post(fx, "attach", #"{"slug":"ward-cases"}"#)
            try await post(fx, "detach", #"{"file":"lib.csv"}"#)
            #expect(await zipEntries(fx).contains("lib.csv"))
            #expect(try await specs(fx)["lib.csv"]?.source == nil)

            try await post(fx, "attach", #"{"slug":"ward-cases","filename":"lib2.csv"}"#)
            try await post(fx, "detach", #"{"file":"lib2.csv","removeFile":true}"#)
            #expect(!(await zipEntries(fx).contains("lib2.csv")))
            #expect(try await specs(fx)["lib2.csv"] == nil)
        }
    }

    @Test func aScopeBodyWithoutAValueIsRefused() async throws {
        try await withApp(app) { _ in
            let fx = try await fixture("h")
            try await post(fx, "attach", #"{"slug":"ward-cases"}"#)
            try await post(fx, "scope", #"{"file":"lib.csv"}"#, expect: .badRequest)
            #expect(try await specs(fx)["lib.csv"]?.scope == .course)
        }
    }

    // MARK: - Re-grade

    private func retestedHash(_ fx: Fixture) async throws -> (stamped: String?, current: String) {
        let setup = try #require(try await APITestSetup.find(fx.setupID, on: app.db))
        return (setup.lastRetestedManifestHash, manifestHash(setup.manifest))
    }

    /// Each edit that changes a student's rows runs the steps after an edit,
    /// which stamp the manifest they re-graded.
    @Test func attachAndAScopeChangeReGradeAndAPromoteDoesNot() async throws {
        try await withApp(app) { _ in
            let fx = try await fixture("i")
            try await post(fx, "attach", #"{"slug":"ward-cases"}"#)
            var hashes = try await retestedHash(fx)
            #expect(hashes.stamped == hashes.current)

            try await post(fx, "scope", #"{"file":"lib.csv","courseScoped":false}"#)
            hashes = try await retestedHash(fx)
            #expect(hashes.stamped == hashes.current)

            try await post(fx, "promote", #"{"file":"cases.csv"}"#)
            hashes = try await retestedHash(fx)
            #expect(hashes.stamped != hashes.current)
        }
    }

    // MARK: - Promote

    @Test func aPromoteWhoseSlugIsTakenGetsTheNextFreeOne() async throws {
        try await withApp(app) { _ in
            let fx = try await fixture("j")
            _ = try await CourseDatasetService.create(
                courseID: fx.courseID, dataset: .init(name: "Cases", slug: "cases"),
                upload: .init(filename: "other.csv", bytes: Data(Self.libraryCSV.utf8)), blobs: blobs, on: app.db)
            try await post(fx, "promote", #"{"file":"cases.csv"}"#)
            #expect(try await specs(fx)["cases.csv"]?.source == DatasetSource(slug: "cases-2", version: 1))
        }
    }

    @Test func promoteMovesACSVSupportFileIntoTheLibrary() async throws {
        try await withApp(app) { _ in
            let fx = try await fixture("g")
            let html = try await editPage(fx)
            // One promote button: for cases.csv, and none for notes.txt.
            #expect(html.components(separatedBy: "js-library-promote").count == 2)

            try await post(fx, "promote", #"{"file":"cases.csv"}"#)
            let promoted = try #require(
                try await CourseDatasetService.find(courseID: fx.courseID, slug: "cases", on: app.db))
            #expect(promoted.name == "cases")
            #expect(!promoted.isPublished)
            #expect(try await specs(fx)["cases.csv"]?.source == DatasetSource(slug: "cases", version: 1))
        }
    }

    /// A grader-only CSV is not offered for promote, because a promote
    /// refuses it.
    @Test func aGraderOnlyCSVIsNotOfferedForPromote() async throws {
        try await withApp(app) { _ in
            let fx = try await fixture("m", graderOnly: ["cases.csv"])
            let html = try await editPage(fx)
            #expect(html.contains(#"data-support-file="cases.csv""#))
            #expect(!html.contains("js-library-promote"))
        }
    }
}
