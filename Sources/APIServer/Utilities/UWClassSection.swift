// APIServer/Utilities/UWClassSection.swift
//
// One class section of a course in UW's Schedule of Classes, as
// `UWScheduleParser` reads it: its class number, its component and section
// ("LAB", "103") and when it meets. The page also lists a building and room
// column. Chickadee never reads it: UW removed rooms from public data on
// purpose, for campus safety (docs/lab-groups.md, "Lab times").

/// A day a class meets, by the letter the Schedule of Classes prints.
enum UWWeekday: String, Sendable, CaseIterable, Codable {
    case monday = "M"
    case tuesday = "T"
    case wednesday = "W"
    case thursday = "Th"
    case friday = "F"
    case saturday = "S"
    case sunday = "U"

    /// "Mon".
    var shortName: String {
        switch self {
        case .monday: "Mon"
        case .tuesday: "Tue"
        case .wednesday: "Wed"
        case .thursday: "Thu"
        case .friday: "Fri"
        case .saturday: "Sat"
        case .sunday: "Sun"
        }
    }

    /// The days that `letters` names, in order, or nil when any part of it is
    /// not a day letter. "TTh" is Tuesday and Thursday: "Th" is read before
    /// "T".
    static func days(from letters: String) -> [UWWeekday]? {
        var days: [UWWeekday] = []
        var rest = Substring(letters)
        while !rest.isEmpty {
            if rest.hasPrefix("Th") {
                days.append(.thursday)
                rest = rest.dropFirst(2)
                continue
            }
            guard let day = UWWeekday(rawValue: String(rest.prefix(1))) else { return nil }
            days.append(day)
            rest = rest.dropFirst()
        }
        return days.isEmpty ? nil : days
    }

    /// The letters for `days`, as the page prints them: "TTh".
    static func letters(for days: [UWWeekday]) -> String {
        days.map(\.rawValue).joined()
    }
}

/// When a class section meets: days, a time, and the dates when the page
/// lists them (a section that meets on some weeks only lists one row per
/// date).
struct UWClassMeeting: Sendable, Equatable {
    let days: [UWWeekday]
    /// Minutes after midnight, on a 24-hour clock.
    let startMinute: Int
    let endMinute: Int
    /// "2027-01-12", or nil when the row lists no dates.
    var firstDate: String?
    var lastDate: String?
}

/// One class section of the course.
struct UWClassSection: Sendable, Equatable {
    /// Quest's class number, for example 3020.
    let classNumber: Int
    /// "LAB".
    let component: String
    /// "103".
    let section: String
    /// Empty when the page lists no time (TBA, or an online section).
    var meetings: [UWClassMeeting]
}
