// Tests/APITests/Courses/ActiveCourseWriteTests.swift
//
// The write preamble of an instructor route on the active course (#2720):
// `Request.activeCourseForWrite` and `requireActiveCourseForWrite`, and the
// course that `evaluateCourseWrite` returns. A test-only route calls the
// helper, so these tests pin the helper itself and not one handler. A second
// test-only route answers which course `resolveActiveCourse` makes active,
// and the course tabs that `courseAwareUserContext` builds from it.

import Core
import Fluent
import Testing
import Vapor
import VaporTesting

@testable import APIServer

@Suite(.serialized) struct ActiveCourseWriteTests {

    /// Registers `GET /test/active-write?floor=ta|instructor&require=1`. It
    /// answers the active course's code, or "none" when the optional helper
    /// gives nil.
    private func registerProbe(on app: Application) {
        app.grouped(UserSessionAuthenticator()).get("test", "active-write") { req async throws -> String in
            let user = try req.auth.require(APIUser.self)
            let floor: CourseRole = req.query[String.self, at: "floor"] == "ta" ? .ta : .instructor
            if req.query[String.self, at: "require"] == "1" {
                return try await req.requireActiveCourseForWrite(user, atLeast: floor, action: "probing").code
            }
            return try await req.activeCourseForWrite(user, atLeast: floor)?.code ?? "none"
        }
    }

    private func probe(
        _ app: Application, cookie: String, query: String
    ) async throws -> (HTTPStatus, String) {
        var result: (HTTPStatus, String) = (.internalServerError, "")
        try await app.asyncTest(
            .GET, "/test/active-write?\(query)",
            beforeRequest: { req in req.headers.add(name: .cookie, value: cookie) },
            afterResponse: { res in result = (res.status, res.body.string) })
        return result
    }

    @Test func instructorGetsTheActiveCourse() async throws {
        try await withTestApp { app in
            registerProbe(on: app)
            let cookie = try await arLoginAsInstructor(on: app)
            let (status, body) = try await probe(app, cookie: cookie, query: "floor=instructor")
            #expect(status == .ok)
            #expect(body == "TEST101")
            let (requiredStatus, requiredBody) = try await probe(
                app, cookie: cookie, query: "floor=instructor&require=1")
            #expect(requiredStatus == .ok)
            #expect(requiredBody == "TEST101")
        }
    }

    @Test func taPassesTheTAFloorOnly() async throws {
        try await withTestApp { app in
            registerProbe(on: app)
            let cookie = try await loginAsCourseTA("testta", on: app)
            let (taStatus, taBody) = try await probe(app, cookie: cookie, query: "floor=ta")
            #expect(taStatus == .ok)
            #expect(taBody == "TEST101")
            let (instructorStatus, _) = try await probe(app, cookie: cookie, query: "floor=instructor")
            #expect(instructorStatus == .forbidden)
            let (requiredStatus, _) = try await probe(
                app, cookie: cookie, query: "floor=instructor&require=1")
            #expect(requiredStatus == .forbidden)
        }
    }

    @Test func studentIsRefusedAtTheTAFloor() async throws {
        try await withTestApp { app in
            registerProbe(on: app)
            _ = try await app.testCourseID(enrollmentMode: .auto)
            let cookie = try await arLoginAsStudent(on: app)
            let (status, _) = try await probe(app, cookie: cookie, query: "floor=ta")
            #expect(status == .forbidden)
        }
    }

    @Test func noActiveCourseIsNilOrABadRequest() async throws {
        try await withTestApp { app in
            registerProbe(on: app)
            // No course exists, so the viewer has no active course.
            let cookie = try await arLoginAsStudent(on: app)
            let (status, body) = try await probe(app, cookie: cookie, query: "floor=ta")
            #expect(status == .ok)
            #expect(body == "none")
            let (requiredStatus, requiredBody) = try await probe(app, cookie: cookie, query: "floor=ta&require=1")
            #expect(requiredStatus == .badRequest)
            #expect(requiredBody.contains("probing"))
        }
    }

    /// The active-course step enrols the viewer in each auto course that they
    /// are not in, also when they are in another course already.
    @Test func aViewerInAnotherCourseIsAlsoEnrolledInAnAutoCourse() async throws {
        try await withTestApp { app in
            registerProbe(on: app)
            // Signed in before any course exists, so the sign-in enrols the
            // student in nothing.
            let cookie = try await arLoginAsStudent(on: app)
            let student = try #require(
                try await APIUser.query(on: app.db).filter(\.$username == "teststudent").first())
            let open = try await makeTestCourse(on: app, code: "CS100")
            let auto = try await makeTestCourse(on: app, code: "CS200", mode: .auto)
            try await saveSeededEnrollment(for: student, courseID: open.requireID(), on: app.db)

            _ = try await probe(app, cookie: cookie, query: "floor=ta")
            #expect(try await userIsEnrolled(userID: student.requireID(), inCourse: auto.requireID(), db: app.db))
        }
    }

    // MARK: - evaluateCourseWrite returns the course it loads

    @Test func evaluateCourseWriteReturnsTheLoadedCourse() async throws {
        try await withTestApp { app in
            let course = try await makeTestCourse(on: app, code: "CS136")
            let courseID = try course.requireID()
            let instructor = try await makeTestUser(on: app, username: "prof", role: "instructor")
            try await makeTestEnrollment(on: app, userID: instructor.requireID(), courseID: courseID)

            let verdict = try await evaluateCourseWrite(
                user: instructor, courseID: courseID, atLeast: .instructor, db: app.db)
            #expect(verdict.denial == nil)
            if case .allowed(let loaded) = verdict {
                #expect(loaded?.id == courseID)
            }

            let returned = try await requireCourseWriteAccess(
                caller: instructor, courseID: courseID, atLeast: .ta, db: app.db)
            #expect(returned?.code == "CS136")
        }
    }

    @Test func evaluateCourseWriteNamesEachDenial() async throws {
        try await withTestApp { app in
            let course = try await makeTestCourse(on: app, code: "CS136")
            let courseID = try course.requireID()
            let archived = try await makeTestCourse(on: app, code: "CS001", archived: true)
            let archivedID = try archived.requireID()
            let student = try await makeTestUser(on: app, username: "pupil")
            try await makeTestEnrollment(on: app, userID: student.requireID(), courseID: courseID)
            let instructor = try await makeTestUser(on: app, username: "prof", role: "instructor")
            try await makeTestEnrollment(on: app, userID: instructor.requireID(), courseID: archivedID)
            let outsider = try await makeTestUser(on: app, username: "outsider")

            #expect(
                try await evaluateCourseWrite(user: outsider, courseID: courseID, atLeast: .ta, db: app.db)
                    .denial == .notEnrolled)
            #expect(
                try await evaluateCourseWrite(user: student, courseID: courseID, atLeast: .ta, db: app.db)
                    .denial == .roleTooLow(held: .student, required: .ta))
            #expect(
                try await evaluateCourseWrite(
                    user: instructor, courseID: archivedID, atLeast: .instructor, db: app.db
                ).denial == .archived)
        }
    }

    @Test func adminBypassLoadsTheCourseAndAllowsAMissingOne() async throws {
        try await withTestApp { app in
            let course = try await makeTestCourse(on: app, code: "CS136")
            let admin = try await makeTestUser(on: app, username: "boss", role: "admin")

            let loaded = try await requireCourseWriteAccess(
                caller: admin, courseID: course.requireID(), atLeast: .instructor, db: app.db)
            #expect(loaded?.code == "CS136")

            // An admin bypasses the policy, so a missing course is not a denial.
            let missing = try await evaluateCourseWrite(
                user: admin, courseID: UUID(), atLeast: .instructor, db: app.db)
            #expect(missing.denial == nil)
            let none = try await requireCourseWriteAccess(
                caller: admin, courseID: UUID(), atLeast: .instructor, db: app.db)
            #expect(none == nil)
        }
    }

    // MARK: - Which course is active

    /// Registers `GET /test/active-state`. It answers one line:
    /// `active=<code> row=<code> tabs=<tab>,<tab>`, where each tab is
    /// `<code>/<role>/<urlKey>/<termLabel>/<termShortLabel>`, with a `*`
    /// after the active one. With `requireID=1` it answers the code of the
    /// course that `requireActiveCourseID` returns.
    private func registerStateProbe(on app: Application) {
        app.grouped(UserSessionAuthenticator()).get("test", "active-state") { req async throws -> String in
            let user = try req.auth.require(APIUser.self)
            if req.query[String.self, at: "requireID"] == "1" {
                let courseID = try await req.requireActiveCourseID(for: user, action: "probing the id")
                return try await APICourse.find(courseID, on: req.db)?.code ?? "missing"
            }
            let context = try await req.courseAwareUserContext()
            let row = try await req.activeCourseRow(for: user)
            let tabs = (context?.enrolledCourses ?? []).map { tab in
                let fields = [tab.code, tab.role.rawValue, tab.urlKey, tab.termLabel ?? "-", tab.termShortLabel ?? "-"]
                return fields.joined(separator: "/") + (tab.isActive ? "*" : "")
            }
            return "active=\(context?.activeCourse?.code ?? "none") row=\(row?.code ?? "none") "
                + "tabs=\(tabs.joined(separator: ","))"
        }
    }

    private func state(_ app: Application, cookie: String) async throws -> String {
        var body = ""
        try await app.asyncTest(
            .GET, "/test/active-state",
            beforeRequest: { req in req.headers.add(name: .cookie, value: cookie) },
            afterResponse: { res in
                #expect(res.status == .ok)
                body = res.body.string
            })
        return body
    }

    /// The first course in course-list order becomes active, and the
    /// session keeps it: a course enrolled later does not take its place,
    /// even when it sorts first. A new session starts again from the first
    /// course. Each tab carries the per-course role, the term and the URL key.
    @Test(.timeLimit(.minutes(3))) func theSessionKeepsTheActiveCourseAndEachTabCarriesItsCourseFacts()
        async throws
    {
        try await withTestApp { app in
            registerStateProbe(on: app)
            // Signed in before any course exists, so the sign-in makes no
            // course active.
            let cookie = try await arLoginAsStudent(on: app)
            let student = try #require(
                try await APIUser.query(on: app.db).filter(\.$username == "teststudent").first())
            let plain = try await makeTestCourse(on: app, code: "CS200")
            try await makeTestEnrollment(on: app, userID: student.requireID(), courseID: plain.requireID(), role: .ta)
            let plainTab = "CS200/ta/CS200/-/-"
            let first = try await state(app, cookie: cookie)
            #expect(first == "active=CS200 row=CS200 tabs=\(plainTab)*")

            // A course with a term sorts before a course with none.
            let fall = try #require(AcademicTerm(year: 2026, season: .fall))
            let termed = APICourse(code: "CS100", name: "Course CS100", enrollmentMode: .closed, term: fall)
            try await termed.save(on: app.db)
            try await makeTestEnrollment(on: app, userID: student.requireID(), courseID: termed.requireID())
            let termedTab = "CS100/student/CS100-\(fall.shortLabel)/\(fall.displayName)/\(fall.shortLabel)"
            let second = try await state(app, cookie: cookie)
            #expect(second == "active=CS200 row=CS200 tabs=\(termedTab),\(plainTab)*")

            let freshCookie = try await arLoginAsStudent(on: app)
            let fresh = try await state(app, cookie: freshCookie)
            #expect(fresh == "active=CS100 row=CS100 tabs=\(termedTab)*,\(plainTab)")
        }
    }

    /// The first request after an auto course appears enrols the viewer and
    /// makes that course active at once. An archived auto course enrols
    /// nobody. With no active course, `requireActiveCourseID` refuses and
    /// names the action.
    @Test(.timeLimit(.minutes(3))) func aNewAutoCourseIsActiveOnTheFirstRequestAndAnArchivedOneEnrolsNobody()
        async throws
    {
        try await withTestApp { app in
            registerStateProbe(on: app)
            let cookie = try await arLoginAsStudent(on: app)
            let student = try #require(
                try await APIUser.query(on: app.db).filter(\.$username == "teststudent").first())
            var refusal: (HTTPStatus, String) = (.ok, "")
            try await app.asyncTest(
                .GET, "/test/active-state?requireID=1",
                beforeRequest: { req in req.headers.add(name: .cookie, value: cookie) },
                afterResponse: { res in refusal = (res.status, res.body.string) })
            #expect(refusal.0 == .badRequest)
            #expect(refusal.1.contains("probing the id"))

            let archived = try await makeTestCourse(on: app, code: "CS001", archived: true, mode: .auto)
            let auto = try await makeTestCourse(on: app, code: "CS300", mode: .auto)
            let afterAuto = try await state(app, cookie: cookie)
            #expect(afterAuto == "active=CS300 row=CS300 tabs=CS300/student/CS300/-/-*")
            #expect(try await userIsEnrolled(userID: student.requireID(), inCourse: auto.requireID(), db: app.db))
            #expect(
                try await userIsEnrolled(userID: student.requireID(), inCourse: archived.requireID(), db: app.db)
                    == false)

            var required = ""
            try await app.asyncTest(
                .GET, "/test/active-state?requireID=1",
                beforeRequest: { req in req.headers.add(name: .cookie, value: cookie) },
                afterResponse: { res in required = res.body.string })
            #expect(required == "CS300")
        }
    }

    /// The course-aware context draws a bird for a viewer who has none, so
    /// the nav can show it.
    @Test(.timeLimit(.minutes(3))) func theCourseAwareContextDrawsAMissingBird() async throws {
        try await withTestApp { app in
            registerStateProbe(on: app)
            _ = try await makeTestCourse(on: app, code: "CS100", mode: .auto)
            let cookie = try await arLoginAsStudent(on: app)
            let student = try #require(
                try await APIUser.query(on: app.db).filter(\.$username == "teststudent").first())
            student.avatarSpecJSON = nil
            try await student.save(on: app.db)

            _ = try await state(app, cookie: cookie)
            let reloaded = try #require(try await APIUser.find(student.requireID(), on: app.db))
            #expect(reloaded.avatarSpecJSON != nil)
        }
    }
}
