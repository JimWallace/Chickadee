// Tests/APITests/Groups/LabTimesRoutesTests.swift
//
// Lab times from UW's Schedule of Classes (docs/lab-groups.md, "Lab times"),
// end to end with a stubbed page fetch that serves the saved HLTH 230 page:
// a TA's "Fetch lab times" stores each matched lab's meetings and class
// number and the Groups tab shows them; a group whose name matches no section
// shows no time; a failed read keeps the stored times and shows why; the
// graduate listing is read when the undergraduate one has no such course; a
// course with no term, a student and an archived course are refused; and the
// daily refresh reads a LEARN-synced set once a day and never a manual one.
// The student's lab chip on the board shows the time. No room appears.

import ChickadeeTestSupport
import Core
import Elementary
import Fluent
import Foundation
import Synchronization
import Testing
import Vapor
import VaporTesting

@testable import APIServer

@Suite(.serialized) final class LabTimesRoutesTests {

    let app: Application

    init() async throws {
        self.app = try await makeTestApp(prefix: "chickadee-lab-times")
    }

    /// The addresses a stubbed fetch was asked for.
    final class FetchLog: Sendable {
        let urls = Mutex<[String]>([])
    }

    private struct Actor {
        let cookie: String
        let csrf: String
    }

    private static func fixture(_ name: String) throws -> String {
        try String(
            contentsOf: repositoryRoot.appendingPathComponent("Tests/Fixtures/uw-schedule/\(name)"), encoding: .utf8)
    }

    /// Serves `under` for the undergraduate listing and `grad` for the
    /// graduate one, and records each address asked for.
    private func stubFetch(under: String, grad: String? = nil) -> FetchLog {
        let asked = FetchLog()
        app.uwSchedulePageFetch = { url in
            asked.urls.withLock { $0.append(url) }
            if url.contains("level=grad") { return grad ?? under }
            return under
        }
        return asked
    }

    private func actor(_ username: String, role: CourseRole, courseID: UUID) async throws -> Actor {
        let cookie = try await loginUser(username: username, password: "pw", role: "student", on: app)
        let user = try #require(try await APIUser.query(on: app.db).filter(\.$username == username).first())
        try await APICourseEnrollment(userID: try user.requireID(), courseID: courseID, role: role).save(on: app.db)
        let (csrf, sessionCookie) = try await csrfFields(for: "/", cookie: cookie, on: app)
        return Actor(cookie: sessionCookie, csrf: csrf)
    }

    /// HLTH230 in Winter 2027, unless `term` is false.
    private func course(_ code: String = "HLTH230", term: Bool = true, archived: Bool = false) async throws -> APICourse
    {
        let course = try await makeTestCourse(on: app, code: code, archived: archived, mode: .closed)
        if term {
            course.term = AcademicTerm(year: 2027, season: .winter)
            try await course.save(on: app.db)
        }
        return course
    }

    /// The course's set with groups named `names`.
    private func labs(_ names: [String], in courseID: UUID) async throws -> APICourseGroupSet {
        let set = try await CourseGroupStore.createSet(courseID: courseID, name: "Lab sections", on: app.db)
        for name in names { _ = try await CourseGroupStore.addGroup(named: name, to: set, on: app.db) }
        return set
    }

    private func group(_ name: String, in set: APICourseGroupSet) async throws -> APICourseGroup {
        try #require(try await CourseGroupStore.groups(inSet: set.requireID(), on: app.db).first { $0.name == name })
    }

    private func meetings(of group: APICourseGroup) async throws -> [UWClassMeeting] {
        let id = try group.requireID()
        return try await LabScheduleService.meetings(ofGroups: [id], on: app.db)[id] ?? []
    }

    @discardableResult
    private func fetch(
        as actor: Actor, expecting status: HTTPStatus, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> String {
        var body = ""
        try await app.asyncTest(
            .POST, "/instructor/groups/lab-times",
            beforeRequest: { req in
                req.headers.add(name: .cookie, value: actor.cookie)
                try req.content.encode(["_csrf": actor.csrf], as: .urlEncodedForm)
            },
            afterResponse: { res in
                #expect(res.status == status, "\(res.body.string)", sourceLocation: sourceLocation)
                body = res.body.string
            })
        return body
    }

    // MARK: - Fetch

    @Test func aTAFetchesTheLabTimesAndTheTabShowsThem() async throws {
        try await withApp(app) { app in
            let course = try await course()
            let courseID = try course.requireID()
            let set = try await labs(["Lab 101", "Lab 103", "Group X"], in: courseID)
            let ta = try await actor("lt_ta", role: .ta, courseID: courseID)
            let asked = stubFetch(under: try Self.fixture("hlth230-1271-under.html"))

            try await fetch(as: ta, expecting: .seeOther)

            #expect(
                asked.urls.withLock { $0 } == [
                    "https://classes.uwaterloo.ca/cgi-bin/cgiwrap/infocour/salook.pl?level=under&sess=1271&subject=HLTH&cournum=230"
                ])
            let lab103 = try await group("Lab 103", in: set)
            #expect(lab103.classNumber == 3020)
            #expect(
                try await meetings(of: lab103) == [
                    UWClassMeeting(days: [.friday], startMinute: 630, endMinute: 740)
                ])
            #expect(try await group("Lab 101", in: set).classNumber == 3018)
            let other = try await group("Group X", in: set)
            #expect(other.classNumber == nil)
            #expect(try await meetings(of: other).isEmpty)
            let stored = try #require(try await APICourseGroupSet.find(set.requireID(), on: app.db))
            #expect(stored.scheduleFetchedAt != nil)
            #expect(stored.scheduleError == nil)

            let page = try await getHTML("/instructor/groups?notice=times", cookie: ta.cookie, on: app)
            #expect(
                page.contains("The lab times were read from UW&#39;s Schedule of Classes.")
                    || page.contains("The lab times were read from UW's Schedule of Classes."))
            #expect(page.contains("Fri 10:30 AM–12:20 PM"))
            #expect(page.contains("Fri 2:30–4:20 PM"))
            #expect(page.contains("Fetch lab times"))
            #expect(!page.contains("Bldg"))
            #expect(!page.localizedCaseInsensitiveContains("room"))
        }
    }

    @Test func aFetchAgainReplacesTheMeetingsRatherThanAddingToThem() async throws {
        try await withApp(app) { _ in
            let course = try await course("HLTH230")
            let courseID = try course.requireID()
            let set = try await labs(["Lab 103"], in: courseID)
            let ta = try await actor("lt_twice", role: .ta, courseID: courseID)
            _ = stubFetch(under: try Self.fixture("hlth230-1271-under.html"))
            try await fetch(as: ta, expecting: .seeOther)
            try await fetch(as: ta, expecting: .seeOther)
            #expect(try await meetings(of: group("Lab 103", in: set)).count == 1)
        }
    }

    @Test func aFailedReadKeepsTheStoredTimesAndSaysWhy() async throws {
        try await withApp(app) { app in
            let course = try await course()
            let courseID = try course.requireID()
            let set = try await labs(["Lab 103"], in: courseID)
            let ta = try await actor("lt_fail", role: .ta, courseID: courseID)
            let page = try Self.fixture("hlth230-1271-under.html")
            _ = stubFetch(under: page)
            try await fetch(as: ta, expecting: .seeOther)

            // UW redesigns the page: the time column is renamed.
            _ = stubFetch(under: page.replacing("Time Days/Date", with: "Meeting"))
            let body = try await fetch(as: ta, expecting: .ok)
            #expect(body.contains("page has changed"))
            #expect(try await meetings(of: group("Lab 103", in: set)).count == 1, "the stored time stays")
            let stored = try #require(try await APICourseGroupSet.find(set.requireID(), on: app.db))
            #expect(stored.scheduleError?.contains("page has changed") == true)
            #expect(try await group("Lab 103", in: set).classNumber == 3020)

            let tab = try await getHTML("/instructor/groups", cookie: ta.cookie, on: app)
            #expect(tab.contains("page has changed"), "the tab shows why the last read failed")
            #expect(tab.contains("Fri 10:30 AM–12:20 PM"))
        }
    }

    @Test func theGraduateListingIsReadWhenTheUndergraduateOneHasNone() async throws {
        try await withApp(app) { _ in
            let course = try await course()
            let courseID = try course.requireID()
            let set = try await labs(["Lab 105"], in: courseID)
            let ta = try await actor("lt_grad", role: .ta, courseID: courseID)
            let asked = stubFetch(
                under: try Self.fixture("no-matches.html"), grad: try Self.fixture("hlth230-1271-under.html"))
            try await fetch(as: ta, expecting: .seeOther)
            #expect(asked.urls.withLock { $0.map { $0.contains("level=grad") } } == [false, true])
            #expect(try await group("Lab 105", in: set).classNumber == 7344)
        }
    }

    @Test func aCourseListedAtNeitherLevelIsAClearError() async throws {
        try await withApp(app) { _ in
            let course = try await course()
            let courseID = try course.requireID()
            _ = try await labs(["Lab 101"], in: courseID)
            let ta = try await actor("lt_none", role: .ta, courseID: courseID)
            _ = stubFetch(under: try Self.fixture("no-matches.html"))
            let body = try await fetch(as: ta, expecting: .ok)
            #expect(body.contains("lists no HLTH 230 in term 1271"))
        }
    }

    @Test func noMatchingGroupNameIsANotice() async throws {
        try await withApp(app) { _ in
            let course = try await course()
            let courseID = try course.requireID()
            _ = try await labs(["Red team", "Blue team"], in: courseID)
            let ta = try await actor("lt_names", role: .ta, courseID: courseID)
            _ = stubFetch(under: try Self.fixture("hlth230-1271-under.html"))
            let body = try await fetch(as: ta, expecting: .ok)
            #expect(body.contains("No group is named as a section of HLTH 230 is, such as Lab 101."))
        }
    }

    @Test func aCourseWithNoTermIsRefusedClearly() async throws {
        try await withApp(app) { _ in
            let course = try await course(term: false)
            let courseID = try course.requireID()
            _ = try await labs(["Lab 101"], in: courseID)
            let ta = try await actor("lt_noterm", role: .ta, courseID: courseID)
            let asked = stubFetch(under: try Self.fixture("hlth230-1271-under.html"))
            let body = try await fetch(as: ta, expecting: .ok)
            #expect(body.contains("This course records no term"))
            #expect(asked.urls.withLock { $0 }.isEmpty, "nothing is fetched")
        }
    }

    @Test func aCourseCodeWithNoCatalogNumberIsRefusedBeforeAnyFetch() async throws {
        try await withApp(app) { _ in
            let course = APICourse(
                code: "LEARN-SANDBOX", name: "Sandbox", term: AcademicTerm(year: 2027, season: .winter))
            let asked = FetchLog()
            let fetch: LabScheduleService.PageFetch = { url in
                asked.urls.withLock { $0.append(url) }
                return ""
            }
            await #expect(throws: UWScheduleError.unreadableCourseCode("LEARN-SANDBOX")) {
                _ = try await LabScheduleService.read(course: course, fetch: fetch)
            }
            #expect(asked.urls.withLock { $0 }.isEmpty, "nothing is fetched")
        }
    }

    /// An error that is not a `UWScheduleError`, as a transport throws.
    private enum StubTransportError: Error {
        case offline
    }

    @Test func aFetchErrorOfAnotherTypeIsReportedAsAFailedFetch() async throws {
        try await withApp(app) { _ in
            let course = APICourse(code: "HLTH230", name: "Health", term: AcademicTerm(year: 2027, season: .winter))
            let fetch: LabScheduleService.PageFetch = { _ in throw StubTransportError.offline }
            await #expect(throws: UWScheduleError.fetchFailed(String(describing: StubTransportError.offline))) {
                _ = try await LabScheduleService.read(course: course, fetch: fetch)
            }
        }
    }

    @Test func aStudentAndAnArchivedCourseAreRefused() async throws {
        try await withApp(app) { app in
            let course = try await course()
            let courseID = try course.requireID()
            let set = try await labs(["Lab 103"], in: courseID)
            let student = try await actor("lt_student", role: .student, courseID: courseID)
            let asked = stubFetch(under: try Self.fixture("hlth230-1271-under.html"))
            try await app.asyncTest(
                .POST, "/instructor/groups/lab-times",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: student.cookie)
                    try req.content.encode(["_csrf": student.csrf], as: .urlEncodedForm)
                },
                afterResponse: { res in #expect(res.status != .seeOther && res.status != .ok) })
            #expect(asked.urls.withLock { $0 }.isEmpty)

            let archived = try await self.course("HLTH231", archived: true)
            let archivedTA = try await actor("lt_arch", role: .ta, courseID: try archived.requireID())
            _ = try await labs(["Lab 101"], in: try archived.requireID())
            try await fetch(as: archivedTA, expecting: .forbidden)
            #expect(asked.urls.withLock { $0 }.isEmpty)
            #expect(try await meetings(of: group("Lab 103", in: set)).isEmpty)
        }
    }

    // MARK: - The daily refresh

    @Test func theRefreshReadsASyncedSetOnceADayAndNeverAManualOne() async throws {
        try await withApp(app) { app in
            let synced = try await course("HLTH230")
            let syncedSet = try await labs(["Lab 103"], in: try synced.requireID())
            syncedSet.sourceRaw = CourseGroupSource.learnSections.rawValue
            try await syncedSet.save(on: app.db)
            let manual = try await course("HLTH330")
            let manualSet = try await labs(["Lab 101"], in: try manual.requireID())
            let asked = stubFetch(under: try Self.fixture("hlth230-1271-under.html"))
            let now = Date()

            let first = try await sweepLabSchedules(
                on: app.db, fetch: app.uwSchedulePageFetch, logger: app.logger, now: now)
            #expect(first == 1)
            #expect(asked.urls.withLock { $0 }.count == 1)
            #expect(try await group("Lab 103", in: syncedSet).classNumber == 3020)
            #expect(try await group("Lab 101", in: manualSet).classNumber == nil)

            let soon = try await sweepLabSchedules(
                on: app.db, fetch: app.uwSchedulePageFetch, logger: app.logger, now: now.addingTimeInterval(3600))
            #expect(soon == 0, "read again only a day later")
            // Exactly the age after the check time as stored, not after `now`:
            // Postgres keeps microseconds and the decode goes through a
            // Double, so the stored time can read up to about 100 ns after
            // `now`, and `now` + age then reads as "not yet" (a CI flake on
            // 2026-12-28). A whole number of seconds added to a stored time
            // is exact, so this still tells `<` from `<=`.
            let stored = try #require(try await APICourseGroupSet.find(syncedSet.requireID(), on: app.db))
            let checked = try #require(stored.scheduleCheckedAt)
            let tomorrow = try await sweepLabSchedules(
                on: app.db, fetch: app.uwSchedulePageFetch, logger: app.logger,
                now: checked.addingTimeInterval(labScheduleRefreshAge))
            #expect(tomorrow == 1)
        }
    }

    @Test func aFailedRefreshIsRecordedAndWaitsADay() async throws {
        try await withApp(app) { app in
            let synced = try await course("HLTH230")
            let set = try await labs(["Lab 103"], in: try synced.requireID())
            set.sourceRaw = CourseGroupSource.learnSections.rawValue
            try await set.save(on: app.db)
            let asked = stubFetch(under: "<html>Service unavailable</html>")
            let now = Date()
            #expect(
                try await sweepLabSchedules(on: app.db, fetch: app.uwSchedulePageFetch, logger: app.logger, now: now)
                    == 0)
            let stored = try #require(try await APICourseGroupSet.find(set.requireID(), on: app.db))
            #expect(stored.scheduleError?.contains("page has changed") == true)
            #expect(stored.scheduleCheckedAt != nil)
            #expect(stored.scheduleFetchedAt == nil)
            _ = try await sweepLabSchedules(
                on: app.db, fetch: app.uwSchedulePageFetch, logger: app.logger, now: now.addingTimeInterval(60))
            #expect(asked.urls.withLock { $0 }.count == 1, "a failure waits a day too")
        }
    }

    // MARK: - One set at a time

    private func lab(_ section: String, classNumber: Int, meetings: [UWClassMeeting]) -> UWClassSection {
        UWClassSection(classNumber: classNumber, component: "LAB", section: section, meetings: meetings)
    }

    @Test func aStoreKeepsThePagesOrderAndChangesOnlyItsOwnSet() async throws {
        try await withApp(app) { app in
            let term = try #require(AcademicTerm(year: 2027, season: .winter))
            let query = try #require(UWScheduleQuery(courseCode: "HLTH230", term: term))
            let first = try await labs(["Lab 103", "Lab 101"], in: try course("HLTH230").requireID())
            let other = try await labs(["Lab 103"], in: try course("HLTH330").requireID())
            other.scheduleError = "The last read failed."
            try await other.save(on: app.db)
            let twice = [
                UWClassMeeting(days: [.tuesday], startMinute: 540, endMinute: 650),
                UWClassMeeting(days: [.thursday], startMinute: 780, endMinute: 890),
            ]
            let then = Date(timeIntervalSince1970: 1_800_000_000)
            _ = try await LabScheduleService.store(
                [lab("103", classNumber: 4000, meetings: twice)], query: query, inSet: try other.requireID(),
                now: then, on: app.db)

            let otherLab = try await group("Lab 103", in: other)
            #expect(try await meetings(of: otherLab) == twice)
            let rows = try await APICourseGroupMeeting.query(on: app.db)
                .filter(\.$groupID == otherLab.requireID()).sort(\.$sortOrder).all()
            #expect(rows.map(\.sortOrder) == [0, 1], "each meeting keeps its place on the page")
            let storedOther = try #require(try await APICourseGroupSet.find(other.requireID(), on: app.db))
            #expect(storedOther.scheduleError == nil, "a read that succeeds clears the last failure")

            // The first listing of a section wins, and the other set stays as it was.
            let meetsFriday = [UWClassMeeting(days: [.friday], startMinute: 630, endMinute: 740)]
            _ = try await LabScheduleService.store(
                [
                    lab("103", classNumber: 3020, meetings: meetsFriday),
                    lab("103", classNumber: 9999, meetings: []),
                    lab("101", classNumber: 3018, meetings: meetsFriday),
                ], query: query, inSet: try first.requireID(), now: then.addingTimeInterval(3600), on: app.db)
            #expect(try await group("Lab 103", in: first).classNumber == 3020)
            #expect(try await meetings(of: group("Lab 103", in: first)) == meetsFriday)
            #expect(try await meetings(of: otherLab) == twice, "a read of one set keeps the times of another")
            let otherAfter = try #require(try await APICourseGroupSet.find(other.requireID(), on: app.db))
            let otherFetched = try #require(otherAfter.scheduleFetchedAt)
            #expect(abs(otherFetched.timeIntervalSince(then)) < 1, "a read of one set does not date another")

            // A section that is no longer listed clears the group's class number and times.
            _ = try await LabScheduleService.store(
                [lab("101", classNumber: 3018, meetings: meetsFriday)], query: query,
                inSet: try first.requireID(), now: then.addingTimeInterval(7200), on: app.db)
            let unlisted = try await group("Lab 103", in: first)
            #expect(unlisted.classNumber == nil)
            #expect(try await meetings(of: unlisted).isEmpty)
        }
    }

    @Test func aFailedReadIsRecordedOnItsOwnSetAndKeepsItsReason() async throws {
        try await withApp(app) { app in
            let failing = try await course("HLTH230")
            let set = try await labs(["Lab 103"], in: try failing.requireID())
            let other = try await labs(["Lab 103"], in: try course("HLTH330").requireID())
            let notListed = UWScheduleError.notListed(course: "HLTH 230", termCode: 1271)
            let fetch: LabScheduleService.PageFetch = { _ in throw notListed }
            await #expect(throws: notListed, "a schedule error from the fetch is not reported as a failed fetch") {
                try await LabScheduleService.refresh(
                    set: set, course: failing, fetch: fetch, logger: app.logger, on: app.db)
            }
            let stored = try #require(try await APICourseGroupSet.find(set.requireID(), on: app.db))
            #expect(stored.scheduleError == notListed.summary)
            let storedOther = try #require(try await APICourseGroupSet.find(other.requireID(), on: app.db))
            #expect(storedOther.scheduleError == nil, "the failure of one set is not shown on another")
            #expect(storedOther.scheduleCheckedAt == nil)
        }
    }

    @Test func theRefreshSkipsAnArchivedCourseAndACourseWithNoTerm() async throws {
        try await withApp(app) { app in
            var sets: [APICourseGroupSet] = []
            for skipped in [try await course("HLTH230", archived: true), try await course("HLTH330", term: false)] {
                let set = try await labs(["Lab 103"], in: try skipped.requireID())
                set.sourceRaw = CourseGroupSource.learnSections.rawValue
                try await set.save(on: app.db)
                sets.append(set)
            }
            let asked = stubFetch(under: try Self.fixture("hlth230-1271-under.html"))
            let read = try await sweepLabSchedules(
                on: app.db, fetch: app.uwSchedulePageFetch, logger: app.logger, now: Date())
            #expect(read == 0)
            #expect(asked.urls.withLock { $0 }.isEmpty, "nothing is fetched")
            for set in sets {
                let stored = try #require(try await APICourseGroupSet.find(set.requireID(), on: app.db))
                #expect(stored.scheduleCheckedAt == nil, "the set is not tried")
                #expect(stored.scheduleError == nil)
            }
        }
    }

    // MARK: - The student's lab

    @Test func theStudentsLabChipShowsWhenItMeets() async throws {
        try await withApp(app) { _ in
            let scope = LeaderboardGroupScope(
                groupID: UUID(), groupName: "Lab 103", groupLabTimes: "Fri 10:30 AM–12:20 PM", options: [],
                isLive: false)
            let html = LeaderboardGroupControl(scope: scope, boardURL: "/testsetups/x/leaderboard").render()
            #expect(html.contains("Lab 103"))
            #expect(html.contains("Fri 10:30 AM–12:20 PM"))
            let untimed = LeaderboardGroupScope(groupID: UUID(), groupName: "Lab 103", options: [], isLive: false)
            #expect(!LeaderboardGroupControl(scope: untimed, boardURL: "/x").render().contains("Meets"))
        }
    }
}
