// Tests/APITests/BrightSpace/LearnStudentImportTests.swift
//
// "Import students from LEARN" (`POST /instructor/brightspace/import-students`)
// against a scripted D2L (`ScriptedLearnTab.swift`). The classlist's members
// with the Student role are enrolled through `enrollUsernamesInCourse`, the
// path the username and CSV enrolment use; staff, hidden roles and rows with
// no username are left out. The action only adds: an existing enrolment keeps
// its role, and nobody is removed. An empty or student-less classlist, and a
// classlist that LEARN will not send, import nothing.

import Core
import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import APIServer

@Suite(.serialized, .timeLimit(.minutes(3))) struct LearnStudentImportTests {

    private static let path = "/instructor/brightspace/import-students"

    /// A paged classlist envelope holding `rows`, each a JSON object.
    private static func classlist(_ rows: [String]) -> ScriptedValenceReply {
        ScriptedValenceReply(
            .ok,
            #"{"Items": ["# + rows.joined(separator: ", ")
                + #"], "PagingInfo": {"Bookmark": "", "HasMoreItems": false}}"#)
    }

    private static func member(_ id: Int, username: String?, role: String?) -> String {
        var fields = [#""Identifier": "\#(id)""#]
        if let username { fields.append(#""Username": "\#(username)""#) }
        if let role { fields.append(#""ClasslistRoleDisplayName": "\#(role)""#) }
        return "{" + fields.joined(separator: ", ") + "}"
    }

    private func enrollment(
        _ username: String, courseID: UUID, on app: Application
    ) async throws -> APICourseEnrollment? {
        guard let user = try await APIUser.query(on: app.db).filter(\.$username == username).first() else {
            return nil
        }
        return try await APICourseEnrollment.query(on: app.db)
            .filter(\.$course.$id == courseID)
            .filter(\.$userID == (try user.requireID()))
            .first()
    }

    private func preEnrolledUsernames(courseID: UUID, on app: Application) async throws -> Set<String> {
        Set(
            try await APIPreEnrollment.query(on: app.db)
                .filter(\.$course.$id == courseID)
                .all()
                .map(\.username))
    }

    private func importEntries(on app: Application) async throws -> [APIAuditLogEntry] {
        try await APIAuditLogEntry.query(on: app.db)
            .filter(\.$action == AuditAction.enrollmentBulkAdded.rawValue)
            .all()
    }

    // MARK: - Which classlist members are students

    @Test func onlyMembersWithTheStudentRoleAreCandidates() {
        func entry(_ username: String?, _ role: String?) -> BrightSpaceClasslistEntry {
            BrightSpaceClasslistEntry(orgDefinedID: nil, username: username, userID: nil, classlistRole: role)
        }
        let selection = LearnClasslistImport(classlist: [
            entry("ada", "Student"),
            entry(" grace ", " student "),
            entry("#alan", "Student"),
            entry("#174667.teststudent1", "Student"),
            entry("ada", "Student"),
            entry("prof", "Instructor"),
            entry("helper", "TA"),
            entry("sphs-dev", ""),
            entry("legacy", nil),
            entry(nil, "Student"),
            entry("   ", "Student"),
        ])
        #expect(selection.studentUsernames == ["ada", "grace", "alan"], "trimmed, prefix stripped, deduplicated")
        #expect(selection.notStudentRole == 4, "staff, a hidden role and a missing role are all left out")
        #expect(selection.skippedNoUsername == 3, "no username, a blank one, and a LEARN test account")
    }

    // MARK: - The import

    @Test func importEnrolsTheStudentsAndLeavesEveryoneElseAlone() async throws {
        try await withTestApp { app in
            let reply = Self.classlist([
                Self.member(1, username: "learn_existing", role: "Student"),
                Self.member(2, username: "learn_new", role: "Student"),
                Self.member(3, username: "learn_enrolled", role: "Student"),
                Self.member(4, username: "learn_ta", role: "Student"),
                Self.member(5, username: "learn_prof", role: "Instructor"),
                Self.member(6, username: "sphs-dev", role: ""),
                Self.member(7, username: nil, role: "Student"),
            ])
            let tab = try await openScriptedLearnTab(app, script: scriptedLearn(["/classlist/": reply]))
            try await makeTestStudent(on: app, username: "learn_existing")
            let enrolled = try await makeTestStudent(on: app, username: "learn_enrolled")
            try await makeTestEnrollment(on: app, userID: try enrolled.requireID(), courseID: tab.courseID)
            let ta = try await makeTestUser(on: app, username: "learn_ta", role: "user")
            try await makeTestEnrollment(on: app, userID: try ta.requireID(), courseID: tab.courseID, role: .ta)
            try await makeTestUser(on: app, username: "learn_prof", role: "user")

            let response = try await tab.post(Self.path, on: app)
            #expect(response.status == .seeOther)
            #expect(response.headers.first(name: .location) == "/instructor/brightspace")
            #expect(tab.calls.contains { $0.contains("/900/classlist/paged/") })
            #expect(
                try await tab.page(on: app).contains(
                    "Imported students from LEARN: 2 added (1 at first sign-in), 2 already enrolled, "
                        + "1 skipped (no username), 2 not student role."))

            #expect(try await enrollment("learn_existing", courseID: tab.courseID, on: app)?.role == .student)
            #expect(try await preEnrolledUsernames(courseID: tab.courseID, on: app) == ["learn_new"])
            #expect(
                try await enrollment("learn_ta", courseID: tab.courseID, on: app)?.role == .ta,
                "an existing enrolment keeps its role")
            #expect(
                try await enrollment("learn_prof", courseID: tab.courseID, on: app) == nil,
                "a LEARN instructor is never imported as a student")

            let entry = try #require(try await importEntries(on: app).first)
            #expect(entry.targetID == tab.courseID.uuidString)
            let metadata = entry.metadata ?? ""
            #expect(metadata.contains("learn_classlist"))
            #expect(!metadata.contains("learn_new"), "the audit record holds counts, not usernames")

            // A second run adds nobody.
            _ = try await tab.post(Self.path, on: app)
            #expect(try await tab.page(on: app).contains("Imported students from LEARN: 0 added, 4 already enrolled"))
        }
    }

    @Test func anEmptyClasslistImportsNothing() async throws {
        try await withTestApp { app in
            let tab = try await openScriptedLearnTab(
                app, script: scriptedLearn(["/classlist/": Self.classlist([])]))
            #expect(try await tab.post(Self.path, on: app).status == .seeOther)
            #expect(try await tab.page(on: app).contains("LEARN returned an empty classlist for this course"))
            #expect(try await preEnrolledUsernames(courseID: tab.courseID, on: app).isEmpty)
            #expect(try await importEntries(on: app).isEmpty)
        }
    }

    @Test func aClasslistWithNoStudentImportsNothing() async throws {
        try await withTestApp { app in
            let reply = Self.classlist([
                Self.member(5, username: "learn_prof", role: "Instructor"),
                Self.member(6, username: "sphs-dev", role: ""),
            ])
            let tab = try await openScriptedLearnTab(app, script: scriptedLearn(["/classlist/": reply]))
            #expect(try await tab.post(Self.path, on: app).status == .seeOther)
            #expect(
                try await tab.page(on: app).contains(
                    "The LEARN classlist lists 2 people, but none with the Student role"))
            #expect(try await preEnrolledUsernames(courseID: tab.courseID, on: app).isEmpty)
            #expect(try await importEntries(on: app).isEmpty)
        }
    }

    @Test func aClasslistLearnWillNotSendIsExplained() async throws {
        try await withTestApp { app in
            let tab = try await openScriptedLearnTab(
                app, script: scriptedLearn(["/classlist/": ScriptedValenceReply(.serviceUnavailable)]))
            #expect(try await tab.post(Self.path, on: app).status == .seeOther)
            #expect(try await tab.page(on: app).contains("read the LEARN classlist: LEARN reported an error."))
            #expect(try await importEntries(on: app).isEmpty)
        }
    }

    @Test func anUnlinkedCourseAsksLearnNothing() async throws {
        try await withTestApp { app in
            let tab = try await openScriptedLearnTab(app, orgUnitID: nil, script: scriptedLearn([:]))
            #expect(try await tab.post(Self.path, on: app).status == .seeOther)
            #expect(try await tab.page(on: app).contains("Link this course to its LEARN org unit first."))
            #expect(tab.calls.isEmpty)
        }
    }

    @Test func aTAIsRefused() async throws {
        try await withTestApp { app in
            let reply = Self.classlist([Self.member(1, username: "learn_ta_try", role: "Student")])
            let tab = try await openScriptedLearnTab(app, script: scriptedLearn(["/classlist/": reply]))
            let cookie = try await loginUser(username: "learn_import_ta", password: "pw", role: "user", on: app)
            let ta = try #require(
                try await APIUser.query(on: app.db).filter(\.$username == "learn_import_ta").first())
            // TEST101 enrols on sign-in, so the TA may already have a student row.
            let taID = try ta.requireID()
            if let row = try await APICourseEnrollment.query(on: app.db)
                .filter(\.$course.$id == tab.courseID).filter(\.$userID == taID).first()
            {
                row.role = .ta
                try await row.save(on: app.db)
            } else {
                try await makeTestEnrollment(on: app, userID: taID, courseID: tab.courseID, role: .ta)
            }
            let (csrf, sessionCookie) = try await csrfFields(for: "/", cookie: cookie, on: app)
            let response = try await app.asyncSendRequest(.POST, Self.path) { req in
                req.headers.add(name: .cookie, value: sessionCookie)
                req.headers.add(name: "x-csrf-token", value: csrf)
                try req.content.encode(["_csrf": csrf], as: .urlEncodedForm)
            }
            #expect(response.status == .forbidden)
            #expect(tab.calls.isEmpty)
            #expect(try await preEnrolledUsernames(courseID: tab.courseID, on: app).isEmpty)
        }
    }

    // MARK: - The button

    @Test func theLearnTabOffersTheImportOnlyForALinkedCourse() async throws {
        try await withTestApp { app in
            let tab = try await openScriptedLearnTab(app, script: scriptedLearn([:]))
            #expect(try await tab.page(on: app).contains(#"action="/instructor/brightspace/import-students""#))
            let course = try #require(try await APICourse.find(tab.courseID, on: app.db))
            course.brightspaceOrgUnitID = nil
            try await course.save(on: app.db)
            #expect(!(try await tab.page(on: app).contains("import-students")))
        }
    }
}
