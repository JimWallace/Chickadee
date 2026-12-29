// APIServer/Utilities/UWScheduleParser.swift
//
// Reads the class sections of one course from a UW Schedule of Classes page
// (`salook.pl`, docs/lab-groups.md "Lab times"). The page is a table of
// courses; under each course is a table of its class sections, one row per
// section and a continuation row per extra meeting or date. A reserve row
// ("Reserve: ...", one cell spanning six columns) can carry a meeting too.
//
// The parser reads the column positions from the section table's own header
// ("Class", "Comp Sec", "Time Days/Date") and counts each cell's COLSPAN, so
// a continuation or reserve row lines up with its header. It never reads the
// "Bldg Room" column.
//
// A page it does not recognize is an error, never an empty result: no
// heading, no section table, a missing column, or a time cell it cannot
// read. Times carry no AM or PM. UW classes run from about 08:30 to 22:00, so
// an hour before 8 is afternoon, and an end that would come before its start
// is twelve hours later ("07:00-09:50" is 19:00 to 21:50).

import Foundation

enum UWScheduleParser {
    /// The page's own sentence when the query matches no course.
    static let noMatchesText = "your query had no matches"

    /// The sections of `subject` `catalog` on the page, or nil when the page
    /// says the query had no matches or lists only other catalog numbers (a
    /// query for 221 also lists 221L). Dates are read in `year`.
    static func sections(
        in html: String, subject: String, catalog: String, year: Int
    ) throws(UWScheduleError) -> [UWClassSection]? {
        guard html.localizedCaseInsensitiveContains("Schedule of Classes") else {
            throw .unrecognizedPage("no Schedule of Classes heading")
        }
        if html.localizedCaseInsensitiveContains(noMatchesText) { return nil }

        var columns: Columns?
        var inTarget = false
        var sawCourse = false
        var sawTarget = false
        var targetHasHeader = false
        var sections: [UWClassSection] = []
        for row in rows(of: html) {
            if row.isHeader {
                if let found = try Columns(header: row.cells) {
                    columns = found
                    if inTarget { targetHasHeader = true }
                }
                continue
            }
            if let course = courseKey(of: row) {
                sawCourse = true
                inTarget = course.subject == subject && course.catalog == catalog
                if inTarget { sawTarget = true }
                columns = nil
                continue
            }
            guard inTarget else { continue }
            guard let columns else {
                // A class row before the course's section header.
                if row.cells.count >= Columns.minimumWidth {
                    throw .unrecognizedPage("a class row comes before its column headings")
                }
                continue
            }
            try read(row, columns: columns, year: year, into: &sections)
        }
        guard sawCourse else { throw .unrecognizedPage("no course table") }
        guard sawTarget else { return nil }
        guard targetHasHeader else { throw .unrecognizedPage("the course has no class table") }
        return sections
    }

    // MARK: - Rows

    /// One table row: its cells by the column each starts in.
    struct Row {
        var isHeader = false
        /// Cell text by starting column, entities decoded and trimmed.
        var cells: [Int: String] = [:]
        /// The column count, COLSPAN included.
        var width = 0
    }

    private static var rowStart: Regex<Substring> { /<tr\b/.ignoresCase() }
    private static var colspan: Regex<(Substring, Substring)> {
        /colspan\s*=\s*"?\s*(\d+)/.ignoresCase()
    }

    /// The page's rows, each the text from one `<TR` to the next. A nested
    /// table's opening row holds an unfinished cell, which no cell match
    /// reads.
    static func rows(of html: String) -> [Row] {
        let starts = html.ranges(of: rowStart).map(\.lowerBound)
        return starts.indices.map { index in
            let end = index + 1 < starts.count ? starts[index + 1] : html.endIndex
            return row(from: html[starts[index]..<end])
        }
    }

    private static func row(from text: Substring) -> Row {
        var row = Row()
        // Local, not a static: the inferred type is a tuple too large to name.
        let cell = /<t([dh])\b([^>]*)>(.*?)<\/t[dh]>/.ignoresCase().dotMatchesNewlines()
        for match in text.matches(of: cell) {
            if match.output.1.lowercased() == "h" { row.isHeader = true }
            let span = match.output.2.firstMatch(of: colspan).flatMap { Int($0.output.1) } ?? 1
            row.cells[row.width] = plainText(match.output.3)
            row.width += max(span, 1)
        }
        return row
    }

    /// A cell's text: line breaks kept as "\n", every other tag dropped, the
    /// entities the page uses decoded, the ends trimmed.
    static func plainText(_ raw: Substring) -> String {
        var text = raw.replacing(/<br\s*\/?>/.ignoresCase(), with: "\n")
        text = text.replacing(/<[^>]*>/, with: "")
        text = text.replacing(/&nbsp;?/.ignoresCase(), with: " ")
        text = text.replacing("&amp;", with: "&")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The subject and catalog number of a course row: four cells, a subject
    /// in capitals and a catalog number.
    private static func courseKey(of row: Row) -> (subject: String, catalog: String)? {
        guard row.width == 4, let subject = row.cells[0], let catalog = row.cells[1],
            subject.wholeMatch(of: /[A-Z]{2,8}/) != nil, catalog.wholeMatch(of: /[0-9]{1,4}[A-Z]?/) != nil
        else { return nil }
        return (subject, catalog)
    }

    // MARK: - Sections

    /// The columns a section row is read by.
    struct Columns {
        static let minimumWidth = 3
        let classNumber: Int
        let componentSection: Int
        let time: Int

        /// The columns of a section table's header, or nil for another
        /// header (the course table's). A header that names "Comp Sec" but
        /// lacks one of the other two is a page change.
        init?(header cells: [Int: String]) throws(UWScheduleError) {
            func column(_ name: String) -> Int? {
                cells.first { Columns.normalized($0.value) == name }?.key
            }
            guard let componentSection = column("comp sec") else { return nil }
            guard let classNumber = column("class") else {
                throw .unrecognizedPage("the class table has no Class column")
            }
            guard let time = column("time days/date") else {
                throw .unrecognizedPage("the class table has no Time Days/Date column")
            }
            self.classNumber = classNumber
            self.componentSection = componentSection
            self.time = time
        }

        /// Lower case, with each run of whitespace one space.
        static func normalized(_ text: String) -> String {
            text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
    }

    /// Adds a section row as a new section, or a continuation or reserve
    /// row's meeting to the section above it.
    private static func read(
        _ row: Row, columns: Columns, year: Int, into sections: inout [UWClassSection]
    ) throws(UWScheduleError) {
        let classCell = row.cells[columns.classNumber] ?? ""
        if let number = Int(classCell) {
            guard let compSec = row.cells[columns.componentSection],
                let match = compSec.wholeMatch(of: /([A-Z]{3})\s+([0-9A-Z]{3})/)
            else {
                throw .unrecognizedPage("class \(number) has no component and section")
            }
            let label = "\(match.output.1) \(match.output.2)"
            var section = UWClassSection(
                classNumber: number, component: String(match.output.1), section: String(match.output.2),
                meetings: [])
            if let meeting = try meeting(in: row.cells[columns.time], section: label, year: year) {
                section.meetings.append(meeting)
            }
            sections.append(section)
            return
        }
        // A continuation or reserve row: only its time cell is read.
        guard var last = sections.popLast() else { return }
        let label = "\(last.component) \(last.section)"
        if let meeting = try meeting(in: row.cells[columns.time], section: label, year: year),
            !last.meetings.contains(meeting)
        {
            last.meetings.append(meeting)
        }
        sections.append(last)
    }

    /// The cell texts that list no meeting.
    private static let noMeetingCells: Set<String> = ["", "tba", "closed section", "cancelled section"]

    /// The meeting a time cell lists, or nil for a cell with none (blank,
    /// TBA, a closed section). Any other text is a page change.
    static func meeting(in cell: String?, section: String, year: Int) throws(UWScheduleError) -> UWClassMeeting? {
        // Local, not statics: the inferred types are tuples too large to name.
        let timeCell = /(\d{1,2}):(\d{2})-(\d{1,2}):(\d{2})([A-Za-z]+)/
        let dateRange = /(\d{2})\/(\d{2})-(\d{2})\/(\d{2})/
        let text = cell ?? ""
        if noMeetingCells.contains(Columns.normalized(text)) { return nil }
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard let first = lines.first, lines.count <= 2,
            let match = first.wholeMatch(of: timeCell),
            let days = UWWeekday.days(from: String(match.output.5)),
            let startHour = Int(match.output.1), let startMinute = Int(match.output.2),
            let endHour = Int(match.output.3), let endMinute = Int(match.output.4),
            (1...12).contains(startHour), (1...12).contains(endHour), startMinute < 60, endMinute < 60
        else {
            throw .unrecognizedTime(cell: text.replacing("\n", with: " "), section: section)
        }
        let start = clockMinute(hour: startHour, minute: startMinute)
        var end = clockMinute(hour: endHour, minute: endMinute)
        if end <= start { end += 12 * 60 }
        var meeting = UWClassMeeting(days: days, startMinute: start, endMinute: end)
        if lines.count == 2 {
            guard let dates = lines[1].wholeMatch(of: dateRange),
                let firstDate = isoDate(year: year, month: dates.output.1, day: dates.output.2),
                let lastDate = isoDate(year: year, month: dates.output.3, day: dates.output.4)
            else {
                throw .unrecognizedTime(cell: text.replacing("\n", with: " "), section: section)
            }
            meeting.firstDate = firstDate
            meeting.lastDate = lastDate
        }
        return meeting
    }

    /// Minutes after midnight for a printed hour with no AM or PM: an hour
    /// before 8 is afternoon, and 12 is noon.
    static func clockMinute(hour: Int, minute: Int) -> Int {
        let hour24 = hour < 8 ? hour + 12 : hour
        return hour24 * 60 + minute
    }

    private static func isoDate(year: Int, month: Substring, day: Substring) -> String? {
        guard let month = Int(month), let day = Int(day), (1...12).contains(month), (1...31).contains(day) else {
            return nil
        }
        func twoDigits(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }
        return "\(year)-\(twoDigits(month))-\(twoDigits(day))"
    }
}
