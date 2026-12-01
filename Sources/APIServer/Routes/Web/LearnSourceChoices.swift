// APIServer/Routes/Web/LearnSourceChoices.swift
//
// The Groups tab's LEARN source picker (docs/lab-groups.md, "The source
// picker"): the course's LEARN Sections and each of its LEARN group
// categories, read from LEARN when the instructor asks, so loading the tab
// never calls LEARN.

struct LearnSourceChoices: Sendable {
    /// One LEARN group category.
    struct Category: Sendable {
        let id: String
        let name: String
    }

    /// The course's group categories, in LEARN's order.
    let categories: [Category]
    /// The radio value checked when the picker opens: the set's current
    /// LEARN source, or the Sections for a manual set.
    let selectedValue: String
    /// True when choosing replaces groups the course already has, so the
    /// form confirms first.
    let replacesGroups: Bool

    /// The radio value for the LEARN Sections.
    static let sectionsValue = CourseGroupSource.learnSections.rawValue

    /// The radio value for one group category: the source and its D2L ID.
    static func value(forCategoryID id: String) -> String {
        "\(CourseGroupSource.learnGroups.rawValue):\(id)"
    }

    /// The category ID in a radio value, or nil when the value names no
    /// category.
    static func categoryID(in value: String) -> String? {
        let prefix = "\(CourseGroupSource.learnGroups.rawValue):"
        guard value.hasPrefix(prefix) else { return nil }
        let id = String(value.dropFirst(prefix.count))
        return id.isEmpty ? nil : id
    }
}
