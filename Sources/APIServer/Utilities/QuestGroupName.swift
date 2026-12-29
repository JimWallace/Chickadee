// APIServer/Utilities/QuestGroupName.swift
//
// Short names for the LEARN groups and Sections that Quest makes, one per
// class section. Quest names each one `<term>-<SUBJECT>.<catalog>.<section>.
// <n>.<component>`, for example `1271-HLTH.230.101.1.LAB` for HLTH 230 lab
// section 101 in Winter 2027 (docs/lab-groups.md, "The LEARN sync"). The
// Groups tab, the boards and the present page show a lab by name, and in a
// course every part but the section and the component is the same, so the
// LEARN sync names it "Lab 101".

import Foundation

/// Shortens Quest class-section names.
enum QuestGroupName {
    /// The words for the Quest components a lab-style group can be. A code
    /// not listed here keeps its LEARN name.
    static let componentWords: [String: String] = [
        "LAB": "Lab",
        "TUT": "Tutorial",
        "SEM": "Seminar",
        "LEC": "Lecture",
        "TST": "Test",
        "PRA": "Practicum",
        "STU": "Studio",
        "CLN": "Clinic",
        "DIS": "Discussion",
        "WRK": "Workshop",
    ]

    /// "LAB" for "Lab" or "lab": the component a short name's word stands
    /// for, or nil for a word that `componentWords` does not list.
    static func componentCode(forWord word: String) -> String? {
        componentWords.first { $0.value.caseInsensitiveCompare(word) == .orderedSame }?.key
    }

    /// "Lab 101" for `1271-HLTH.230.101.1.LAB`, or nil for a name that is
    /// not a Quest class-section name (a three-digit section) with a known
    /// component. The sync decides whether to use it (`CourseGroupStore`),
    /// since two sections can share a short name.
    static func short(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = trimmed.wholeMatch(of: /\d{4}-[A-Za-z]+\.[0-9A-Za-z]+\.(\d{3})\.\d+\.([A-Za-z]{3})/),
            let word = componentWords[match.output.2.uppercased()]
        else { return nil }
        return "\(word) \(match.output.1)"
    }
}
