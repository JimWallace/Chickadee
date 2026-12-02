// Tests/APITests/Courses/CourseBundleImportValidationTests.swift
//
// Integration tests for course bundle import access control and validation:
//
//   POST /admin/courses/import  — accept an uploaded bundle ZIP (admin only)
//
// Closes #70.
//
// Split out of the former CourseBundleTests.swift; the shared fixtures are in
// CourseBundleRouteFixtures.swift.

import Core
import Fluent
import Foundation
import Testing
import VaporTesting

@testable import APIServer

@Suite(.serialized, .timeLimit(.minutes(10))) final class CourseBundleImportValidationTests: CourseBundleRouteFixtures {

    let app: Application

    init() async throws {
        self.app = try await makeTestApp(prefix: "chickadee-cbtest-impval")
    }

    // MARK: - POST /admin/courses/import — access control

    @Test func importRequiresAdmin() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsStudent("teststudent_cb", on: app)
            let zipData = try await makeMinimalBundleZip(courseCode: "IMP_AUTH")
            let (status, _) = try await postImport(cookie: cookie, zipData: zipData)
            #expect(status == .forbidden)

        }
    }

    // MARK: - POST /admin/courses/import — validation errors

    @Test func importRejectsMissingBundleJSON() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsAdmin("testadmin_cb", on: app)

            let stagingDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("cb-no-manifest-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            try "placeholder".write(
                to: stagingDir.appendingPathComponent("readme.txt"),
                atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: stagingDir) }

            let zipData = try await zipDir(stagingDir)
            let (status, _) = try await postImport(cookie: cookie, zipData: zipData)
            #expect(status == .badRequest)

        }
    }

    @Test func importRejectsInvalidBundleJSON() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsAdmin("testadmin_cb", on: app)

            let stagingDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("cb-bad-json-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            try "this is not json!!!".write(
                to: stagingDir.appendingPathComponent("bundle.json"),
                atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: stagingDir) }

            let zipData = try await zipDir(stagingDir)
            let (status, _) = try await postImport(cookie: cookie, zipData: zipData)
            #expect(status == .badRequest)

        }
    }

    @Test func importRejectsWrongSchemaVersion() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsAdmin("testadmin_cb", on: app)

            let badJSON = """
                {"schemaVersion":99,"exportedAt":"2026-01-01T00:00:00Z","exportedBy":"admin",
                 "chickadeeVersion":"0.2.0","course":{"code":"BADVER","name":"X"},
                 "users":[],"enrolledUserBundleIDs":[],"assignments":[],
                 "testSetups":[],"submissions":[],"results":[]}
                """
            let stagingDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("cb-bad-ver-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            try badJSON.write(
                to: stagingDir.appendingPathComponent("bundle.json"),
                atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: stagingDir) }

            let zipData = try await zipDir(stagingDir)
            let (status, _) = try await postImport(cookie: cookie, zipData: zipData)
            #expect(status == .badRequest)

        }
    }

    @Test func importRejectsMissingSetupFile() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsAdmin("testadmin_cb", on: app)

            // Manifest references a setup zip that isn't in the archive
            let badJSON = """
                {"schemaVersion":1,"exportedAt":"2026-01-01T00:00:00Z","exportedBy":"admin",
                 "chickadeeVersion":"0.2.0","course":{"code":"MISSING_FILE","name":"X"},
                 "users":[],"enrolledUserBundleIDs":[],"assignments":[],
                 "testSetups":[{"bundleID":"setup_1","originalID":"setup_ghost",
                                "manifest":"{}","zipFilename":"testsetups/setup_ghost.zip"}],
                 "submissions":[],"results":[]}
                """
            let stagingDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("cb-missing-file-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            // Deliberately NOT writing testsetups/setup_ghost.zip
            try badJSON.write(
                to: stagingDir.appendingPathComponent("bundle.json"),
                atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: stagingDir) }

            let zipData = try await zipDir(stagingDir)
            let (status, _) = try await postImport(cookie: cookie, zipData: zipData)
            #expect(status == .badRequest)

        }
    }

    /// A manifest with one test setup, whose zip is `setupZipFile`, and the
    /// users, content items, submissions and datasets that a test names.
    private func manifest(
        courseCode: String, schemaVersion: Int = 1, users: [BundledUser] = [],
        contentItems: [BundledContentItem] = [], submissions: [BundledSubmission] = [],
        datasets: [BundledDataset]? = nil
    ) -> CourseBundleManifest {
        CourseBundleManifest(
            schemaVersion: schemaVersion, exportedAt: Date(), exportedBy: "test-admin",
            chickadeeVersion: "0.2.0",
            course: BundledCourse(code: courseCode, name: "Refused Import Course"),
            users: users, enrolledUserBundleIDs: [], contentItems: contentItems, assignments: [],
            testSetups: [
                BundledTestSetup(
                    bundleID: "setup_1", originalID: "setup_v", manifest: Self.workerManifestJSON,
                    zipFilename: "testsetups/setup_v.zip")
            ],
            submissions: submissions, results: [], datasets: datasets)
    }

    private var setupZipFile: [String: Data] { ["testsetups/setup_v.zip": Data(Self.dummyZipBytes)] }

    private func courseCount(code: String) async throws -> Int {
        try await APICourse.query(on: app.db).filter(\.$code == code).count()
    }

    /// A dataset format this server does not know is refused by name while
    /// `bundle.json` decodes, not as a bare decoding error.
    @Test func importRejectsADatasetOfAnUnknownFormat() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsAdmin("testadmin_cb", on: app)
            let json = """
                {"schemaVersion":3,"exportedAt":"2026-01-01T00:00:00Z","exportedBy":"admin",
                 "chickadeeVersion":"0.6.0","course":{"code":"FORMAT_UNKNOWN","name":"X"},
                 "users":[],"enrolledUserBundleIDs":[],"assignments":[],
                 "testSetups":[],"submissions":[],"results":[],
                 "datasets":[{"slug":"vitals","name":"Vitals","isPublished":true,
                              "currentVersion":1,"versions":[],"format":"parquet"}]}
                """
            let zipData = try await makeBundleZip(bundleJSON: Data(json.utf8))
            let (status, body) = try await postImport(cookie: cookie, zipData: zipData)
            #expect(status == .badRequest)
            #expect(body.contains("parquet"))
            #expect(body.contains("which this server does not know"))
            #expect(try await courseCount(code: "FORMAT_UNKNOWN") == 0)
        }
    }

    /// A dataset other than CSV needs schemaVersion 3, so a version 2 bundle
    /// that carries one is refused before any file is read.
    @Test func importRejectsANonCSVDatasetInAVersionTwoBundle() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsAdmin("testadmin_cb", on: app)
            let feed = BundledDataset(
                slug: "feed", name: "Feed", description: nil, provenance: nil, licence: nil,
                isPublished: true, currentVersion: 1, versions: [], format: .fhirNdjson)
            let zipData = try await makeBundleZip(
                manifest: manifest(
                    courseCode: "FORMAT_V2", schemaVersion: CourseBundleManifest.datasetsSchemaVersion,
                    datasets: [feed]),
                files: setupZipFile)
            let (status, body) = try await postImport(cookie: cookie, zipData: zipData)
            #expect(status == .badRequest)
            #expect(body.contains("A bundle that carries a dataset other than CSV is schemaVersion 3"))
            #expect(try await courseCount(code: "FORMAT_V2") == 0)
        }
    }

    /// A submission the manifest names must be in the archive. The import
    /// refuses the bundle before it creates the course.
    @Test func importRejectsAMissingSubmissionFile() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsAdmin("testadmin_cb", on: app)
            let zipData = try await makeBundleZip(
                manifest: manifest(
                    courseCode: "MISSING_SUB",
                    users: [
                        BundledUser(
                            bundleID: "user_1", username: "missing_sub_student", displayName: nil,
                            email: nil, role: "user")
                    ],
                    submissions: [
                        BundledSubmission(
                            bundleID: "sub_1", userBundleID: "user_1", testSetupBundleID: "setup_1",
                            attemptNumber: 1, submittedAt: nil, filename: "lab.py",
                            submissionFilename: "submissions/sub_ghost.py")
                    ]),
                files: setupZipFile)
            let (status, body) = try await postImport(cookie: cookie, zipData: zipData)
            #expect(status == .badRequest)
            // The JSON error body escapes "/", so the check names the file alone.
            #expect(body.contains("invalid submission file: submissions"))
            #expect(body.contains("sub_ghost.py"))
            #expect(try await courseCount(code: "MISSING_SUB") == 0)
            let users = try await APIUser.query(on: app.db).filter(\.$username == "missing_sub_student").count()
            #expect(users == 0)
        }
    }

    /// A content attachment must be `content/<uuid>` and in the archive. A
    /// name that is not a UUID is refused even when the file is there, so a
    /// crafted name cannot reach a file outside `content/`.
    @Test(arguments: [
        // A UUID name whose file the archive does not hold.
        ("content/0B9E1A52-4C7D-4F0E-9E43-6A0B6F1F2C11", false),
        // A file that is in the archive, under a name that is not a UUID.
        ("content/notes.pdf", true),
    ])
    func importRejectsABadContentAttachment(bundleFilename: String, shipFile: Bool) async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsAdmin("testadmin_cb", on: app)
            let code = shipFile ? "ATT_NOT_UUID" : "ATT_MISSING"
            var files = setupZipFile
            if shipFile { files[bundleFilename] = Data("attachment".utf8) }
            let item = BundledContentItem(
                sectionBundleID: nil, title: "Reading", kind: "document", description: nil, links: [],
                attachments: [
                    BundledAttachment(
                        originalName: "notes.pdf", sizeBytes: 10, label: nil, sortOrder: 0,
                        bundleFilename: bundleFilename)
                ],
                updatedLabel: nil, isPublished: true, sortOrder: 1)
            let zipData = try await makeBundleZip(
                manifest: manifest(courseCode: code, contentItems: [item]), files: files)
            let (status, body) = try await postImport(cookie: cookie, zipData: zipData)
            #expect(status == .badRequest)
            // The JSON error body escapes "/", so the check names the file alone.
            #expect(body.contains("invalid content attachment file: content"))
            #expect(body.contains(String(bundleFilename.dropFirst("content/".count))))
            #expect(try await courseCount(code: code) == 0)
        }
    }

    /// A content item kind this server does not know is refused with its
    /// name, not imported as a link in silence (#2172).
    @Test func importRejectsAnUnknownContentItemKind() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsAdmin("testadmin_cb", on: app)
            let zipData = try await makeMinimalBundleZip(
                courseCode: "UNKNOWN_KIND",
                contentItems: [
                    BundledContentItem(
                        sectionBundleID: nil, title: "Week 1", kind: "hologram", description: nil,
                        links: [], updatedLabel: nil, isPublished: true, sortOrder: 1)
                ])
            let (status, body) = try await postImport(cookie: cookie, zipData: zipData)
            #expect(status == .badRequest)
            #expect(body.contains("hologram"))
            #expect(body.contains("Week 1"))
            let count = try await APICourse.query(on: app.db).filter(\.$code == "UNKNOWN_KIND").count()
            #expect(count == 0)
        }
    }

    /// A section's legacy grading mode is read by nothing, so even a value
    /// this server does not know imports, with the section's name.
    @Test func importIgnoresASectionsLegacyGradingMode() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsAdmin("testadmin_cb", on: app)
            let zipData = try await makeMinimalBundleZip(
                courseCode: "UNKNOWN_MODE",
                sections: [
                    BundledSection(
                        bundleID: "section_1", name: "Labs", defaultGradingMode: "quantum", sortOrder: 1)
                ])
            let (status, _) = try await postImport(cookie: cookie, zipData: zipData)
            #expect(status != .badRequest)
            let course = try #require(
                try await APICourse.query(on: app.db).filter(\.$code == "UNKNOWN_MODE").first())
            let sections = try await APICourseSection.query(on: app.db)
                .filter(\.$courseID == course.requireID()).all()
            #expect(sections.map(\.name) == ["Labs"])
        }
    }

    @Test func importRejectsActiveCourseDuplicate() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsAdmin("testadmin_cb", on: app)
            _ = try await makeTestCourse(code: "DUPLICATE101")  // active course

            let zipData = try await makeMinimalBundleZip(courseCode: "DUPLICATE101")
            let (status, _) = try await postImport(cookie: cookie, zipData: zipData)
            #expect(status == .conflict)

        }
    }

    @Test func importAllowsArchivedCourseDuplicate() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsAdmin("testadmin_cb", on: app)
            let archived = try await makeTestCourse(code: "ARCHIVED_IMP")
            archived.isArchived = true
            try await archived.save(on: app.db)

            let zipData = try await makeMinimalBundleZip(courseCode: "ARCHIVED_IMP")
            let (status, _) = try await postImport(cookie: cookie, zipData: zipData)
            // Whatever the page does, NOT a 4xx rejection
            #expect(status != .conflict)
            #expect(status != .forbidden)
            #expect(status != .badRequest)

        }
    }
}
