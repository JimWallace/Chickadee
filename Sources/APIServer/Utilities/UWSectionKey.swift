// APIServer/Utilities/UWSectionKey.swift
//
// Which class section a lab group is (docs/lab-groups.md, "Lab times"): the
// component and section that its name gives. "Lab 101" is LAB 101, as the
// LEARN sync shortens Quest's names (`QuestGroupName`). A group that LEARN
// names in full, `1271-HLTH.230.101.1.LAB`, is LAB 101 when its subject and
// catalog are the course's; a cross-listed section of another course is not.
// Any other name matches no section, and its group shows no time.

import Foundation

struct UWSectionKey: Hashable, Sendable {
    /// "LAB".
    let component: String
    /// "101".
    let section: String

    init(component: String, section: String) {
        self.component = component.uppercased()
        self.section = section.uppercased()
    }

    /// The section a group named `groupName` is, in the course `subject`
    /// `catalog`, or nil when the name names none.
    init?(groupName: String, subject: String, catalog: String) {
        let name = groupName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let short = name.wholeMatch(of: /([A-Za-z]+)\s+(\d{3})/),
            let code = QuestGroupName.componentCode(forWord: String(short.output.1))
        {
            self.init(component: code, section: String(short.output.2))
            return
        }
        guard let full = name.wholeMatch(of: /\d{4}-([A-Za-z]+)\.([0-9A-Za-z]+)\.(\d{3})\.\d+\.([A-Za-z]{3})/),
            full.output.1.uppercased() == subject.uppercased(),
            full.output.2.uppercased() == catalog.uppercased()
        else { return nil }
        self.init(component: String(full.output.4), section: String(full.output.3))
    }

    /// The key of a parsed section.
    init(_ section: UWClassSection) {
        self.init(component: section.component, section: section.section)
    }
}
