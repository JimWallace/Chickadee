// Tests/APITests/Groups/UWScheduleParserTests.swift
//
// The Schedule of Classes parser (docs/lab-groups.md, "Lab times") against
// saved copies of real pages (`Tests/Fixtures/uw-schedule/`, fetched
// 2026-12-03): HLTH 230 (five labs and a lecture), CHEM 123 (labs and
// workshops listed by date, a reserve row that carries a meeting, and a
// CHEM 123L beside it), KIN 221 ("Closed Section" rows and a KIN 221L), CS
// 330 (online sections with no time) and a query with no matches. A page it
// does not know fails loudly instead of returning nothing.
//
// Also the pieces around it: the term code, the course code, the match of a
// group name to a section, the words for a meeting, the fetcher's host check
// and client, and the bundled intermediate certificate.

import AsyncHTTPClient
import ChickadeeTestSupport
import Core
import Crypto
import Foundation
import NIOCore
import NIOSSL
import Testing

@testable import APIServer

@Suite struct UWScheduleParserTests {

    private static func fixture(_ name: String) throws -> String {
        let url = repositoryRoot.appendingPathComponent("Tests/Fixtures/uw-schedule/\(name)")
        return try String(contentsOf: url, encoding: .utf8)
    }

    private static func sections(
        _ name: String, subject: String, catalog: String
    ) throws -> [UWClassSection]? {
        try UWScheduleParser.sections(in: fixture(name), subject: subject, catalog: catalog, year: 2027)
    }

    // MARK: - Real pages

    @Test func hlth230ListsFiveLabsAndALecture() throws {
        let sections = try #require(try Self.sections("hlth230-1271-under.html", subject: "HLTH", catalog: "230"))
        #expect(
            sections.map { "\($0.component) \($0.section)" } == [
                "LEC 001", "LAB 101", "LAB 102", "LAB 103", "LAB 104", "LAB 105",
            ])
        let lab103 = try #require(sections.first { $0.section == "103" })
        #expect(lab103.classNumber == 3020)
        #expect(
            lab103.meetings == [UWClassMeeting(days: [.friday], startMinute: 10 * 60 + 30, endMinute: 12 * 60 + 20)])
        let lab101 = try #require(sections.first { $0.section == "101" })
        #expect(lab101.classNumber == 3018)
        #expect(
            lab101.meetings == [UWClassMeeting(days: [.friday], startMinute: 14 * 60 + 30, endMinute: 16 * 60 + 20)])
        let lecture = try #require(sections.first)
        #expect(
            lecture.meetings == [
                UWClassMeeting(days: [.tuesday, .thursday], startMinute: 14 * 60 + 30, endMinute: 15 * 60 + 50)
            ])
    }

    @Test func chem123ReadsDatedRowsAndReserveRowsAndSkipsChem123L() throws {
        let sections = try #require(try Self.sections("chem123-1271-under.html", subject: "CHEM", catalog: "123"))
        // The lecture table lists LEC and WSP; CHEM 123L, the next course on
        // the page, lists the LAB sections and is not read.
        #expect(!sections.isEmpty)
        #expect(sections.allSatisfy { $0.component != "LAB" })
        let workshop = try #require(sections.first { $0.component == "WSP" && $0.section == "101" })
        #expect(workshop.classNumber == 7728)
        #expect(workshop.meetings.count == 6)
        #expect(workshop.meetings.first?.firstDate == "2027-01-12")
        #expect(workshop.meetings.first?.startMinute == 17 * 60 + 30)
        #expect(workshop.meetings.first?.endMinute == 18 * 60 + 50)
        let lecture4 = try #require(sections.first { $0.component == "LEC" && $0.section == "004" })
        // 12:30-01:20 is 12:30 to 13:20.
        #expect(lecture4.meetings.first?.startMinute == 12 * 60 + 30)
        #expect(lecture4.meetings.first?.endMinute == 13 * 60 + 20)
    }

    @Test func chem123LTakesTheMeetingOnAReserveRow() throws {
        let sections = try #require(try Self.sections("chem123-1271-under.html", subject: "CHEM", catalog: "123L"))
        let lab = try #require(sections.first { $0.component == "LAB" && $0.section == "001" })
        // Six dates, the second of them on the "Reserve:" row.
        #expect(
            lab.meetings.compactMap(\.firstDate) == [
                "2027-01-11", "2027-01-25", "2027-02-08", "2027-03-01", "2027-03-15", "2027-03-29",
            ])
        #expect(lab.meetings.allSatisfy { $0.days == [.monday] && $0.startMinute == 14 * 60 + 30 })
    }

    @Test func kin221ReadsAroundClosedSectionRows() throws {
        let sections = try #require(try Self.sections("kin221-1271-under.html", subject: "KIN", catalog: "221"))
        #expect(!sections.isEmpty)
        let labs = try #require(try Self.sections("kin221-1271-under.html", subject: "KIN", catalog: "221L"))
        #expect(labs.contains { $0.component == "LAB" })
        #expect(Set(sections.map(\.classNumber)).isDisjoint(with: Set(labs.map(\.classNumber))))
    }

    @Test func anOnlineSectionHasNoMeetings() throws {
        let sections = try #require(try Self.sections("cs330-1271-under.html", subject: "CS", catalog: "330"))
        // Every CS 330 section in Winter 2027 is online. The lectures list no
        // time; the tutorials do.
        #expect(sections.count == 6)
        let lectures = sections.filter { $0.component == "LEC" }
        #expect(lectures.count == 2)
        #expect(lectures.allSatisfy { $0.meetings.isEmpty })
        let tutorial = try #require(sections.first { $0.section == "101" })
        #expect(tutorial.meetings == [UWClassMeeting(days: [.tuesday], startMinute: 13 * 60, endMinute: 13 * 60 + 50)])
    }

    @Test func noMatchesAndAnotherCatalogReadAsNotListed() throws {
        #expect(try Self.sections("no-matches.html", subject: "HLTH", catalog: "630") == nil)
        #expect(try Self.sections("hlth230-1271-under.html", subject: "HLTH", catalog: "231") == nil)
    }

    // MARK: - A changed page fails loudly

    @Test func aPageWithoutTheHeadingIsAPageChange() throws {
        let html = try Self.fixture("hlth230-1271-under.html").replacing("Schedule of Classes", with: "Timetable")
        #expect(throws: UWScheduleError.unrecognizedPage("no Schedule of Classes heading")) {
            try UWScheduleParser.sections(in: html, subject: "HLTH", catalog: "230", year: 2027)
        }
    }

    @Test func aMissingTimeColumnIsAPageChange() throws {
        let html = try Self.fixture("hlth230-1271-under.html").replacing("Time Days/Date", with: "When")
        #expect(throws: UWScheduleError.unrecognizedPage("the class table has no Time Days/Date column")) {
            try UWScheduleParser.sections(in: html, subject: "HLTH", catalog: "230", year: 2027)
        }
    }

    @Test func anUnknownTimeFormIsAPageChange() throws {
        let html = try Self.fixture("hlth230-1271-under.html").replacing("10:30-12:20F", with: "10:30AM Friday")
        #expect(throws: UWScheduleError.unrecognizedTime(cell: "10:30AM Friday", section: "LAB 103")) {
            try UWScheduleParser.sections(in: html, subject: "HLTH", catalog: "230", year: 2027)
        }
    }

    @Test func aMissingClassColumnIsAPageChange() throws {
        let html = try Self.fixture("hlth230-1271-under.html").replacing("<TH>Class</TH>", with: "<TH>Number</TH>")
        #expect(throws: UWScheduleError.unrecognizedPage("the class table has no Class column")) {
            try UWScheduleParser.sections(in: html, subject: "HLTH", catalog: "230", year: 2027)
        }
    }

    /// Without "Comp Sec" the header is not a class table's, so the class
    /// rows under it have no columns to be read by.
    @Test func aClassRowBeforeItsHeadingsIsAPageChange() throws {
        let html = try Self.fixture("hlth230-1271-under.html").replacing("<TH>Comp Sec</TH>", with: "<TH>Section</TH>")
        #expect(throws: UWScheduleError.unrecognizedPage("a class row comes before its column headings")) {
            try UWScheduleParser.sections(in: html, subject: "HLTH", catalog: "230", year: 2027)
        }
    }

    @Test func aClassRowWithNoComponentAndSectionIsAPageChange() throws {
        let html = try Self.fixture("hlth230-1271-under.html").replacing("LAB 103 ", with: "Lab103 ")
        #expect(throws: UWScheduleError.unrecognizedPage("class 3020 has no component and section")) {
            try UWScheduleParser.sections(in: html, subject: "HLTH", catalog: "230", year: 2027)
        }
    }

    /// The second line of a time cell is a date range, and each date is a
    /// real month and day. Anything else is a page change, not a weekly
    /// meeting with no dates.
    @Test(arguments: ["01/11-04/06x", "weekly", "13/11-04/06", "01/11-04/32", "00/11-04/06"])
    func aSecondLineThatIsNotADateRangeIsAPageChange(dates: String) {
        #expect(throws: UWScheduleError.unrecognizedTime(cell: "02:30-05:20M \(dates)", section: "LAB 001")) {
            try UWScheduleParser.meeting(in: "02:30-05:20M\n\(dates)", section: "LAB 001", year: 2027)
        }
    }

    @Test func aDatedTimeCellReadsBothDates() throws {
        let meeting = try #require(
            try UWScheduleParser.meeting(in: "02:30-05:20M\n01/11-04/06", section: "LAB 001", year: 2027))
        #expect(meeting.firstDate == "2027-01-11")
        #expect(meeting.lastDate == "2027-04-06")
    }

    @Test func aPageWithNoCourseTableIsAPageChange() {
        let html = "<html><h1>Schedule of Classes</h1><table><tr><td>nothing</td></tr></table></html>"
        #expect(throws: UWScheduleError.unrecognizedPage("no course table")) {
            try UWScheduleParser.sections(in: html, subject: "HLTH", catalog: "230", year: 2027)
        }
    }

    @Test func aPageChangeIsMarkedAsOne() {
        #expect(UWScheduleError.unrecognizedPage("x").isPageChange)
        #expect(UWScheduleError.unrecognizedTime(cell: "x", section: "LAB 101").isPageChange)
        #expect(!UWScheduleError.fetchFailed("x").isPageChange)
        #expect(!UWScheduleError.notListed(course: "HLTH 230", termCode: 1271).isPageChange)
    }

    /// The Groups tab shows the summary, and the log shows the description. A
    /// fetch failure keeps its raw reason out of the summary and in the log.
    @Test func aFetchFailureKeepsItsReasonForTheLog() {
        let error = UWScheduleError.fetchFailed("HTTP 503")
        #expect(!error.summary.contains("503"))
        #expect(error.summary.contains("stored lab times are kept"))
        #expect(error.description.contains("(HTTP 503)"))
    }

    @Test func anUnreadableCourseCodeNamesTheCodeInBothTexts() {
        let error = UWScheduleError.unreadableCourseCode("LAB-1")
        #expect(error.summary.contains("The course code LAB-1 is not a subject and a catalog number"))
        #expect(error.description == error.summary)
    }

    /// Only a redesign of the page is a page change. A course without a term
    /// or with an unreadable code is a fault in the course, which the log
    /// reports as a warning (hand mutants in batch 90 made each one `true`).
    @Test func aFaultInTheCourseIsNotAPageChange() {
        #expect(!UWScheduleError.noTerm.isPageChange)
        #expect(!UWScheduleError.unreadableCourseCode("LAB-1").isPageChange)
    }

    /// A time cell that the parser cannot read is a redesign too, so the Groups
    /// tab shows the same sentence as for a page that changed. It does not say
    /// that the page could not be read, which points at the network.
    @Test func anUnreadableTimeIsSummarizedAsAPageChange() {
        let time = UWScheduleError.unrecognizedTime(cell: "10:30AM Friday", section: "LAB 103")
        #expect(time.summary == UWScheduleError.unrecognizedPage("x").summary)
        #expect(time.summary == "UW's Schedule of Classes page has changed, so the stored lab times are kept.")
        #expect(
            UWScheduleError.notListed(course: "HLTH 230", termCode: 1271).summary
                == "UW's Schedule of Classes lists no HLTH 230 in term 1271.")
    }

    /// The log line is the only place that keeps the detail of a failure. Each
    /// description adds what the summary leaves out: the step that fixes a
    /// missing term, the parser's reason, the cell and the section it could
    /// not read, and that the stored times did not change. Hand mutants in
    /// batch 90 dropped each detail, or swapped the cell and the section, and
    /// no test saw it.
    @Test(arguments: [
        (
            UWScheduleError.noTerm,
            "This course records no term, so its lab times cannot be looked up. Set the term on the course first."
        ),
        (
            .unrecognizedPage("no course table"),
            "UW's Schedule of Classes page has changed (no course table). The stored lab times are unchanged."
        ),
        (
            .unrecognizedTime(cell: "10:30AM Friday", section: "LAB 103"),
            "UW's Schedule of Classes lists a time for LAB 103 that Chickadee cannot read (10:30AM Friday). "
                + "The stored lab times are unchanged."
        ),
        (
            .notListed(course: "HLTH 230", termCode: 1271),
            "UW's Schedule of Classes lists no HLTH 230 in term 1271. The stored lab times are unchanged."
        ),
    ])
    func theLogDescriptionKeepsTheDetail(_ error: UWScheduleError, _ expected: String) {
        #expect(error.description == expected)
    }

    // MARK: - Times

    /// Printed hour, printed minute, and minutes after midnight.
    private static let clockCases: [(Int, Int, Int)] = [
        (8, 30, 510), (11, 30, 690), (12, 30, 750), (1, 20, 800), (7, 0, 1140), (2, 30, 870),
    ]

    @Test(arguments: clockCases)
    func anHourBeforeEightIsAfternoon(hour: Int, minute: Int, expected: Int) {
        #expect(UWScheduleParser.clockMinute(hour: hour, minute: minute) == expected)
    }

    @Test func anEndBeforeItsStartIsTwelveHoursLater() throws {
        let meeting = try #require(try UWScheduleParser.meeting(in: "07:00-09:50W", section: "LEC 001", year: 2027))
        #expect(meeting.startMinute == 19 * 60)
        #expect(meeting.endMinute == 21 * 60 + 50)
    }

    @Test(arguments: ["", "TBA", "Closed Section", "Cancelled Section"])
    func aCellWithNoTimeHasNoMeeting(cell: String) throws {
        #expect(try UWScheduleParser.meeting(in: cell, section: "LAB 101", year: 2027) == nil)
    }

    @Test func dayLettersReadThursdayBeforeTuesday() {
        #expect(UWWeekday.days(from: "TTh") == [.tuesday, .thursday])
        #expect(UWWeekday.days(from: "MWF") == [.monday, .wednesday, .friday])
        #expect(UWWeekday.days(from: "SU") == [.saturday, .sunday])
        #expect(UWWeekday.days(from: "MX") == nil)
        #expect(UWWeekday.letters(for: [.tuesday, .thursday]) == "TTh")
    }

    // MARK: - The query

    @Test func theTermCodeIsQuests() throws {
        let winter = try #require(AcademicTerm(year: 2027, season: .winter))
        let spring = try #require(AcademicTerm(year: 2027, season: .spring))
        let fall = try #require(AcademicTerm(year: 2026, season: .fall))
        #expect(UWScheduleQuery.termCode(for: winter) == 1271)
        #expect(UWScheduleQuery.termCode(for: spring) == 1275)
        #expect(UWScheduleQuery.termCode(for: fall) == 1269)
    }

    @Test func theCourseCodeGivesTheSubjectAndCatalog() throws {
        let term = try #require(AcademicTerm(year: 2027, season: .winter))
        let query = try #require(UWScheduleQuery(courseCode: "HLTH230", term: term))
        #expect(query.subject == "HLTH")
        #expect(query.catalog == "230")
        #expect(
            query.url(level: .undergraduate)
                == "https://classes.uwaterloo.ca/cgi-bin/cgiwrap/infocour/salook.pl?level=under&sess=1271&subject=HLTH&cournum=230"
        )
        #expect(query.url(level: .graduate).contains("level=grad"))
        #expect(UWScheduleQuery(courseCode: "kin 221l", term: term)?.catalog == "221L")
        #expect(UWScheduleQuery(courseCode: "SANDBOX", term: term) == nil)
        #expect(UWScheduleQuery(courseCode: "HLTH230/630", term: term) == nil)
    }

    // MARK: - Group names

    @Test func aGroupNameNamesItsSection() {
        let lab101 = UWSectionKey(component: "LAB", section: "101")
        #expect(UWSectionKey(groupName: "Lab 101", subject: "HLTH", catalog: "230") == lab101)
        #expect(UWSectionKey(groupName: " lab 101 ", subject: "HLTH", catalog: "230") == lab101)
        #expect(UWSectionKey(groupName: "1271-HLTH.230.101.1.LAB", subject: "HLTH", catalog: "230") == lab101)
        #expect(
            UWSectionKey(groupName: "Tutorial 102", subject: "HLTH", catalog: "230")
                == UWSectionKey(component: "TUT", section: "102"))
        // A cross-listed section of another course, and a name with no section.
        #expect(UWSectionKey(groupName: "1271-HLTH.630.101.1.LAB", subject: "HLTH", catalog: "230") == nil)
        #expect(UWSectionKey(groupName: "Group A", subject: "HLTH", catalog: "230") == nil)
        #expect(UWSectionKey(groupName: "Lab 1", subject: "HLTH", catalog: "230") == nil)
    }

    // MARK: - Words

    @Test func aWeeklyMeetingReadsAsDaysAndATime() {
        let friday = UWClassMeeting(days: [.friday], startMinute: 14 * 60 + 30, endMinute: 16 * 60 + 20)
        #expect(LabMeetingText.summary([friday]) == "Fri 2:30–4:20 PM")
        let morning = UWClassMeeting(days: [.friday], startMinute: 10 * 60 + 30, endMinute: 12 * 60 + 20)
        #expect(LabMeetingText.summary([morning]) == "Fri 10:30 AM–12:20 PM")
        let lecture = UWClassMeeting(days: [.tuesday, .thursday], startMinute: 8 * 60 + 30, endMinute: 9 * 60 + 50)
        #expect(LabMeetingText.summary([lecture]) == "Tue, Thu 8:30–9:50 AM")
        #expect(LabMeetingText.summary([]) == nil)
        #expect(LabMeetingText.dates([friday]) == nil)
    }

    /// Rows join one pattern only when the days, the start and the end all
    /// match. A mutation run (2026-12-05) changed either `&&` to `||`, which
    /// joined a row that shares only the days, or only the end, with the row
    /// before it, and no test had two weekly rows.
    @Test func rowsThatDifferInTimeOrDaysAreSeparatePatterns() {
        let afternoon = UWClassMeeting(days: [.monday], startMinute: 870, endMinute: 980)
        let morning = UWClassMeeting(days: [.monday], startMinute: 630, endMinute: 740)
        #expect(LabMeetingText.summary([afternoon, morning]) == "Mon 2:30–4:20 PM; Mon 10:30 AM–12:20 PM")
        let wednesday = UWClassMeeting(days: [.wednesday], startMinute: 750, endMinute: 980)
        #expect(LabMeetingText.summary([afternoon, wednesday]) == "Mon 2:30–4:20 PM; Wed 12:30–4:20 PM")
    }

    @Test func datedMeetingsCountTheirDates() {
        let dated = ["2027-01-11", "2027-01-25", "2027-02-08"].map {
            UWClassMeeting(days: [.monday], startMinute: 870, endMinute: 1040, firstDate: $0, lastDate: $0)
        }
        #expect(LabMeetingText.summary(dated) == "Mon 2:30–5:20 PM, 3 dates")
        #expect(LabMeetingText.dates(dated) == "Jan 11, Jan 25, Feb 8")
        #expect(LabMeetingText.summary([dated[0]]) == "Mon 2:30–5:20 PM, Jan 11")
        let range = UWClassMeeting(
            days: [.monday], startMinute: 870, endMinute: 1040, firstDate: "2027-01-05", lastDate: "2027-04-06")
        #expect(LabMeetingText.dates([range]) == "Jan 5 to Apr 6")
    }

    /// A stored date that is not "YYYY-MM-DD" with a real month shows as
    /// stored, and never traps on the month name table.
    @Test func aDateThatIsNotISOShowsAsStored() {
        let odd = ["TBA", "2027-13-05", "2027-00-05"].map {
            UWClassMeeting(days: [.monday], startMinute: 870, endMinute: 1040, firstDate: $0, lastDate: $0)
        }
        #expect(LabMeetingText.dates(odd) == "2027-00-05, 2027-13-05, TBA")
    }

    // MARK: - The fetcher

    @Test func theBundledIntermediateLoads() {
        #expect(throws: Never.self) { try UWScheduleFetcher.clientConfiguration(proxy: nil) }
    }

    @Test func theFetcherRefusesAnotherHost() async {
        await #expect(throws: UWScheduleError.fetchFailed("not a Schedule of Classes address")) {
            try await UWScheduleFetcher.fetch(url: "https://example.com/salook.pl", proxy: nil)
        }
    }

    /// Each address is refused with the same reason, before any connection.
    /// The first uses `http`. The second names the host as a user name, so
    /// its connection would go to 127.0.0.1. The third puts the host name in
    /// front of another domain.
    @Test(arguments: [
        "http://classes.uwaterloo.ca/cgi-bin/cgiwrap/infocour/salook.pl",
        "https://classes.uwaterloo.ca@127.0.0.1:9/",
        "https://classes.uwaterloo.ca.invalid/",
        "",
    ])
    func theFetcherRefusesAnAddressThatOnlyLooksLikeTheHost(url: String) async {
        await #expect(throws: UWScheduleError.fetchFailed("not a Schedule of Classes address")) {
            try await UWScheduleFetcher.fetch(url: url, proxy: nil)
        }
    }

    @Test func theFetcherClientFollowsNoRedirect() throws {
        let configuration = try UWScheduleFetcher.clientConfiguration(proxy: nil)
        #expect(
            String(describing: configuration.redirectConfiguration)
                == String(describing: HTTPClient.Configuration.RedirectConfiguration.disallow))
    }

    @Test func theFetcherClientSetsAConnectAndAReadTimeout() throws {
        let timeout = try UWScheduleFetcher.clientConfiguration(proxy: nil).timeout
        let connect = try #require(timeout.connect)
        let read = try #require(timeout.read)
        #expect(connect > .zero)
        #expect(connect <= read)
        #expect(read <= .seconds(60))
    }

    /// The intermediate is added to the system roots. It does not replace
    /// them, and verification of the chain and the host name stays on.
    @Test func theFetcherClientAddsTheIntermediateAndKeepsFullVerification() throws {
        let tls = try #require(try UWScheduleFetcher.clientConfiguration(proxy: nil).tlsConfiguration)
        let anchor = try NIOSSLCertificate(bytes: Array(UWScheduleTrustAnchor.pem.utf8), format: .pem)
        #expect(tls.additionalTrustRoots == [.certificates([anchor])])
        #expect(tls.trustRoots == TLSConfiguration.makeClientConfiguration().trustRoots)
        #expect(tls.certificateVerification == .fullVerification)
    }

    @Test func theFetcherClientUsesTheOutboundProxyOnlyWhenOneIsSet() throws {
        #expect(try UWScheduleFetcher.clientConfiguration(proxy: nil).proxy == nil)
        let proxy = try #require(OutboundProxyConfig.parse("http://proxy.example:3128"))
        let configuration = try UWScheduleFetcher.clientConfiguration(proxy: proxy)
        #expect(configuration.proxy == .server(host: "proxy.example", port: 3128))
    }

    // MARK: - The bundled intermediate

    /// The PEM is one certificate, with the SHA-256 fingerprint and the end of
    /// validity (2029-06-23T00:00:00Z) that the header of
    /// `UWScheduleTrustAnchor.swift` names. A changed character in the PEM
    /// changes the fingerprint even when the PEM still parses.
    @Test func theBundledIntermediateIsTheDocumentedCertificate() throws {
        let certificates = try NIOSSLCertificate.fromPEMBytes(Array(UWScheduleTrustAnchor.pem.utf8))
        #expect(certificates.count == 1)
        let certificate = try #require(certificates.first)
        let digest = SHA256.hash(data: try certificate.toDERBytes())
        #expect(lowercaseHex(digest) == "d160e2de4e56cb10b66c1cb0adcb79cf93c78dcd9db30c2018220262c04063f9")
        #expect(certificate.notValidAfter == 1_876_867_200)
    }
}
