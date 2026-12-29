// APIServer/Utilities/UWScheduleError.swift
//
// Why lab times could not be read from UW's Schedule of Classes
// (docs/lab-groups.md, "Lab times"). `summary` is the one sentence the Groups
// tab shows; `description` adds the detail for the log. A failure changes no
// stored time: a page that UW redesigns must fail loudly, never blank the
// labs.

enum UWScheduleError: Error, Equatable, CustomStringConvertible {
    /// The course records no term, so there is no term code.
    case noTerm
    /// The course code is not a subject followed by a catalog number.
    case unreadableCourseCode(String)
    /// The request failed: the network, TLS, a status other than 200, or a
    /// body too large.
    case fetchFailed(String)
    /// The page is not the Schedule of Classes as this parser knows it.
    case unrecognizedPage(String)
    /// A section's time cell is in a form the parser does not know.
    case unrecognizedTime(cell: String, section: String)
    /// Neither level lists the course in that term.
    case notListed(course: String, termCode: Int)

    /// One sentence for the Groups tab. The stored times are kept on every
    /// failure, which docs/lab-groups.md says once rather than each banner.
    var summary: String {
        switch self {
        case .noTerm:
            "This course records no term, so its lab times cannot be looked up."
        case .unreadableCourseCode(let code):
            "The course code \(code) is not a subject and a catalog number, such as HLTH230."
        case .fetchFailed:
            "UW's Schedule of Classes could not be read, so the stored lab times are kept."
        case .unrecognizedPage, .unrecognizedTime:
            "UW's Schedule of Classes page has changed, so the stored lab times are kept."
        case .notListed(let course, let termCode):
            "UW's Schedule of Classes lists no \(course) in term \(termCode)."
        }
    }

    /// The summary with the detail, for the log.
    var description: String {
        switch self {
        case .noTerm:
            "This course records no term, so its lab times cannot be looked up. Set the term on the course first."
        case .unreadableCourseCode(let code):
            "The course code \(code) is not a subject and a catalog number, such as HLTH230."
        case .fetchFailed(let reason):
            "UW's Schedule of Classes could not be read (\(reason)). The stored lab times are unchanged."
        case .unrecognizedPage(let reason):
            "UW's Schedule of Classes page has changed (\(reason)). The stored lab times are unchanged."
        case .unrecognizedTime(let cell, let section):
            "UW's Schedule of Classes lists a time for \(section) that Chickadee cannot read (\(cell)). "
                + "The stored lab times are unchanged."
        case .notListed(let course, let termCode):
            "UW's Schedule of Classes lists no \(course) in term \(termCode). The stored lab times are unchanged."
        }
    }

    /// True when the page itself is not what the parser expects: a redesign,
    /// which the log reports as an error, not a warning.
    var isPageChange: Bool {
        switch self {
        case .unrecognizedPage, .unrecognizedTime: true
        case .noTerm, .unreadableCourseCode, .fetchFailed, .notListed: false
        }
    }
}
