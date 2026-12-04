// APIServer/Utilities/LabMeetingText.swift
//
// The words for when a lab meets (docs/lab-groups.md, "Lab times"):
// "Fri 2:30–4:20 PM", or "Mon 2:30–5:20 PM, 6 dates" for a lab that meets on
// some weeks only, whose dates `dates` lists. Never a room: Chickadee does not
// read or store one.

import Foundation

enum LabMeetingText {
    /// One line for every meeting pattern, or nil for none. Rows that share
    /// days and a time (one row per date) are one pattern.
    static func summary(_ meetings: [UWClassMeeting]) -> String? {
        let parts = patterns(meetings).map { pattern -> String in
            let time = "\(dayText(pattern.days)) \(timeRange(pattern.startMinute, pattern.endMinute))"
            switch pattern.dated.count {
            case 0: return time
            case 1: return "\(time), \(dateSpanText(pattern.dated[0]))"
            default: return "\(time), \(pattern.dated.count) dates"
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "; ")
    }

    /// The dates of the meetings that list them, in order: "Jan 11, Jan 25,
    /// Feb 8". Nil when no meeting lists a date.
    static func dates(_ meetings: [UWClassMeeting]) -> String? {
        let spans = meetings.compactMap(span).sorted { $0.first < $1.first }
        guard !spans.isEmpty else { return nil }
        var seen: Set<String> = []
        return
            spans
            .map(dateSpanText)
            .filter { seen.insert($0).inserted }
            .joined(separator: ", ")
    }

    // MARK: - Parts

    private struct Pattern {
        let days: [UWWeekday]
        let startMinute: Int
        let endMinute: Int
        var dated: [(first: String, last: String)] = []
    }

    private static func patterns(_ meetings: [UWClassMeeting]) -> [Pattern] {
        var patterns: [Pattern] = []
        for meeting in meetings {
            let index = patterns.firstIndex {
                $0.days == meeting.days && $0.startMinute == meeting.startMinute && $0.endMinute == meeting.endMinute
            }
            if let index {
                if let span = span(meeting) { patterns[index].dated.append(span) }
            } else {
                var pattern = Pattern(
                    days: meeting.days, startMinute: meeting.startMinute, endMinute: meeting.endMinute)
                if let span = span(meeting) { pattern.dated.append(span) }
                patterns.append(pattern)
            }
        }
        return patterns
    }

    private static func span(_ meeting: UWClassMeeting) -> (first: String, last: String)? {
        guard let first = meeting.firstDate else { return nil }
        return (first, meeting.lastDate ?? first)
    }

    /// "Tue, Thu".
    static func dayText(_ days: [UWWeekday]) -> String {
        days.map(\.shortName).joined(separator: ", ")
    }

    /// "2:30–4:20 PM", or "10:30 AM–12:20 PM" across noon.
    static func timeRange(_ start: Int, _ end: Int) -> String {
        let startHalf = half(start)
        let endHalf = half(end)
        if startHalf == endHalf { return "\(clock(start))–\(clock(end)) \(endHalf)" }
        return "\(clock(start)) \(startHalf)–\(clock(end)) \(endHalf)"
    }

    private static func half(_ minute: Int) -> String { (minute / 60) % 24 < 12 ? "AM" : "PM" }

    /// "2:30" for 14:30, "12:20" for 12:20.
    private static func clock(_ minute: Int) -> String {
        let hour = (minute / 60) % 12
        let minutes = minute % 60
        return "\(hour == 0 ? 12 : hour):\(minutes < 10 ? "0" : "")\(minutes)"
    }

    /// "Jan 11", or "Jan 5 to Apr 6" for a range.
    private static func dateSpanText(_ span: (first: String, last: String)) -> String {
        let first = dateText(span.first)
        return span.first == span.last ? first : "\(first) to \(dateText(span.last))"
    }

    private static let monthNames = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    ]

    /// "Jan 11" for "2027-01-11"; the text itself for anything else.
    private static func dateText(_ iso: String) -> String {
        let parts = iso.split(separator: "-")
        guard parts.count == 3, let month = Int(parts[1]), let day = Int(parts[2]), (1...12).contains(month) else {
            return iso
        }
        return "\(monthNames[month - 1]) \(day)"
    }
}
