// APIServer/Models/APICourseGroupMeeting.swift
//
// One time a lab group meets, read from UW's public Schedule of Classes
// (docs/lab-groups.md, "Lab times"): days, a start and an end, and the dates
// when the page lists them. A group has one row per meeting, and the fetch
// replaces them all at once. There is no room column, and there must never
// be one: UW removed rooms from public data on purpose, for campus safety.
// Rows follow their group on delete.

import Fluent
import Vapor

final class APICourseGroupMeeting: Model, Content, @unchecked Sendable {
    // @unchecked Sendable: Fluent's property wrappers are what the compiler cannot check.
    static let schema = "course_group_meetings"

    @ID(key: .id)
    var id: UUID?

    @Field(key: "group_id")
    var groupID: UUID

    /// The order the page lists the meetings in.
    @Field(key: "sort_order")
    var sortOrder: Int

    /// The day letters as the page prints them: "F", "TTh". Read through
    /// `meeting`.
    @Field(key: "days")
    var days: String

    /// Minutes after midnight, on a 24-hour clock.
    @Field(key: "start_minute")
    var startMinute: Int

    @Field(key: "end_minute")
    var endMinute: Int

    /// "2027-01-12": the first date of a meeting the page lists by date, or
    /// nil for a weekly one. An ISO date as text, so no time zone can move it.
    @OptionalField(key: "first_date")
    var firstDate: String?

    @OptionalField(key: "last_date")
    var lastDate: String?

    init() {}

    init(id: UUID? = nil, groupID: UUID, sortOrder: Int, meeting: UWClassMeeting) {
        self.id = id
        self.groupID = groupID
        self.sortOrder = sortOrder
        self.days = UWWeekday.letters(for: meeting.days)
        self.startMinute = meeting.startMinute
        self.endMinute = meeting.endMinute
        self.firstDate = meeting.firstDate
        self.lastDate = meeting.lastDate
    }
}

extension APICourseGroupMeeting {
    /// The stored meeting, or nil for day letters this build cannot read.
    var meeting: UWClassMeeting? {
        guard let days = UWWeekday.days(from: days) else { return nil }
        return UWClassMeeting(
            days: days, startMinute: startMinute, endMinute: endMinute, firstDate: firstDate, lastDate: lastDate)
    }
}
