// APIServer/BrightSpace/LearnClasslistImport.swift
//
// Which members of a LEARN classlist the "Import students from LEARN" action
// enrols. The classlist lists everyone enrolled in the org unit whom the
// caller may see: students, and also instructors, TAs and other staff. Only a
// member whose displayed role is Student is a candidate. A member with any
// other role, or with no displayed role (D2L sends an empty
// `ClasslistRoleDisplayName` for a hidden role, such as the API role the
// `sphs-dev` service account holds), is left out. The rule fails closed: a
// LEARN that names its student role differently imports nobody, and the
// action says so, rather than enrolling staff as students.
//
// The enrolment itself is `enrollUsernamesInCourse`, the path the username and
// CSV enrolment use. Nothing here writes.

import Foundation

/// A LEARN classlist split into the usernames to enrol and the members left out.
struct LearnClasslistImport: Equatable, Sendable {
    /// Usernames of the classlist's students, in classlist order, without
    /// duplicates. Each is trimmed and stripped of the `#` prefix that LEARN
    /// exports carry, as the CSV path does (`learnUsername(fromCell:)`).
    let studentUsernames: [String]
    /// Students whose classlist row has no username, or only a LEARN test
    /// account name, so there is nothing to enrol them by.
    let skippedNoUsername: Int
    /// Members whose role is not Student: staff, and hidden roles.
    let notStudentRole: Int

    /// The role name that marks a student, compared after trimming and
    /// lowercasing. LEARN's classlist shows the role as "Student".
    static let studentRoleName = "student"

    init(classlist: [BrightSpaceClasslistEntry]) {
        var usernames: [String] = []
        var seen = Set<String>()
        var noUsername = 0
        var notStudent = 0
        for entry in classlist {
            guard Self.isStudent(entry) else {
                notStudent += 1
                continue
            }
            guard let raw = entry.username?.trimmingCharacters(in: .whitespacesAndNewlines),
                let username = learnUsername(fromCell: raw)
            else {
                noUsername += 1
                continue
            }
            if seen.insert(username).inserted { usernames.append(username) }
        }
        self.studentUsernames = usernames
        self.skippedNoUsername = noUsername
        self.notStudentRole = notStudent
    }

    /// True only for a member whose displayed classlist role is Student.
    static func isStudent(_ entry: BrightSpaceClasslistEntry) -> Bool {
        guard let role = entry.classlistRole else { return false }
        return BrightSpaceIdentityIndex.normalize(role) == studentRoleName
    }
}
