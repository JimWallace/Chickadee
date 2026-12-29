// APIServer/Utilities/UWScheduleQuery.swift
//
// One lookup in UW's public Schedule of Classes (docs/lab-groups.md, "Lab
// times"): a course's subject and catalog number in one term, at one level.
// The page is `salook.pl` on classes.uwaterloo.ca, which needs no key. The
// term code is Quest's: 1, the last two digits of the year (counted from
// 1900, so 2027 is 127), and the month the term starts in (1, 5 or 9). Winter
// 2027 is 1271.

import Core
import Foundation

/// What to ask UW's Schedule of Classes for.
struct UWScheduleQuery: Sendable, Equatable {
    /// The host that serves the Schedule of Classes. The fetcher trusts the
    /// bundled intermediate certificate for this host only.
    static let host = "classes.uwaterloo.ca"

    /// The two levels the page lists. The undergraduate level is read first.
    enum Level: String, Sendable, CaseIterable {
        case undergraduate = "under"
        case graduate = "grad"
    }

    /// "HLTH".
    let subject: String
    /// "230", or "221L".
    let catalog: String
    /// The Quest term code, 1271 for Winter 2027.
    let termCode: Int
    /// The calendar year of the term, for the dates a meeting lists.
    let year: Int

    /// The query for a course code such as "HLTH230" or "HLTH 230" in `term`,
    /// or nil when the code is not a subject followed by a catalog number.
    init?(courseCode: String, term: AcademicTerm) {
        let trimmed = courseCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = trimmed.wholeMatch(of: /([A-Za-z]{2,8})\s*([0-9]{1,4}[A-Za-z]?)/) else { return nil }
        subject = String(match.output.1).uppercased()
        catalog = String(match.output.2).uppercased()
        termCode = Self.termCode(for: term)
        year = term.year
    }

    /// 1271 for Winter 2027, 1275 for Spring 2027, 1269 for Fall 2026.
    static func termCode(for term: AcademicTerm) -> Int {
        (term.year - 1900) * 10 + term.season.startMonth
    }

    /// The page's address at `level`. Every value is letters and digits, so
    /// none needs escaping.
    func url(level: Level) -> String {
        "https://\(Self.host)/cgi-bin/cgiwrap/infocour/salook.pl"
            + "?level=\(level.rawValue)&sess=\(termCode)&subject=\(subject)&cournum=\(catalog)"
    }

    /// "HLTH 230".
    var courseText: String { "\(subject) \(catalog)" }
}
