// APIServer/Views/TimeZoneNote.swift
//
// The note under a date-and-time input (UI audit #3424, finding 10). A
// `datetime-local` input carries no zone, and the server reads every one in
// America/Toronto, so the form says so once under the inputs.

import Elementary

struct TimeZoneNote: HTML {
    var body: some HTML {
        p(.class("field-note field-note--muted")) { "Times are in America/Toronto." }
    }
}
