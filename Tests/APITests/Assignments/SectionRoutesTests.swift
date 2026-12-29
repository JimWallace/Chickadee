// Tests/APITests/Assignments/SectionRoutesTests.swift
//
// Integration tests for AssignmentRoutes+Sections:
//   POST /instructor/sections                      — create section
//   POST /instructor/sections/reorder              — reorder sections
//   POST /instructor/sections/:sectionID/rename    — rename / reconfigure section
//   POST /instructor/sections/:sectionID/delete    — delete section
//   POST /instructor/:assignmentID/section         — move assignment to section

import Core
import Fluent
import Foundation
import Testing
import VaporTesting

@testable import APIServer

@Suite(.serialized) final class SectionRoutesTests {

    let app: Application

    init() async throws {
        self.app = try await makeTestApp(prefix: "chickadee-sect")
    }

    // MARK: - Helpers

    /// Creates a section in the given course.
    @discardableResult
    private func makeSection(
        name: String,
        order: Int = 1, courseID: UUID
    ) async throws -> APICourseSection {
        let section = APICourseSection(
            name: name, sortOrder: order, courseID: courseID)
        try await section.save(on: app.db)
        return section
    }

    /// Creates a test setup + assignment in the given course.
    @discardableResult
    private func makeAssignment(
        setupID: String, title: String,
        courseID: UUID
    ) async throws -> APIAssignment {
        let manifest = """
            {"schemaVersion":1,"requiredFiles":[],"testSuites":[{"tier":"public","script":"test.sh"}],"timeLimitSeconds":10,"makefile":null,"gradingMode":"worker"}
            """
        let setup = APITestSetup(
            id: setupID, manifest: manifest,
            zipPath: app.testSetupsDirectory + "\(setupID).zip", courseID: courseID)
        try await setup.save(on: app.db)
        let assignment = APIAssignment(
            testSetupID: setupID, title: title,
            dueAt: nil, visibility: .open, courseID: courseID)
        try await assignment.save(on: app.db)
        return assignment
    }

    // MARK: - POST /instructor/sections — create

    @Test func createSection_instructorCanCreateSection() async throws {
        try await withApp(app) { _ in
            let course = try await makeTestCourse(on: app, code: "SECT_CREATE1", mode: .auto)
            let courseID = try course.requireID()
            let cookie = try await loginUser(
                username: "sect_instructor1", password: "pw",
                role: "instructor", on: app)
            try await promoteToInstructor("sect_instructor1", on: app)
            let (token, newCookie) = try await csrfFields(for: "/instructor", cookie: cookie, on: app)

            try await app.asyncTest(
                .POST, "/instructor/sections",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: newCookie)
                    try req.content.encode(
                        ["name": "Labs", "_csrf": token],
                        as: .urlEncodedForm
                    )
                },
                afterResponse: { res in
                    #expect(res.status == .seeOther)
                })

            let sections = try await APICourseSection.query(on: app.db)
                .filter(\.$courseID == courseID)
                .all()
            #expect(sections.count == 1)
            #expect(sections[0].name == "Labs")
            #expect(sections[0].sortOrder == 1)

        }
    }

    @Test func createSection_secondSectionGetsHigherSortOrder() async throws {
        try await withApp(app) { _ in
            let course = try await makeTestCourse(on: app, code: "SECT_CREATE2", mode: .auto)
            let courseID = try course.requireID()
            try await makeSection(name: "Existing", order: 1, courseID: courseID)

            let cookie = try await loginUser(
                username: "sect_instructor2", password: "pw",
                role: "instructor", on: app)
            try await promoteToInstructor("sect_instructor2", on: app)
            let (token, newCookie) = try await csrfFields(for: "/instructor", cookie: cookie, on: app)

            try await app.asyncTest(
                .POST, "/instructor/sections",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: newCookie)
                    try req.content.encode(
                        ["name": "Exams", "_csrf": token],
                        as: .urlEncodedForm
                    )
                },
                afterResponse: { res in
                    #expect(res.status == .seeOther)
                })

            let exams = try await APICourseSection.query(on: app.db)
                .filter(\.$courseID == courseID)
                .filter(\.$name == "Exams")
                .first()
            #expect(exams?.sortOrder == 2)

        }
    }

    @Test func createSection_emptyNameRejected() async throws {
        try await withApp(app) { _ in
            try await makeTestCourse(on: app, code: "SECT_EMPTY", mode: .auto)
            let cookie = try await loginUser(
                username: "sect_instructor3", password: "pw",
                role: "instructor", on: app)
            try await promoteToInstructor("sect_instructor3", on: app)
            let (token, newCookie) = try await csrfFields(for: "/instructor", cookie: cookie, on: app)

            try await app.asyncTest(
                .POST, "/instructor/sections",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: newCookie)
                    try req.content.encode(
                        ["name": "   ", "_csrf": token],
                        as: .urlEncodedForm
                    )
                },
                afterResponse: { res in
                    #expect(res.status == .badRequest)
                })

        }
    }

    @Test func createSection_studentForbidden() async throws {
        try await withApp(app) { _ in
            try await makeTestCourse(on: app, code: "SECT_STUDENT1", mode: .auto)
            let cookie = try await loginUser(
                username: "sect_student1", password: "pw",
                role: "student", on: app)
            let (token, newCookie) = try await csrfFields(for: "/login", cookie: cookie, on: app)

            try await app.asyncTest(
                .POST, "/instructor/sections",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: newCookie)
                    try req.content.encode(
                        ["name": "Labs", "_csrf": token],
                        as: .urlEncodedForm
                    )
                },
                afterResponse: { res in
                    // Redirected to login (role middleware) or 403.
                    #expect(res.status == .seeOther || res.status == .forbidden)
                })

        }
    }

    // MARK: - POST /instructor/sections/reorder

    @Test func reorderSections_updatesOrder() async throws {
        try await withApp(app) { _ in
            let course = try await makeTestCourse(on: app, code: "SECT_REORDER1", mode: .auto)
            let courseID = try course.requireID()
            let s1 = try await makeSection(name: "A", order: 1, courseID: courseID)
            let s2 = try await makeSection(name: "B", order: 2, courseID: courseID)
            let s3 = try await makeSection(name: "C", order: 3, courseID: courseID)
            let id1 = try s1.requireID().uuidString
            let id2 = try s2.requireID().uuidString
            let id3 = try s3.requireID().uuidString

            let cookie = try await loginUser(
                username: "sect_instructor_ro", password: "pw",
                role: "instructor", on: app)
            try await promoteToInstructor("sect_instructor_ro", on: app)
            let (token, newCookie) = try await csrfFields(for: "/instructor", cookie: cookie, on: app)

            // Reverse the order: C, B, A
            struct ReorderBody: Content { var sectionIDs: [String] }
            try await app.asyncTest(
                .POST, "/instructor/sections/reorder",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: newCookie)
                    req.headers.add(name: "x-csrf-token", value: token)
                    req.headers.contentType = .json
                    try req.content.encode(ReorderBody(sectionIDs: [id3, id2, id1]))
                },
                afterResponse: { res in
                    #expect(res.status == .ok)
                })

            let updated = try await APICourseSection.query(on: app.db)
                .filter(\.$courseID == courseID)
                .sort(\.$sortOrder)
                .all()
            #expect(updated.map { $0.name } == ["C", "B", "A"])

        }
    }

    @Test func reorderSections_invalidUUIDRejected() async throws {
        try await withApp(app) { _ in
            try await makeTestCourse(on: app, code: "SECT_REORDER2", mode: .auto)
            let cookie = try await loginUser(
                username: "sect_instructor_ri", password: "pw",
                role: "instructor", on: app)
            try await promoteToInstructor("sect_instructor_ri", on: app)
            let (token, newCookie) = try await csrfFields(for: "/instructor", cookie: cookie, on: app)

            struct ReorderBody: Content { var sectionIDs: [String] }
            try await app.asyncTest(
                .POST, "/instructor/sections/reorder",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: newCookie)
                    req.headers.add(name: "x-csrf-token", value: token)
                    req.headers.contentType = .json
                    try req.content.encode(ReorderBody(sectionIDs: ["not-a-uuid"]))
                },
                afterResponse: { res in
                    #expect(res.status == .badRequest)
                })

        }
    }

    // MARK: - POST /instructor/sections/:sectionID/rename

    @Test func renameSection_updatesNameAndMode() async throws {
        try await withApp(app) { _ in
            let course = try await makeTestCourse(on: app, code: "SECT_RENAME1", mode: .auto)
            let courseID = try course.requireID()
            let section = try await makeSection(
                name: "OldName",
                order: 1, courseID: courseID)
            let sectionID = try section.requireID().uuidString

            let cookie = try await loginUser(
                username: "sect_instructor_rn", password: "pw",
                role: "instructor", on: app)
            try await promoteToInstructor("sect_instructor_rn", on: app)
            let (token, newCookie) = try await csrfFields(for: "/instructor", cookie: cookie, on: app)

            try await app.asyncTest(
                .POST, "/instructor/sections/\(sectionID)/rename",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: newCookie)
                    try req.content.encode(
                        ["name": "NewName", "_csrf": token],
                        as: .urlEncodedForm
                    )
                },
                afterResponse: { res in
                    #expect(res.status == .seeOther)
                })

            let updated = try await APICourseSection.find(section.id, on: app.db)
            #expect(updated?.name == "NewName")

        }
    }

    @Test func renameSection_emptyNameRejected() async throws {
        try await withApp(app) { _ in
            let course = try await makeTestCourse(on: app, code: "SECT_RENAME2", mode: .auto)
            let courseID = try course.requireID()
            let section = try await makeSection(name: "Good", order: 1, courseID: courseID)
            let sectionID = try section.requireID().uuidString

            let cookie = try await loginUser(
                username: "sect_instructor_rne", password: "pw",
                role: "instructor", on: app)
            try await promoteToInstructor("sect_instructor_rne", on: app)
            let (token, newCookie) = try await csrfFields(for: "/instructor", cookie: cookie, on: app)

            try await app.asyncTest(
                .POST, "/instructor/sections/\(sectionID)/rename",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: newCookie)
                    try req.content.encode(
                        ["name": "", "_csrf": token],
                        as: .urlEncodedForm
                    )
                },
                afterResponse: { res in
                    #expect(res.status == .badRequest)
                })

        }
    }

    @Test func renameSection_notFoundForUnknownID() async throws {
        try await withApp(app) { _ in
            try await makeTestCourse(on: app, code: "SECT_RENAME3", mode: .auto)
            let cookie = try await loginUser(
                username: "sect_instructor_rnf", password: "pw",
                role: "instructor", on: app)
            try await promoteToInstructor("sect_instructor_rnf", on: app)
            let (token, newCookie) = try await csrfFields(for: "/instructor", cookie: cookie, on: app)

            let randomID = UUID().uuidString
            try await app.asyncTest(
                .POST, "/instructor/sections/\(randomID)/rename",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: newCookie)
                    try req.content.encode(
                        ["name": "Anything", "_csrf": token],
                        as: .urlEncodedForm
                    )
                },
                afterResponse: { res in
                    #expect(res.status == .notFound)
                })

        }
    }

    // MARK: - POST /instructor/sections/:sectionID/delete

    @Test func deleteSection_removesSection() async throws {
        try await withApp(app) { _ in
            let course = try await makeTestCourse(on: app, code: "SECT_DEL1", mode: .auto)
            let courseID = try course.requireID()
            let section = try await makeSection(name: "ToDelete", order: 1, courseID: courseID)
            let sectionID = try section.requireID()

            let cookie = try await loginUser(
                username: "sect_instructor_del", password: "pw",
                role: "instructor", on: app)
            try await promoteToInstructor("sect_instructor_del", on: app)
            let (token, newCookie) = try await csrfFields(for: "/instructor", cookie: cookie, on: app)

            try await app.asyncTest(
                .POST, "/instructor/sections/\(sectionID.uuidString)/delete",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: newCookie)
                    try req.content.encode(["_csrf": token], as: .urlEncodedForm)
                },
                afterResponse: { res in
                    #expect(res.status == .seeOther)
                })

            let deleted = try await APICourseSection.find(sectionID, on: app.db)
            #expect(deleted == nil)

        }
    }

    @Test func deleteSection_assignmentsBecomesUngrouped() async throws {
        try await withApp(app) { _ in
            let course = try await makeTestCourse(on: app, code: "SECT_DEL2", mode: .auto)
            let courseID = try course.requireID()
            let section = try await makeSection(name: "Doomed", order: 1, courseID: courseID)
            let sectionID = try section.requireID()

            // Create an assignment in that section.
            let assignment = try await makeAssignment(
                setupID: "del_setup1",
                title: "Assigned", courseID: courseID)
            assignment.sectionID = sectionID
            try await assignment.save(on: app.db)

            let cookie = try await loginUser(
                username: "sect_instructor_del2", password: "pw",
                role: "instructor", on: app)
            try await promoteToInstructor("sect_instructor_del2", on: app)
            let (token, newCookie) = try await csrfFields(for: "/instructor", cookie: cookie, on: app)

            try await app.asyncTest(
                .POST, "/instructor/sections/\(sectionID.uuidString)/delete",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: newCookie)
                    try req.content.encode(["_csrf": token], as: .urlEncodedForm)
                },
                afterResponse: { res in
                    #expect(res.status == .seeOther)
                })

            // The assignment should still exist but be ungrouped.
            let updated = try await APIAssignment.find(assignment.id, on: app.db)
            #expect(updated != nil)
            #expect(updated?.sectionID == nil)

        }
    }

    // MARK: - POST /instructor/:assignmentID/section

    @Test func moveToSection_setsSection() async throws {
        try await withApp(app) { _ in
            let course = try await makeTestCourse(on: app, code: "SECT_MOVE1", mode: .auto)
            let courseID = try course.requireID()
            let section = try await makeSection(name: "Target", order: 1, courseID: courseID)
            let sectionID = try section.requireID()
            let assignment = try await makeAssignment(
                setupID: "move_setup1",
                title: "Moveable", courseID: courseID)
            let publicID = assignment.publicID

            let cookie = try await loginUser(
                username: "sect_instructor_mv", password: "pw",
                role: "instructor", on: app)
            try await promoteToInstructor("sect_instructor_mv", on: app)
            let (token, newCookie) = try await csrfFields(for: "/instructor", cookie: cookie, on: app)

            struct MoveBody: Content { var sectionID: String }
            try await app.asyncTest(
                .POST, "/instructor/\(publicID)/section",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: newCookie)
                    req.headers.add(name: "x-csrf-token", value: token)
                    req.headers.contentType = .json
                    try req.content.encode(MoveBody(sectionID: sectionID.uuidString))
                },
                afterResponse: { res in
                    #expect(res.status == .ok)
                })

            let updated = try await APIAssignment.find(assignment.id, on: app.db)
            #expect(updated?.sectionID == sectionID)

        }
    }

    @Test func moveToSection_emptyIDClearsSection() async throws {
        try await withApp(app) { _ in
            let course = try await makeTestCourse(on: app, code: "SECT_MOVE2", mode: .auto)
            let courseID = try course.requireID()
            let section = try await makeSection(name: "ASection", order: 1, courseID: courseID)
            let sectionID = try section.requireID()
            let assignment = try await makeAssignment(
                setupID: "move_setup2",
                title: "Moveable2", courseID: courseID)
            assignment.sectionID = sectionID
            try await assignment.save(on: app.db)
            let publicID = assignment.publicID

            let cookie = try await loginUser(
                username: "sect_instructor_mv2", password: "pw",
                role: "instructor", on: app)
            try await promoteToInstructor("sect_instructor_mv2", on: app)
            let (token, newCookie) = try await csrfFields(for: "/instructor", cookie: cookie, on: app)

            struct MoveBody: Content { var sectionID: String }
            try await app.asyncTest(
                .POST, "/instructor/\(publicID)/section",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: newCookie)
                    req.headers.add(name: "x-csrf-token", value: token)
                    req.headers.contentType = .json
                    try req.content.encode(MoveBody(sectionID: ""))
                },
                afterResponse: { res in
                    #expect(res.status == .ok)
                })

            let updated = try await APIAssignment.find(assignment.id, on: app.db)
            #expect(updated?.sectionID == nil)

        }
    }

    /// A section ID that is not a UUID is refused with a 400, and the
    /// assignment stays in its section. A section of another course is
    /// read as no section: the assignment does not move into it, and it
    /// becomes ungrouped.
    @Test func moveToSection_refusesAMalformedIDAndIgnoresAnotherCoursesSection() async throws {
        try await withApp(app) { _ in
            let course = try await makeTestCourse(on: app, code: "SECT_MOVE4", mode: .auto)
            let courseID = try course.requireID()
            let home = try await makeSection(name: "Home", order: 1, courseID: courseID)
            let homeID = try home.requireID()
            let other = try await makeTestCourse(on: app, code: "SECT_OTHER4", mode: .closed)
            let foreign = try await makeSection(name: "Foreign", order: 1, courseID: try other.requireID())
            let foreignID = try foreign.requireID()
            let assignment = try await makeAssignment(
                setupID: "move_setup4", title: "Moveable4", courseID: courseID)
            assignment.sectionID = homeID
            try await assignment.save(on: app.db)
            let publicID = assignment.publicID

            let cookie = try await loginUser(
                username: "sect_instructor_mv4", password: "pw",
                role: "instructor", on: app)
            try await promoteToInstructor("sect_instructor_mv4", on: app)
            let (token, newCookie) = try await csrfFields(for: "/instructor", cookie: cookie, on: app)

            struct MoveBody: Content { var sectionID: String }
            try await app.asyncTest(
                .POST, "/instructor/\(publicID)/section",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: newCookie)
                    req.headers.add(name: "x-csrf-token", value: token)
                    req.headers.contentType = .json
                    try req.content.encode(MoveBody(sectionID: "not-a-uuid"))
                },
                afterResponse: { res in
                    #expect(res.status == .badRequest)
                })
            let unmoved = try await APIAssignment.find(assignment.id, on: app.db)
            #expect(unmoved?.sectionID == homeID)

            try await app.asyncTest(
                .POST, "/instructor/\(publicID)/section",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: newCookie)
                    req.headers.add(name: "x-csrf-token", value: token)
                    req.headers.contentType = .json
                    try req.content.encode(MoveBody(sectionID: foreignID.uuidString))
                },
                afterResponse: { res in
                    #expect(res.status == .ok)
                })
            let updated = try #require(try await APIAssignment.find(assignment.id, on: app.db))
            #expect(updated.sectionID == nil)
        }
    }

    /// A move into a section keeps the assignment's worker grading and its
    /// type (docs/assignment-types.md, phase 3).
    @Test func moveToSection_keepsGradingAndType() async throws {
        try await withApp(app) { _ in
            let course = try await makeTestCourse(on: app, code: "SECT_MOVE3", mode: .auto)
            let courseID = try course.requireID()
            let section = try await makeSection(
                name: "BrowserSection",
                order: 1, courseID: courseID)
            let sectionID = try section.requireID()

            let manifest = """
                {"schemaVersion":1,"requiredFiles":[],"testSuites":[{"tier":"public","script":"test.sh"}],"timeLimitSeconds":10,"makefile":null,"gradingMode":"worker"}
                """
            let setupID = "move_setup3"
            let setup = APITestSetup(
                id: setupID, manifest: manifest,
                zipPath: app.testSetupsDirectory + "\(setupID).zip", courseID: courseID)
            try await setup.save(on: app.db)
            let assignment = APIAssignment(
                testSetupID: setupID, title: "GradeModeTest",
                dueAt: nil, visibility: .open, courseID: courseID)
            assignment.assignmentType = .assignment
            try await assignment.save(on: app.db)
            let publicID = assignment.publicID

            let cookie = try await loginUser(
                username: "sect_instructor_mv3", password: "pw",
                role: "instructor", on: app)
            try await promoteToInstructor("sect_instructor_mv3", on: app)
            let (token, newCookie) = try await csrfFields(for: "/instructor", cookie: cookie, on: app)

            struct MoveBody: Content { var sectionID: String }
            try await app.asyncTest(
                .POST, "/instructor/\(publicID)/section",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: newCookie)
                    req.headers.add(name: "x-csrf-token", value: token)
                    req.headers.contentType = .json
                    try req.content.encode(MoveBody(sectionID: sectionID.uuidString))
                },
                afterResponse: { res in
                    #expect(res.status == .ok)
                })

            let updatedSetup = try await APITestSetup.find(setup.id, on: app.db)
            let manifestData = Data((updatedSetup?.manifest ?? "").utf8)
            let dict = try JSONSerialization.jsonObject(with: manifestData) as? [String: Any]
            #expect(dict?["gradingMode"] as? String == "worker")
            let moved = try #require(try await APIAssignment.find(assignment.id, on: app.db))
            #expect(moved.assignmentType == .assignment)
            #expect(moved.sectionID == sectionID)
        }
    }
}
