// APIServer/Routes/Web/GroupSetPanel.swift
//
// The Groups tab's view of one group set (docs/lab-groups.md, slice 1), with
// each group's roster and its pending students ("Pending students").

struct GroupSetPanel: Sendable {
    /// One person on a group's roster: an enrolled member, or a pending
    /// student whose LEARN group the sync recorded.
    struct RosterEntry: Sendable {
        /// The name the Students tab shows: the display name, or the username
        /// for a pending student.
        let name: String
        let username: String
        /// The student number, when the account has one. Nil for a pending
        /// student, whose pre-enrolment holds only a username.
        var studentNumber: String?
        /// True for a pre-enrolment that has not signed in yet.
        var isPending = false
    }

    /// One group with its number of enrolled students.
    struct Row: Sendable {
        let id: String
        let name: String
        let memberCount: Int
        /// Pending students whom LEARN puts in this group.
        var pendingCount = 0
        /// Enrolled members first, then pending students, each by name.
        var roster: [RosterEntry] = []
        /// When the group meets, from UW's Schedule of Classes: "Fri
        /// 2:30–4:20 PM". Nil when no fetch matched it (docs/lab-groups.md,
        /// "Lab times").
        var labTimes: String?
        /// The dates of a lab that meets on some weeks only, or nil.
        var labDates: String?

        /// "24 students", or "12 students · 30 pending".
        var countText: String {
            let members = memberCount == 1 ? "1 student" : "\(memberCount) students"
            return pendingCount > 0 ? "\(members) · \(pendingCount) pending" : members
        }
    }

    let id: String
    let name: String
    /// True for a manual set, the only kind Chickadee edits.
    let isManual: Bool
    /// Where the groups come from, or nil for a source this build does not
    /// know.
    var source: CourseGroupSource?
    /// When the LEARN sync last read a synced set, or nil before it has: as
    /// text, and as ISO 8601 for the relative time.
    var lastSyncedText: String?
    var lastSyncedISO: String?
    let groups: [Row]
    /// Enrolled students, and those of them in no group of the set.
    let studentCount: Int
    let ungroupedCount: Int
    /// Pending students whom LEARN puts in a group of the set.
    var pendingPlacedCount = 0
    /// When the lab times were last read, as text and as ISO 8601, or nil
    /// before they have been.
    var labTimesFetchedText: String?
    var labTimesFetchedISO: String?
    /// Why the last read of the lab times failed, or nil.
    var labTimesError: String?
}
