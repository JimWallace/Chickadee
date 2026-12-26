// Tests/APITests/Courses/CourseTermLookupTests.swift
//
// Slice 3 of docs/course-terms.md: course codes are unique per term, so a
// code alone can name more than one active course. These tests pin the
// index, the per-term duplicate check, the URL key, and how a bare code, a
// keyed URL and an MCP `courseCode` each resolve to one offering.

import Core
import Fluent
import Foundation
import Testing
import VaporTesting

@testable import APIServer

@Suite(.serialized, .timeLimit(.minutes(5))) final class CourseTermLookupTests {

    let app: Application

    init() async throws {
        self.app = try await makeTestApp(prefix: "chickadee-term-lookup")
    }

    private let fall26 = AcademicTerm(year: 2026, season: .fall)
    private let winter27 = AcademicTerm(year: 2027, season: .winter)

    @discardableResult
    private func course(
        _ code: String, _ term: AcademicTerm?, archived: Bool = false, name: String = "Course"
    ) async throws -> APICourse {
        let course = APICourse(code: code, name: name, isArchived: archived, term: term)
        try await course.save(on: app.db)
        return course
    }

    private func toolContext(subject: String) -> ToolContext {
        mcpContext(app, subject: subject)
    }

    // MARK: - The unique index

    @Test func twoActiveOfferingsMayShareACodeInDifferentTerms() async throws {
        try await withApp(app) { app in
            try await course("CS135", fall26)
            try await course("CS135", winter27)
            let count = try await APICourse.query(on: app.db).filter(\.$code == "CS135").count()
            #expect(count == 2)
        }
    }

    @Test func twoActiveCoursesMayNotShareACodeAndTerm() async throws {
        try await withApp(app) { _ in
            try await course("CS136", fall26)
            await #expect(throws: (any Error).self) {
                try await self.course("CS136", self.fall26)
            }
        }
    }

    /// Without the COALESCE in the index, two NULL terms would compare as
    /// distinct and this insert would succeed.
    @Test func twoActiveCoursesWithNoTermMayNotShareACode() async throws {
        try await withApp(app) { _ in
            try await course("CS137", nil)
            await #expect(throws: (any Error).self) {
                try await self.course("CS137", nil)
            }
        }
    }

    @Test func anArchivedCourseMayShareACodeAndTerm() async throws {
        try await withApp(app) { app in
            try await course("CS138", fall26, archived: true)
            try await course("CS138", fall26)
            let count = try await APICourse.query(on: app.db).filter(\.$code == "CS138").count()
            #expect(count == 2)
        }
    }

    @Test func duplicateCheckIsPerTerm() async throws {
        try await withApp(app) { app in
            let existing = try await course("CS139", fall26)
            #expect(try await activeCourseCodeIsTaken("CS139", term: fall26, excluding: nil, on: app.db))
            #expect(!(try await activeCourseCodeIsTaken("CS139", term: winter27, excluding: nil, on: app.db)))
            #expect(!(try await activeCourseCodeIsTaken("CS139", term: nil, excluding: nil, on: app.db)))
            #expect(
                !(try await activeCourseCodeIsTaken(
                    "CS139", term: fall26, excluding: existing.requireID(), on: app.db)))
        }
    }

    /// The duplicate check folds case the way `coursesMatching` does when it
    /// resolves a key, so "cs139" and "CS139" cannot both be active in one
    /// term and both answer the same URL key (#1779).
    @Test func duplicateCheckIgnoresCase() async throws {
        try await withApp(app) { app in
            try await course("CS140", fall26)
            #expect(try await activeCourseCodeIsTaken("cs140", term: fall26, excluding: nil, on: app.db))
            #expect(try await activeCourseCodeIsTaken("Cs140", term: fall26, excluding: nil, on: app.db))
            #expect(!(try await activeCourseCodeIsTaken("cs140", term: winter27, excluding: nil, on: app.db)))
        }
    }

    /// A termed course whose key is another active course's code would have
    /// its links resolve to that course, because an exact code beats a key
    /// (#2227). The check refuses the pair in both orders.
    @Test func duplicateCheckRefusesAKeyThatIsAnotherCoursesCode() async throws {
        try await withApp(app) { app in
            let winter26 = AcademicTerm(year: 2026, season: .winter)
            try await course("CS136-W26", nil)
            #expect(try await activeCourseCodeIsTaken("CS136", term: winter26, excluding: nil, on: app.db))
            #expect(try await activeCourseCodeIsTaken("cs136", term: winter26, excluding: nil, on: app.db))
            #expect(!(try await activeCourseCodeIsTaken("CS136", term: fall26, excluding: nil, on: app.db)))

            try await course("CS150", fall26)
            #expect(try await activeCourseCodeIsTaken("CS150-F26", term: nil, excluding: nil, on: app.db))
            #expect(try await activeCourseCodeIsTaken("cs150-f26", term: nil, excluding: nil, on: app.db))
            // The new course has a term of its own, so only its code, not
            // its key, matches the key of CS150 in Fall 2026. Mutation
            // batch 37: with the last `||` in `courseKeysCollide` changed to
            // `&&`, the last clause counted only when the one before it held
            // too, and the pair was allowed.
            #expect(try await activeCourseCodeIsTaken("CS150-F26", term: winter27, excluding: nil, on: app.db))
        }
    }

    /// Two years with one short label give two courses one key.
    @Test func duplicateCheckRefusesTwoTermsWithOneKey() async throws {
        try await withApp(app) { app in
            try await course("CS151", fall26)
            let fall2126 = AcademicTerm(year: 2126, season: .fall)
            #expect(try await activeCourseCodeIsTaken("CS151", term: fall2126, excluding: nil, on: app.db))
        }
    }

    /// A bare code names every offering of a course on purpose, so a course
    /// with no term beside a termed one of the same code is not a collision.
    @Test func aBareCodeBesideATermedOfferingIsNotACollision() async throws {
        try await withApp(app) { _ in
            let termed = APICourse(code: "CS152", name: "Course", term: fall26)
            #expect(!courseKeysCollide(code: "CS152", term: nil, with: termed))
            #expect(!courseKeysCollide(code: "CS152", term: winter27, with: termed))
            #expect(courseKeysCollide(code: "cs152", term: fall26, with: termed))
            // The same rule from the other side: a termed course beside an
            // existing course with no term. Mutation batch 37: without the
            // `other.term != nil` test, the bare code of the course with no
            // term was read as its key, and the pair was refused.
            let bare = APICourse(code: "CS152", name: "Course", term: nil)
            #expect(!courseKeysCollide(code: "CS152", term: fall26, with: bare))
            #expect(!courseKeysCollide(code: "cs152", term: winter27, with: bare))
        }
    }

    // MARK: - findActiveCourse(byKey:viewer:on:)

    @Test func aKeyNamesItsTerm() async throws {
        try await withApp(app) { app in
            let older = try await course("CS240", fall26)
            try await course("CS240", winter27)
            let found = try await findActiveCourse(byKey: "cs240-f26", viewer: nil, on: app.db)
            #expect(found?.id == older.id)
        }
    }

    @Test func aBareCodeTakesTheViewersOffering() async throws {
        try await withApp(app) { app in
            let older = try await course("CS241", fall26)
            try await course("CS241", winter27)
            let student = try await makeTestUser(on: app, username: "lookup_student")
            try await makeTestEnrollment(
                on: app, userID: try student.requireID(), courseID: try older.requireID(), role: .student)
            let found = try await findActiveCourse(byKey: "CS241", viewer: student.id, on: app.db)
            #expect(found?.id == older.id)
        }
    }

    @Test func aBareCodeTakesTheNewestTermOtherwise() async throws {
        try await withApp(app) { app in
            try await course("CS242", fall26)
            let newer = try await course("CS242", winter27)
            let found = try await findActiveCourse(byKey: "CS242", viewer: nil, on: app.db)
            #expect(found?.id == newer.id)
        }
    }

    @Test func anExactCodeBeatsATermSuffix() async throws {
        try await withApp(app) { app in
            let legacy = try await course("CS243-F26", nil)
            try await course("CS243", fall26)
            let found = try await findActiveCourse(byKey: "CS243-F26", viewer: nil, on: app.db)
            #expect(found?.id == legacy.id)
        }
    }

    /// A bare code matches however the user types it. Mutation batch 37:
    /// with the code compared byte for byte, "cs248" found no course, and a
    /// hand-typed vanity link answered 404.
    @Test func aBareCodeIgnoresCase() async throws {
        try await withApp(app) { app in
            let only = try await course("CS248", fall26)
            #expect(try await findActiveCourse(byKey: "cs248", viewer: nil, on: app.db)?.id == only.id)
            #expect(try await findActiveCourse(byKey: "Cs248", viewer: nil, on: app.db)?.id == only.id)
        }
    }

    /// The preference reads the viewer's own enrollments. Mutation batch 37:
    /// with the `userID` filter removed, another user's enrollment in the
    /// newer offering made both offerings "enrolled", and the newest term
    /// won over the viewer's own course.
    @Test func aBareCodeTakesTheViewersOfferingNotAnotherUsers() async throws {
        try await withApp(app) { app in
            let older = try await course("CS245", fall26)
            let newer = try await course("CS245", winter27)
            let viewer = try await makeTestUser(on: app, username: "lookup_viewer")
            let other = try await makeTestUser(on: app, username: "lookup_other")
            try await makeTestEnrollment(
                on: app, userID: try viewer.requireID(), courseID: try older.requireID(), role: .student)
            try await makeTestEnrollment(
                on: app, userID: try other.requireID(), courseID: try newer.requireID(), role: .student)
            let found = try await findActiveCourse(byKey: "CS245", viewer: viewer.id, on: app.db)
            #expect(found?.id == older.id)
        }
    }

    /// A viewer who is enrolled in none of the offerings still gets one: the
    /// newest term. Mutation batch 37: with the `!enrolled.isEmpty` guard
    /// removed, the empty enrolled set replaced the pool and the lookup
    /// found no course, so the vanity link answered 404.
    @Test func aViewerInNoneOfTheOfferingsGetsTheNewestTerm() async throws {
        try await withApp(app) { app in
            try await course("CS246", fall26)
            let newer = try await course("CS246", winter27)
            let elsewhere = try await course("CS247", fall26)
            let viewer = try await makeTestUser(on: app, username: "lookup_elsewhere")
            try await makeTestEnrollment(
                on: app, userID: try viewer.requireID(), courseID: try elsewhere.requireID(), role: .student)
            let found = try await findActiveCourse(byKey: "CS246", viewer: viewer.id, on: app.db)
            #expect(found?.id == newer.id)
        }
    }

    @Test func archivedCoursesAreNotFound() async throws {
        try await withApp(app) { app in
            try await course("CS244", fall26, archived: true)
            #expect(try await findActiveCourse(byKey: "CS244-F26", viewer: nil, on: app.db) == nil)
            #expect(try await findActiveCourse(byKey: "CS244", viewer: nil, on: app.db) == nil)
        }
    }

    // MARK: - Vanity URLs

    @Test func vanityURLsResolveByKeyAndByEnrollment() async throws {
        try await withApp(app) { app in
            let older = try await course("CS245", fall26)
            let newer = try await course("CS245", winter27)
            try await makeTestSetup(on: app, id: "setup_term_old", courseID: try older.requireID())
            try await makeTestSetup(on: app, id: "setup_term_new", courseID: try newer.requireID())
            try await makeTestAssignment(
                on: app, testSetupID: "setup_term_old", courseID: try older.requireID(), title: "Lab 1")
            try await makeTestAssignment(
                on: app, testSetupID: "setup_term_new", courseID: try newer.requireID(), title: "Lab 1")

            let cookie = try await loginUser(username: "vanity_term", password: "pw", role: "user", on: app)
            let student = try #require(
                try await APIUser.query(on: app.db).filter(\.$username == "vanity_term").first())
            try await makeTestEnrollment(
                on: app, userID: try student.requireID(), courseID: try older.requireID(), role: .student)

            // The bare code resolves to the offering the student is in.
            try await app.asyncTest(
                .GET, "/CS245/lab-1",
                beforeRequest: { req in req.headers.add(name: .cookie, value: cookie) },
                afterResponse: { res in
                    #expect(res.headers.first(name: .location) == "/testsetups/setup_term_old/notebook")
                })
            // The keyed URL names the older offering too.
            try await app.asyncTest(
                .GET, "/CS245-F26/lab-1",
                beforeRequest: { req in req.headers.add(name: .cookie, value: cookie) },
                afterResponse: { res in
                    #expect(res.headers.first(name: .location) == "/testsetups/setup_term_old/notebook")
                })
            // The newer offering's key is still gated on enrollment.
            try await app.asyncTest(
                .GET, "/CS245-W27/lab-1",
                beforeRequest: { req in req.headers.add(name: .cookie, value: cookie) },
                afterResponse: { res in
                    #expect(res.status == .notFound)
                })
        }
    }

    // MARK: - MCP

    @Test func mcpReadTakesTheNewestAndWriteRefusesAnAmbiguousCode() async throws {
        try await withApp(app) { app in
            let older = try await course("CS246", fall26)
            let newer = try await course("CS246", winter27)
            let instructor = try await makeTestUser(on: app, username: "term_mcp", role: "instructor")
            try await makeTestEnrollment(
                on: app, userID: try instructor.requireID(), courseID: try older.requireID(), role: .instructor)
            try await makeTestEnrollment(
                on: app, userID: try instructor.requireID(), courseID: try newer.requireID(), role: .instructor)
            let context = toolContext(subject: "term_mcp")

            let read = try await resolveMCPCourse(key: "CS246", context: context, forWrite: false)
            #expect(read.id == newer.id)

            do {
                _ = try await resolveMCPCourse(key: "CS246", context: context, forWrite: true)
                Issue.record("An ambiguous write must be refused")
            } catch let error as MCPToolError {
                let text = String(describing: error)
                #expect(text.contains("CS246-W27 (Winter 2027)"))
                #expect(text.contains("CS246-F26 (Fall 2026)"))
            }

            let keyed = try await resolveMCPCourse(key: "CS246-F26", context: context, forWrite: true)
            #expect(keyed.id == older.id)
        }
    }

    @Test func mcpPrefersActiveThenEnrolledOfferings() async throws {
        try await withApp(app) { app in
            try await course("CS247", fall26, archived: true)
            let active = try await course("CS247", winter27)
            let other = try await course("CS247", AcademicTerm(year: 2027, season: .spring))
            let instructor = try await makeTestUser(on: app, username: "term_mcp2", role: "instructor")
            try await makeTestEnrollment(
                on: app, userID: try instructor.requireID(), courseID: try active.requireID(), role: .instructor)
            _ = other
            let context = toolContext(subject: "term_mcp2")

            // The archived offering loses to the active ones, and the one the
            // account teaches beats the newer one it does not, so even a
            // write resolves.
            let chosen = try await resolveMCPCourse(key: "CS247", context: context, forWrite: true)
            #expect(chosen.id == active.id)
        }
    }

    /// The MCP resolver and the web resolver answer one key the same way:
    /// active courses are matched first, and an archived course is reached
    /// only when no active one matches. An archived legacy course coded
    /// "CS243-F26" used to win that key over an active CS243 in Fall 2026
    /// over MCP, because the exact-code rule fired before the active filter
    /// (#1778).
    @Test func mcpMatchesActiveCoursesBeforeArchivedOnes() async throws {
        try await withApp(app) { app in
            let legacy = try await course("CS243-F26", nil, archived: true)
            let termed = try await course("CS243", fall26)
            let instructor = try await makeTestUser(on: app, username: "term_mcp3", role: "instructor")
            try await makeTestEnrollment(
                on: app, userID: try instructor.requireID(), courseID: try legacy.requireID(), role: .instructor)
            try await makeTestEnrollment(
                on: app, userID: try instructor.requireID(), courseID: try termed.requireID(), role: .instructor)
            let context = toolContext(subject: "term_mcp3")

            let overMCP = try await resolveMCPCourse(key: "CS243-F26", context: context, forWrite: true)
            let onTheWeb = try await findActiveCourse(byKey: "CS243-F26", viewer: nil, on: app.db)
            #expect(overMCP.id == termed.id)
            #expect(onTheWeb?.id == termed.id)

            // With no active match the archived course is still reachable.
            let archivedOnly = try await course("CS250", nil, archived: true)
            let fallback = try await resolveMCPCourse(key: "CS250", context: context, forWrite: false)
            #expect(fallback.id == archivedOnly.id)
        }
    }

    /// The refusal names each offering by key and term, newest first, and
    /// says what to pass instead.
    @Test func mcpAmbiguousWriteNamesEveryKeyNewestFirst() async throws {
        try await withApp(app) { app in
            let older = try await course("CS252", fall26)
            let newer = try await course("CS252", winter27)
            let instructor = try await makeTestUser(on: app, username: "term_mcp4", role: "instructor")
            for offering in [older, newer] {
                try await makeTestEnrollment(
                    on: app, userID: try instructor.requireID(), courseID: try offering.requireID(), role: .instructor)
            }
            let context = toolContext(subject: "term_mcp4")

            await #expect(
                throws: MCPToolError.invalidArguments(
                    detail: "The course code \"CS252\" names more than one offering: "
                        + "CS252-W27 (Winter 2027), CS252-F26 (Fall 2026). "
                        + "Pass the course key of the one to change.")
            ) {
                _ = try await resolveMCPCourse(key: "CS252", context: context, forWrite: true)
            }
        }
    }

    /// The key is trimmed before it is matched, and a key that matches no
    /// course is refused with the trimmed key in the message.
    @Test func mcpTrimsTheKeyAndNamesAnUnknownOne() async throws {
        try await withApp(app) { _ in
            let only = try await course("CS251", fall26)
            let context = toolContext(subject: "term_mcp5")

            let found = try await resolveMCPCourse(key: " CS251-F26\n", context: context, forWrite: true)
            #expect(found.id == only.id)
            await #expect(
                throws: MCPToolError.invalidArguments(detail: "No course found with code \"CS998\".")
            ) {
                _ = try await resolveMCPCourse(key: "  CS998 ", context: context, forWrite: false)
            }
        }
    }

    /// When the account is enrolled in none of the offerings, the enrolled
    /// filter does not empty the pool: a read still takes the newest.
    @Test func mcpReadTakesTheNewestWhenTheAccountIsEnrolledInNone() async throws {
        try await withApp(app) { app in
            try await course("CS253", fall26)
            let newer = try await course("CS253", winter27)
            try await makeTestUser(on: app, username: "term_mcp6", role: "instructor")

            let read = try await resolveMCPCourse(
                key: "CS253", context: toolContext(subject: "term_mcp6"), forWrite: false)
            #expect(read.id == newer.id)
        }
    }

    /// The tools reach the resolver through `resolveCourse` (a read) and
    /// `resolveCourseForWrite` (a write). With a bare code that two
    /// offerings share, the read tool lists the newest offering and the
    /// write tool is refused.
    @Test func aReadToolTakesTheNewestAndAWriteToolRefusesAnAmbiguousCode() async throws {
        try await withApp(app) { app in
            let older = try await course("CS254", fall26)
            let newer = try await course("CS254", winter27)
            let instructor = try await makeTestUser(on: app, username: "term_mcp7", role: "instructor")
            for offering in [older, newer] {
                try await makeTestEnrollment(
                    on: app, userID: try instructor.requireID(), courseID: try offering.requireID(), role: .instructor)
            }
            let context = toolContext(subject: "term_mcp7")

            let listed = try await ListCourseSectionsTool().execute(.init(courseCode: "CS254"), context)
            #expect(listed.courseKey == "CS254-W27")
            await #expect(
                throws: MCPToolError.invalidArguments(
                    detail: "The course code \"CS254\" names more than one offering: "
                        + "CS254-W27 (Winter 2027), CS254-F26 (Fall 2026). "
                        + "Pass the course key of the one to change.")
            ) {
                _ = try await CreateCourseSectionTool().execute(.init(courseCode: "CS254", name: "Labs"), context)
            }
            let created = try await CreateCourseSectionTool().execute(
                .init(courseCode: "CS254-F26", name: "Labs"), context)
            #expect(created.courseKey == "CS254-F26")
        }
    }

    @Test func listCoursesReportsTermAndKey() async throws {
        try await withApp(app) { app in
            let termed = try await course("CS248", fall26, name: "Termed")
            let plain = try await course("CS249", nil, name: "Plain")
            let instructor = try await makeTestUser(on: app, username: "term_list", role: "instructor")
            try await makeTestEnrollment(
                on: app, userID: try instructor.requireID(), courseID: try termed.requireID(), role: .instructor)
            try await makeTestEnrollment(
                on: app, userID: try instructor.requireID(), courseID: try plain.requireID(), role: .instructor)

            let output = try await ListCoursesTool().execute(
                ListCoursesTool.Input(), toolContext(subject: "term_list"))
            #expect(output.courses.map(\.key) == ["CS248-F26", "CS249"])
            #expect(output.courses.map(\.term) == ["Fall 2026", nil])
        }
    }
}

/// `APICourse.urlKey` reads only the course's own fields, so this test
/// needs no app.
@Suite struct CourseURLKeyTests {
    private let fall26 = AcademicTerm(year: 2026, season: .fall)

    @Test func urlKeyIsTheCodeAloneWithoutATerm() {
        #expect(APICourse(code: "CS135", name: "").urlKey == "CS135")
        #expect(APICourse(code: "CS135", name: "", term: fall26).urlKey == "CS135-F26")
    }
}
