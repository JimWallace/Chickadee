// Tests/APITests/Assignments/ScriptEditRoutesTests.swift
//
// Integration tests for the script CRUD endpoints:
//
//   GET    /instructor/:assignmentID/scripts/:filename
//   PUT    /instructor/:assignmentID/scripts/:filename
//   POST   /instructor/:assignmentID/scripts
//   DELETE /instructor/:assignmentID/scripts/:filename

import ChickadeeTestSupport
import Core
import Fluent
import Foundation
import Testing
import VaporTesting

@testable import APIServer

@Suite(.serialized, .requiresZipTools, .timeLimit(.minutes(3))) final class ScriptEditRoutesTests {

    let app: Application

    init() async throws {
        self.app = try await makeTestApp(prefix: "chickadee-scripts")
    }

    // MARK: - Auth helpers

    // MARK: - DB/fixture helpers

    @discardableResult
    private func insertSetup(
        id: String, withEntries entries: [(name: String, content: String)] = []
    ) async throws -> APITestSetup {
        let manifest = """
            {"schemaVersion":1,"gradingMode":"browser","requiredFiles":[],"testSuites":[],"timeLimitSeconds":10,"makefile":null}
            """
        let courseID = try await app.testCourseID(code: "SCR101", name: "Script Test Course")
        let zipPath = app.testSetupsDirectory + "\(id).zip"
        // `zip` refuses to write an archive with no entries, so an empty list
        // gets one placeholder file.
        let allEntries =
            entries.isEmpty ? [("test_runtime.py", "# placeholder\n")] : entries.map { ($0.name, $0.content) }
        try await writeZipFixture(at: zipPath, entries: allEntries)
        let setup = APITestSetup(id: id, manifest: manifest, zipPath: zipPath, courseID: courseID)
        try await setup.save(on: app.db)
        return setup
    }

    @discardableResult
    private func insertAssignment(testSetupID: String, title: String) async throws -> APIAssignment {
        let courseID = try await app.testCourseID(code: "SCR101", name: "Script Test Course")
        let a = APIAssignment(
            testSetupID: testSetupID, title: title, dueAt: nil, visibility: .open,
            courseID: courseID)
        try await a.save(on: app.db)
        return a
    }

    // MARK: - GET /instructor/:assignmentID/scripts/:filename

    @Test func getScriptReturnsContentForInstructor() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsCourseInstructor(
                username: "testinstructor_scripts", courseCode: "SCR101", on: app)
            try await insertSetup(
                id: "sc_get1",
                withEntries: [
                    ("test_foo.py", "print('hello')\n")
                ])
            let a = try await insertAssignment(testSetupID: "sc_get1", title: "GetTest")
            let id = a.publicID

            try await app.asyncTest(
                .GET, "/instructor/\(id)/scripts/test_foo.py",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: cookie)
                },
                afterResponse: { res in
                    #expect(res.status == .ok)
                    #expect(
                        res.body.string.contains("print('hello')"),
                        "Expected script content in response, got: \(res.body.string.prefix(200))")
                }
            )

        }
    }

    @Test func getScriptReturns404ForUnknownFile() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsCourseInstructor(
                username: "testinstructor_scripts", courseCode: "SCR101", on: app)
            try await insertSetup(id: "sc_get2", withEntries: [("test_a.py", "pass\n")])
            let a = try await insertAssignment(testSetupID: "sc_get2", title: "GetMissing")
            let id = a.publicID

            try await app.asyncTest(
                .GET, "/instructor/\(id)/scripts/does_not_exist.py",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: cookie)
                },
                afterResponse: { res in
                    #expect(res.status == .notFound)
                }
            )

        }
    }

    @Test func getScriptReturns403ForStudent() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsStudent("teststudent_scripts", on: app)
            try await insertSetup(id: "sc_get3", withEntries: [("test_a.py", "pass\n")])
            let a = try await insertAssignment(testSetupID: "sc_get3", title: "GetStudent")
            let id = a.publicID

            try await app.asyncTest(
                .GET, "/instructor/\(id)/scripts/test_a.py",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: cookie)
                },
                afterResponse: { res in
                    #expect(res.status == .forbidden)
                }
            )

        }
    }

    @Test func getScriptReturns404ForUnknownAssignment() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsCourseInstructor(
                username: "testinstructor_scripts", courseCode: "SCR101", on: app)

            try await app.asyncTest(
                .GET, "/instructor/zzzzzzzzz/scripts/test_a.py",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: cookie)
                },
                afterResponse: { res in
                    // Invalid public ID format → 404 (from parameter validation)
                    #expect(res.status == .notFound)
                }
            )

        }
    }

    // MARK: - PUT /instructor/:assignmentID/scripts/:filename

    @Test func putScriptUpdatesContent() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsCourseInstructor(
                username: "testinstructor_scripts", courseCode: "SCR101", on: app)
            let (csrf, sessionCookie) = try await csrfFields(for: "/login", cookie: cookie, on: app)
            let setup = try await insertSetup(id: "sc_put1", withEntries: [("test_bar.py", "# old\n")])
            let a = try await insertAssignment(testSetupID: "sc_put1", title: "PutTest")
            let id = a.publicID

            try await app.asyncTest(
                .PUT, "/instructor/\(id)/scripts/test_bar.py",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: sessionCookie)
                    req.headers.add(name: "x-csrf-token", value: csrf)
                    req.headers.contentType = .json
                    req.body = ByteBuffer(string: "{\"content\":\"# new content\\n\"}")
                },
                afterResponse: { res in
                    #expect(res.status == .noContent)
                }
            )

            // Verify the zip on disk was updated.
            let content = await readScriptFromZip(zipPath: setup.zipPath, filename: "test_bar.py")
            #expect(content == "# new content\n", "Expected updated content in zip, got: \(content ?? "nil")")

        }
    }

    @Test func putScriptReturns404ForMissingFile() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsCourseInstructor(
                username: "testinstructor_scripts", courseCode: "SCR101", on: app)
            let (csrf, sessionCookie) = try await csrfFields(for: "/login", cookie: cookie, on: app)
            try await insertSetup(id: "sc_put2", withEntries: [("test_bar.py", "pass\n")])
            let a = try await insertAssignment(testSetupID: "sc_put2", title: "PutMissing")
            let id = a.publicID

            try await app.asyncTest(
                .PUT, "/instructor/\(id)/scripts/nonexistent.py",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: sessionCookie)
                    req.headers.add(name: "x-csrf-token", value: csrf)
                    req.headers.contentType = .json
                    req.body = ByteBuffer(string: "{\"content\":\"# x\\n\"}")
                },
                afterResponse: { res in
                    #expect(res.status == .notFound)
                }
            )

        }
    }

    @Test func putScriptReturns403ForStudent() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsStudent("teststudent_scripts", on: app)
            try await insertSetup(id: "sc_put3", withEntries: [("test_a.py", "pass\n")])
            let a = try await insertAssignment(testSetupID: "sc_put3", title: "PutStudent")
            let id = a.publicID

            try await app.asyncTest(
                .PUT, "/instructor/\(id)/scripts/test_a.py",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: cookie)
                    req.headers.contentType = .json
                    req.body = ByteBuffer(string: "{\"content\":\"# x\\n\"}")
                },
                afterResponse: { res in
                    #expect(res.status == .forbidden)
                }
            )

        }
    }

    // MARK: - POST /instructor/:assignmentID/scripts

    @Test func postScriptCreatesNewFileInZip() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsCourseInstructor(
                username: "testinstructor_scripts", courseCode: "SCR101", on: app)
            let (csrf, sessionCookie) = try await csrfFields(for: "/login", cookie: cookie, on: app)
            let setup = try await insertSetup(id: "sc_post1", withEntries: [])
            let a = try await insertAssignment(testSetupID: "sc_post1", title: "PostTest")
            let id = a.publicID

            try await app.asyncTest(
                .POST, "/instructor/\(id)/scripts",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: sessionCookie)
                    req.headers.add(name: "x-csrf-token", value: csrf)
                    req.headers.contentType = .json
                    req.body = ByteBuffer(
                        string:
                            "{\"filename\":\"test_new.py\",\"content\":\"# new script\\n\",\"tier\":\"public\",\"points\":1}"
                    )
                },
                afterResponse: { res in
                    #expect(res.status == .created)
                    let bodyStr = res.body.string
                    #expect(
                        bodyStr.contains("test_new.py"),
                        "Response should contain filename, got: \(bodyStr.prefix(200))")
                }
            )

            let content = await readScriptFromZip(zipPath: setup.zipPath, filename: "test_new.py")
            #expect(content == "# new script\n", "New file should be in the zip")

        }
    }

    @Test func postScriptAddsEntryToManifest() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsCourseInstructor(
                username: "testinstructor_scripts", courseCode: "SCR101", on: app)
            let (csrf, sessionCookie) = try await csrfFields(for: "/login", cookie: cookie, on: app)
            _ = try await insertSetup(id: "sc_post2", withEntries: [])
            let a = try await insertAssignment(testSetupID: "sc_post2", title: "PostManifest")
            let id = a.publicID

            try await app.asyncTest(
                .POST, "/instructor/\(id)/scripts",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: sessionCookie)
                    req.headers.add(name: "x-csrf-token", value: csrf)
                    req.headers.contentType = .json
                    req.body = ByteBuffer(
                        string:
                            "{\"filename\":\"test_mani.py\",\"content\":\"pass\\n\",\"tier\":\"release\",\"points\":2}")
                },
                afterResponse: { res in
                    #expect(res.status == .created)
                }
            )

            // Reload setup from DB — manifest should now contain the new entry.
            let updated = try #require(try await APITestSetup.find("sc_post2", on: app.db))
            #expect(
                updated.manifest.contains("test_mani.py"),
                "Manifest should contain new entry, got: \(updated.manifest)")
            #expect(
                updated.manifest.contains("\"release\""),
                "Manifest should contain tier 'release', got: \(updated.manifest)")

        }
    }

    /// The suite table's upload sends no tier and no `isTest`, so the server
    /// decides. The browser used to decide from a stale list that filed Lua,
    /// Octave, Racket and Java tests as support files (#1960).
    @Test(arguments: [
        ("publictest_area.lua", true),
        ("publictest_area.m", true),
        ("publictest_area.rkt", true),
        ("PublicTestArea.java", true),
        ("publictest_area.py", true),
        ("data.csv", false),
        ("helpers.hpp", false),
    ])
    func postScriptWithoutATierLetsTheServerClassifyIt(filename: String, isTest: Bool) async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsCourseInstructor(
                username: "testinstructor_scripts", courseCode: "SCR101", on: app)
            let (csrf, sessionCookie) = try await csrfFields(for: "/login", cookie: cookie, on: app)
            let setupID = "sc_cls_" + filename.replacingOccurrences(of: ".", with: "_")
            _ = try await insertSetup(id: setupID, withEntries: [])
            let a = try await insertAssignment(testSetupID: setupID, title: "Classify \(filename)")

            struct Created: Decodable {
                let tier: String
                let isTest: Bool
            }
            var created: Created?
            try await app.asyncTest(
                .POST, "/instructor/\(a.publicID)/scripts",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: sessionCookie)
                    req.headers.add(name: "x-csrf-token", value: csrf)
                    try req.content.encode(["filename": filename, "content": "x\n"], as: .json)
                },
                afterResponse: { res in
                    #expect(res.status == .created)
                    created = try? res.content.decode(Created.self)
                }
            )

            let result = try #require(created)
            #expect(result.isTest == isTest)
            #expect(result.tier == (isTest ? "public" : "support"))
            let updated = try #require(try await APITestSetup.find(setupID, on: app.db))
            let suite = try #require(updated.decodedManifest()).testSuites.map(\.script)
            #expect(suite.contains(filename) == isTest)
        }
    }

    @Test func postScriptReturns409ForDuplicate() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsCourseInstructor(
                username: "testinstructor_scripts", courseCode: "SCR101", on: app)
            let (csrf, sessionCookie) = try await csrfFields(for: "/login", cookie: cookie, on: app)
            try await insertSetup(id: "sc_post3", withEntries: [("test_existing.py", "pass\n")])
            let a = try await insertAssignment(testSetupID: "sc_post3", title: "PostDupe")
            let id = a.publicID

            try await app.asyncTest(
                .POST, "/instructor/\(id)/scripts",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: sessionCookie)
                    req.headers.add(name: "x-csrf-token", value: csrf)
                    req.headers.contentType = .json
                    req.body = ByteBuffer(string: "{\"filename\":\"test_existing.py\",\"content\":\"# new\\n\"}")
                },
                afterResponse: { res in
                    #expect(res.status == .conflict)
                }
            )

        }
    }

    @Test func postScriptReturns400ForInvalidFilename() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsCourseInstructor(
                username: "testinstructor_scripts", courseCode: "SCR101", on: app)
            let (csrf, sessionCookie) = try await csrfFields(for: "/login", cookie: cookie, on: app)
            try await insertSetup(id: "sc_post4", withEntries: [])
            let a = try await insertAssignment(testSetupID: "sc_post4", title: "PostBadName")
            let id = a.publicID

            try await app.asyncTest(
                .POST, "/instructor/\(id)/scripts",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: sessionCookie)
                    req.headers.add(name: "x-csrf-token", value: csrf)
                    req.headers.contentType = .json
                    req.body = ByteBuffer(string: "{\"filename\":\"../evil.sh\",\"content\":\"rm -rf /\\n\"}")
                },
                afterResponse: { res in
                    #expect(res.status == .badRequest)
                }
            )

        }
    }

    @Test func postScriptReturns403ForStudent() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsStudent("teststudent_scripts", on: app)
            try await insertSetup(id: "sc_post5", withEntries: [])
            let a = try await insertAssignment(testSetupID: "sc_post5", title: "PostStudent")
            let id = a.publicID

            try await app.asyncTest(
                .POST, "/instructor/\(id)/scripts",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: cookie)
                    req.headers.contentType = .json
                    req.body = ByteBuffer(string: "{\"filename\":\"test_x.py\",\"content\":\"pass\\n\"}")
                },
                afterResponse: { res in
                    #expect(res.status == .forbidden)
                }
            )

        }
    }

    // MARK: - DELETE /instructor/:assignmentID/scripts/:filename

    @Test func deleteScriptRemovesFileFromZip() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsCourseInstructor(
                username: "testinstructor_scripts", courseCode: "SCR101", on: app)
            let (csrf, sessionCookie) = try await csrfFields(for: "/login", cookie: cookie, on: app)
            let setup = try await insertSetup(
                id: "sc_del1",
                withEntries: [
                    ("test_del.py", "pass\n"),
                    ("support.py", "# helper\n"),
                ])
            let a = try await insertAssignment(testSetupID: "sc_del1", title: "DeleteTest")
            let id = a.publicID

            try await app.asyncTest(
                .DELETE, "/instructor/\(id)/scripts/test_del.py",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: sessionCookie)
                    req.headers.add(name: "x-csrf-token", value: csrf)
                },
                afterResponse: { res in
                    #expect(res.status == .noContent)
                }
            )

            let content = await readScriptFromZip(zipPath: setup.zipPath, filename: "test_del.py")
            #expect(content == nil, "Deleted file should no longer be in zip")

            let remaining = await readScriptFromZip(zipPath: setup.zipPath, filename: "support.py")
            #expect(remaining != nil, "Other files should remain in zip")

        }
    }

    @Test func deleteScriptRemovesManifestEntry() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsCourseInstructor(
                username: "testinstructor_scripts", courseCode: "SCR101", on: app)
            let (csrf, sessionCookie) = try await csrfFields(for: "/login", cookie: cookie, on: app)
            // Include a second file so the zip is not empty after the delete.
            try await insertSetup(
                id: "sc_del2",
                withEntries: [
                    ("test_rm.py", "pass\n"),
                    ("support.py", "# helper\n"),
                ])

            // Manually add a manifest entry for the script.
            let setup = try #require(try await APITestSetup.find("sc_del2", on: app.db))
            setup.manifest = """
                {"schemaVersion":1,"gradingMode":"browser","requiredFiles":[],"testSuites":[{"script":"test_rm.py","tier":"public","order":1,"dependsOn":[],"points":1}],"timeLimitSeconds":10,"makefile":null}
                """
            try await setup.save(on: app.db)

            let a = try await insertAssignment(testSetupID: "sc_del2", title: "DeleteManifest")
            let id = a.publicID

            try await app.asyncTest(
                .DELETE, "/instructor/\(id)/scripts/test_rm.py",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: sessionCookie)
                    req.headers.add(name: "x-csrf-token", value: csrf)
                },
                afterResponse: { res in
                    #expect(res.status == .noContent)
                }
            )

            let updated = try #require(try await APITestSetup.find("sc_del2", on: app.db))
            #expect(
                updated.manifest.contains("test_rm.py") == false,
                "Manifest should no longer contain deleted script, got: \(updated.manifest)")

        }
    }

    @Test func deleteScriptReturns409WhenDependentsExist() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsCourseInstructor(
                username: "testinstructor_scripts", courseCode: "SCR101", on: app)
            let (csrf, sessionCookie) = try await csrfFields(for: "/login", cookie: cookie, on: app)
            try await insertSetup(
                id: "sc_del3",
                withEntries: [
                    ("test_a.py", "pass\n"),
                    ("test_b.py", "pass\n"),
                ])

            // test_b depends on test_a.
            let setup = try #require(try await APITestSetup.find("sc_del3", on: app.db))
            setup.manifest = """
                {"schemaVersion":1,"gradingMode":"browser","requiredFiles":[],"testSuites":[
                  {"script":"test_a.py","tier":"public","order":1,"dependsOn":[],"points":1},
                  {"script":"test_b.py","tier":"public","order":2,"dependsOn":["test_a.py"],"points":1}
                ],"timeLimitSeconds":10,"makefile":null}
                """
            try await setup.save(on: app.db)

            let a = try await insertAssignment(testSetupID: "sc_del3", title: "DeleteConflict")
            let id = a.publicID

            try await app.asyncTest(
                .DELETE, "/instructor/\(id)/scripts/test_a.py",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: sessionCookie)
                    req.headers.add(name: "x-csrf-token", value: csrf)
                },
                afterResponse: { res in
                    #expect(res.status == .conflict)
                }
            )

        }
    }

    @Test func deleteScriptReturns404ForMissingFile() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsCourseInstructor(
                username: "testinstructor_scripts", courseCode: "SCR101", on: app)
            let (csrf, sessionCookie) = try await csrfFields(for: "/login", cookie: cookie, on: app)
            try await insertSetup(id: "sc_del4", withEntries: [("test_a.py", "pass\n")])
            let a = try await insertAssignment(testSetupID: "sc_del4", title: "DeleteMissing")
            let id = a.publicID

            try await app.asyncTest(
                .DELETE, "/instructor/\(id)/scripts/nonexistent.py",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: sessionCookie)
                    req.headers.add(name: "x-csrf-token", value: csrf)
                },
                afterResponse: { res in
                    #expect(res.status == .notFound)
                }
            )

        }
    }

    @Test func deleteScriptReturns403ForStudent() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsStudent("teststudent_scripts", on: app)
            try await insertSetup(id: "sc_del5", withEntries: [("test_a.py", "pass\n")])
            let a = try await insertAssignment(testSetupID: "sc_del5", title: "DeleteStudent")
            let id = a.publicID

            try await app.asyncTest(
                .DELETE, "/instructor/\(id)/scripts/test_a.py",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: cookie)
                },
                afterResponse: { res in
                    #expect(res.status == .forbidden)
                }
            )

        }
    }

    // MARK: - Browser-grading import check (#1271)
    //
    // These fixtures are `gradingMode: "browser"`, so a Python script that
    // imports outside the vendored `chickadee-python` env is rejected here
    // rather than failing with an ImportError for the first student who submits.
    // The check reads the real vendored kernel's inventory, so it is skipped
    // whole when those bytes are absent from the checkout.

    private func requireKernelInventory(_ language: AssignmentLanguage = .python) throws {
        guard app.kernelEnvironments?[language] != nil else {
            throw IssueRecorded(
                "vendored \(KernelEnvironment.environmentName(for: language)) inventory not present")
        }
    }

    @Test func postScriptRejectsAnImportTheGradingKernelLacks() async throws {
        try await withApp(app) { _ in
            try requireKernelInventory()
            let cookie = try await loginAsCourseInstructor(
                username: "testinstructor_scripts", courseCode: "SCR101", on: app)
            let (csrf, sessionCookie) = try await csrfFields(for: "/login", cookie: cookie, on: app)
            let setup = try await insertSetup(id: "sc_imp1", withEntries: [])
            let a = try await insertAssignment(testSetupID: "sc_imp1", title: "ImportReject")

            try await app.asyncTest(
                .POST, "/instructor/\(a.publicID)/scripts",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: sessionCookie)
                    req.headers.add(name: "x-csrf-token", value: csrf)
                    req.headers.contentType = .json
                    req.body = ByteBuffer(
                        string: """
                            {"filename":"test_stats.py","content":"import seaborn\\nprint(1)\\n",\
                            "tier":"public","points":1}
                            """)
                },
                afterResponse: { res in
                    #expect(res.status == .badRequest)
                    #expect(res.body.string.contains("seaborn"))
                }
            )

            await #expect(
                readScriptFromZip(zipPath: setup.zipPath, filename: "test_stats.py") == nil,
                "a rejected script must not reach the zip")
        }
    }

    @Test func postScriptAcceptsWhatTheGradingKernelProvides() async throws {
        try await withApp(app) { _ in
            try requireKernelInventory()
            let cookie = try await loginAsCourseInstructor(
                username: "testinstructor_scripts", courseCode: "SCR101", on: app)
            let (csrf, sessionCookie) = try await csrfFields(for: "/login", cookie: cookie, on: app)
            let setup = try await insertSetup(id: "sc_imp2", withEntries: [])
            let a = try await insertAssignment(testSetupID: "sc_imp2", title: "ImportAccept")

            try await app.asyncTest(
                .POST, "/instructor/\(a.publicID)/scripts",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: sessionCookie)
                    req.headers.add(name: "x-csrf-token", value: csrf)
                    req.headers.contentType = .json
                    req.body = ByteBuffer(
                        string: """
                            {"filename":"test_ok.py",\
                            "content":"import numpy\\nimport math\\nfrom test_runtime import passed\\n",\
                            "tier":"public","points":1}
                            """)
                },
                afterResponse: { res in
                    #expect(res.status == .created, "body: \(res.body.string.prefix(300))")
                }
            )

            await #expect(readScriptFromZip(zipPath: setup.zipPath, filename: "test_ok.py") != nil)
        }
    }

    /// The likeliest false positive: a test importing the support file that sits
    /// beside it in the same setup.
    @Test func postScriptAcceptsAnImportOfABundledSupportFile() async throws {
        try await withApp(app) { _ in
            try requireKernelInventory()
            let cookie = try await loginAsCourseInstructor(
                username: "testinstructor_scripts", courseCode: "SCR101", on: app)
            let (csrf, sessionCookie) = try await csrfFields(for: "/login", cookie: cookie, on: app)
            let setup = try await insertSetup(
                id: "sc_imp3", withEntries: [("genome_gen.py", "def make():\n    return 1\n")])
            let a = try await insertAssignment(testSetupID: "sc_imp3", title: "ImportLocal")

            try await app.asyncTest(
                .POST, "/instructor/\(a.publicID)/scripts",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: sessionCookie)
                    req.headers.add(name: "x-csrf-token", value: csrf)
                    req.headers.contentType = .json
                    req.body = ByteBuffer(
                        string: """
                            {"filename":"test_local.py",\
                            "content":"from genome_gen import make\\nprint(make())\\n",\
                            "tier":"public","points":1}
                            """)
                },
                afterResponse: { res in
                    #expect(res.status == .created, "body: \(res.body.string.prefix(300))")
                }
            )

            await #expect(readScriptFromZip(zipPath: setup.zipPath, filename: "test_local.py") != nil)
        }
    }

    // MARK: - The R half of the same check
    //
    // R had the sharper version of this problem: until v0.5.19 the grading
    // environment was bare `xeus-r`, so ANY tidyverse call failed at grade time.

    @Test func postScriptRejectsAnRLibraryTheGradingKernelLacks() async throws {
        try await withApp(app) { _ in
            try requireKernelInventory(.r)
            let cookie = try await loginAsCourseInstructor(
                username: "testinstructor_scripts", courseCode: "SCR101", on: app)
            let (csrf, sessionCookie) = try await csrfFields(for: "/login", cookie: cookie, on: app)
            let setup = try await insertSetup(id: "sc_rimp1", withEntries: [])
            let a = try await insertAssignment(testSetupID: "sc_rimp1", title: "RImportReject")

            try await app.asyncTest(
                .POST, "/instructor/\(a.publicID)/scripts",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: sessionCookie)
                    req.headers.add(name: "x-csrf-token", value: csrf)
                    req.headers.contentType = .json
                    req.body = ByteBuffer(
                        string: """
                            {"filename":"publictest_plot.R",\
                            "content":"library(ggplot2)\\nprint(1)\\n",\
                            "tier":"public","points":1}
                            """)
                },
                afterResponse: { res in
                    #expect(res.status == .badRequest)
                    #expect(res.body.string.contains("ggplot2"))
                }
            )

            await #expect(
                readScriptFromZip(zipPath: setup.zipPath, filename: "publictest_plot.R") == nil,
                "a rejected script must not reach the zip")
        }
    }

    @Test func postScriptAcceptsRLibrariesTheGradingKernelProvides() async throws {
        try await withApp(app) { _ in
            try requireKernelInventory(.r)
            let cookie = try await loginAsCourseInstructor(
                username: "testinstructor_scripts", courseCode: "SCR101", on: app)
            let (csrf, sessionCookie) = try await csrfFields(for: "/login", cookie: cookie, on: app)
            let setup = try await insertSetup(id: "sc_rimp2", withEntries: [])
            let a = try await insertAssignment(testSetupID: "sc_rimp2", title: "RImportAccept")

            try await app.asyncTest(
                .POST, "/instructor/\(a.publicID)/scripts",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: sessionCookie)
                    req.headers.add(name: "x-csrf-token", value: csrf)
                    req.headers.contentType = .json
                    req.body = ByteBuffer(
                        string: """
                            {"filename":"publictest_ok.R",\
                            "content":"library(dplyr)\\nlibrary(stats)\\nx <- tibble::tibble(a = 1)\\n",\
                            "tier":"public","points":1}
                            """)
                },
                afterResponse: { res in
                    #expect(res.status == .created, "body: \(res.body.string.prefix(300))")
                }
            )

            await #expect(readScriptFromZip(zipPath: setup.zipPath, filename: "publictest_ok.R") != nil)
        }
    }

    // MARK: - POST /scripts: what the server decides

    private struct CreatedScriptReply: Decodable {
        let filename: String
        let tier: String
        let points: Int
        let isTest: Bool
    }

    /// Posts `body` to the create-script route of a new assignment on a new
    /// setup, and returns the reply and the setup as saved after the post.
    private func postNewScript(
        setupID: String, body: CreateScriptBody, manifest: String? = nil
    ) async throws -> (CreatedScriptReply, APITestSetup) {
        let cookie = try await loginAsCourseInstructor(
            username: "testinstructor_scripts", courseCode: "SCR101", on: app)
        let (csrf, sessionCookie) = try await csrfFields(for: "/login", cookie: cookie, on: app)
        let setup = try await insertSetup(id: setupID, withEntries: [])
        if let manifest {
            setup.manifest = manifest
            try await setup.save(on: app.db)
        }
        let a = try await insertAssignment(testSetupID: setupID, title: "Create \(setupID)")

        var reply: CreatedScriptReply?
        try await app.asyncTest(
            .POST, "/instructor/\(a.publicID)/scripts",
            beforeRequest: { req in
                req.headers.add(name: .cookie, value: sessionCookie)
                req.headers.add(name: "x-csrf-token", value: csrf)
                try req.content.encode(body, as: .json)
            },
            afterResponse: { res in
                #expect(res.status == .created, "body: \(res.body.string.prefix(300))")
                reply = try? res.content.decode(CreatedScriptReply.self)
            }
        )
        let saved = try #require(try await APITestSetup.find(setupID, on: app.db))
        return (try #require(reply), saved)
    }

    /// A new Python test gets the assignment-scope variables before it is
    /// written, so the zip holds the text that the runner reads.
    @Test func postScriptPrependsTheAssignmentVariables() async throws {
        try await withApp(app) { _ in
            let manifest = """
                {"schemaVersion":1,"gradingMode":"browser","requiredFiles":[],"testSuites":[],\
                "timeLimitSeconds":10,"makefile":null,\
                "globalVariables":[{"name":"answer","value":"ck_b129_marker"}]}
                """
            let body = CreateScriptBody(
                filename: "test_vars.py", content: "print(answer)\n", tier: "public", points: 1, isTest: nil)
            let (_, setup) = try await postNewScript(setupID: "sc_vars1", body: body, manifest: manifest)

            let content = try #require(await readScriptFromZip(zipPath: setup.zipPath, filename: "test_vars.py"))
            #expect(content.contains("answer = "), "got: \(content)")
            #expect(content.contains("ck_b129_marker"), "got: \(content)")
            #expect(content.hasSuffix("print(answer)\n"), "got: \(content)")
        }
    }

    /// A caller that sends `isTest` decides, whatever the name says.
    @Test(arguments: [
        ("data.csv", true),
        ("publictest_area.py", false),
    ])
    func postScriptKeepsAnExplicitIsTest(filename: String, isTest: Bool) async throws {
        try await withApp(app) { _ in
            let setupID = "sc_ist_" + filename.replacingOccurrences(of: ".", with: "_")
            let body = CreateScriptBody(filename: filename, content: "x\n", tier: nil, points: nil, isTest: isTest)
            let (reply, setup) = try await postNewScript(setupID: setupID, body: body)

            #expect(reply.isTest == isTest)
            #expect(reply.tier == (isTest ? "public" : "support"))
            let suite = try #require(setup.decodedManifest()).testSuites.map(\.script)
            #expect(suite.contains(filename) == isTest)
        }
    }

    /// A caller that names a tier decides too: the server does not classify a
    /// data file that the caller filed as a secret test.
    @Test func postScriptWithATierIsNotClassifiedByItsName() async throws {
        try await withApp(app) { _ in
            let body = CreateScriptBody(filename: "data.csv", content: "x\n", tier: "secret", points: 3, isTest: nil)
            let (reply, setup) = try await postNewScript(setupID: "sc_tier1", body: body)

            #expect(reply.filename == "data.csv")
            #expect(reply.isTest)
            #expect(reply.tier == "secret")
            let manifest = try #require(setup.decodedManifest())
            let entry = try #require(manifest.testSuites.first)
            #expect(entry.script == "data.csv")
            #expect(entry.tier == .secret)
            #expect(entry.points == 3)
        }
    }

    /// A file without an extension is classified by its first line, so the
    /// classifier must get the content.
    @Test func postScriptClassifiesAFileWithoutAnExtensionByItsShebang() async throws {
        try await withApp(app) { _ in
            let body = CreateScriptBody(
                filename: "run_checks", content: "#!/bin/sh\nexit 0\n", tier: nil, points: nil, isTest: nil)
            let (reply, setup) = try await postNewScript(setupID: "sc_sheb1", body: body)

            #expect(reply.isTest)
            #expect(reply.tier == "public")
            let suite = try #require(setup.decodedManifest()).testSuites.map(\.script)
            #expect(suite == ["run_checks"])
        }
    }

    /// No points means 1, and a negative value becomes 0, in the reply and in
    /// the manifest entry.
    @Test(arguments: [
        (Int?.none, 1),
        (Int?.some(-3), 0),
        (Int?.some(0), 0),
        (Int?.some(4), 4),
    ])
    func postScriptPointsDefaultToOneAndClampAtZero(sent: Int?, expected: Int) async throws {
        try await withApp(app) { _ in
            let setupID = "sc_pts_" + (sent.map { String($0).replacingOccurrences(of: "-", with: "m") } ?? "nil")
            let body = CreateScriptBody(
                filename: "test_pts.py", content: "pass\n", tier: "release", points: sent, isTest: nil)
            let (reply, setup) = try await postNewScript(setupID: setupID, body: body)

            #expect(reply.points == expected)
            let manifest = try #require(setup.decodedManifest())
            let entry = try #require(manifest.testSuites.first)
            #expect(entry.points == expected)
            #expect(entry.tier == .release)
        }
    }

    /// An empty filename is refused before anything is written.
    @Test func postScriptReturns400ForAnEmptyFilename() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsCourseInstructor(
                username: "testinstructor_scripts", courseCode: "SCR101", on: app)
            let (csrf, sessionCookie) = try await csrfFields(for: "/login", cookie: cookie, on: app)
            let setup = try await insertSetup(id: "sc_empty1", withEntries: [])
            let a = try await insertAssignment(testSetupID: "sc_empty1", title: "PostEmptyName")
            let entriesBefore = await listZipEntries(zipPath: setup.zipPath)

            try await app.asyncTest(
                .POST, "/instructor/\(a.publicID)/scripts",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: sessionCookie)
                    req.headers.add(name: "x-csrf-token", value: csrf)
                    try req.content.encode(["filename": "", "content": "pass\n"], as: .json)
                },
                afterResponse: { res in
                    #expect(res.status == .badRequest)
                }
            )
            #expect(await listZipEntries(zipPath: setup.zipPath) == entriesBefore)
        }
    }

    /// The import check reads the text that is written. A stale variables
    /// block in the posted text is dropped before the write, so an import
    /// inside that block does not refuse the script.
    @Test func postScriptChecksTheImportsOfTheTextThatIsWritten() async throws {
        try await withApp(app) { _ in
            try requireKernelInventory()
            let banner = TestScriptVariablePrepender.rawScriptBannerComment(language: .python)
            let body = CreateScriptBody(
                filename: "test_stale.py", content: "\(banner)\nimport seaborn\n\nprint(1)\n",
                tier: "public", points: 1, isTest: nil)
            let (_, setup) = try await postNewScript(setupID: "sc_stale1", body: body)

            let content = try #require(await readScriptFromZip(zipPath: setup.zipPath, filename: "test_stale.py"))
            #expect(!content.contains("seaborn"), "got: \(content)")
            #expect(content.contains("print(1)"), "got: \(content)")
        }
    }

    // MARK: - DELETE /scripts: the refusal text

    /// The refusal names each script that depends on the file, so the author
    /// knows what to change first.
    @Test func deleteScriptConflictNamesTheDependents() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsCourseInstructor(
                username: "testinstructor_scripts", courseCode: "SCR101", on: app)
            let (csrf, sessionCookie) = try await csrfFields(for: "/login", cookie: cookie, on: app)
            let setup = try await insertSetup(
                id: "sc_del6",
                withEntries: [
                    ("test_a.py", "pass\n"),
                    ("test_b.py", "pass\n"),
                    ("test_c.py", "pass\n"),
                ])
            setup.manifest = """
                {"schemaVersion":1,"gradingMode":"browser","requiredFiles":[],"testSuites":[
                  {"script":"test_a.py","tier":"public","order":1,"dependsOn":[],"points":1},
                  {"script":"test_b.py","tier":"public","order":2,"dependsOn":["test_a.py"],"points":1},
                  {"script":"test_c.py","tier":"public","order":3,"dependsOn":["test_a.py"],"points":1}
                ],"timeLimitSeconds":10,"makefile":null}
                """
            try await setup.save(on: app.db)
            let a = try await insertAssignment(testSetupID: "sc_del6", title: "DeleteNamesDependents")

            try await app.asyncTest(
                .DELETE, "/instructor/\(a.publicID)/scripts/test_a.py",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: sessionCookie)
                    req.headers.add(name: "x-csrf-token", value: csrf)
                },
                afterResponse: { res in
                    #expect(res.status == .conflict)
                    #expect(res.body.string.contains("test_b.py"), "got: \(res.body.string)")
                    #expect(res.body.string.contains("test_c.py"), "got: \(res.body.string)")
                }
            )
            #expect(await readScriptFromZip(zipPath: setup.zipPath, filename: "test_a.py") == "pass\n")
        }
    }
}
