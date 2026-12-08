// Tests/APITests/Groups/GroupRosterCSVTests.swift
//
// Reading a CSV file of students and their groups (docs/lab-groups.md,
// slice 1): the two accepted shapes, and the files that are refused.

import Foundation
import Testing

@testable import APIServer

@Suite struct GroupRosterCSVTests {

    private func parse(_ text: String) throws -> GroupRosterCSV.Parsed {
        try GroupRosterCSV.parse(Data(text.utf8))
    }

    private func refusal(_ text: String) -> CourseGroupError? {
        do {
            _ = try parse(text)
            return nil
        } catch let error as CourseGroupError {
            return error
        } catch {
            return nil
        }
    }

    @Test func readsTwoColumnsWithNoHeader() throws {
        let parsed = try parse("ada,Lab 101\nalan,Lab 102\n")
        #expect(parsed.groupByUsername == ["ada": "Lab 101", "alan": "Lab 102"])
        #expect(parsed.usernames == ["ada", "alan"])
    }

    /// The LEARN Groups export: a header row, the columns in another order,
    /// quoted cells, a "Group Category Name" column that must not be read as
    /// the group, the `#` LEARN writes before a username, and a LEARN test
    /// account, which is skipped as the enrol CSV skips it.
    @Test func readsTheLEARNGroupsExport() throws {
        let text = """
            Group Category Name,Group Name,Group Code,Username,Org Defined ID,"Last Name, First"\r
            Lab sections,Lab 101,L101,#ada,20001234,"Lovelace, Ada"\r
            Lab sections,Lab 102,L102,ALAN,20005678,"Turing, Alan"\r
            Lab sections,Lab 102,L102,#174667.teststudent1,0,"Test, Student"\r

            """
        let parsed = try parse(text)
        #expect(parsed.groupByUsername == ["ada": "Lab 101", "alan": "Lab 102"])
    }

    @Test func ignoresAByteOrderMark() throws {
        let parsed = try parse("\u{FEFF}username,group\nada,Lab 101\n")
        #expect(parsed.groupByUsername == ["ada": "Lab 101"])
    }

    @Test func aBlankGroupPutsTheStudentInNoGroup() throws {
        let parsed = try parse("username,group\nada,Lab 101\nalan,\n")
        #expect(parsed.groupByUsername == ["ada": "Lab 101"])
        #expect(parsed.usernames == ["ada", "alan"])
    }

    @Test func theSameGroupTwiceIsOneRow() throws {
        let parsed = try parse("ada,Lab 101\nADA,lab 101\n")
        #expect(parsed.groupByUsername == ["ada": "Lab 101"])
    }

    @Test func aStudentInTwoGroupsIsRefused() {
        #expect(refusal("ada,Lab 101\nalan,Lab 101\nada,Lab 102\n") == .conflictingRows(usernames: ["ada"]))
    }

    @Test func aHeaderWithNoGroupColumnIsRefused() {
        #expect(refusal("username,email\nada,ada@example.com\n") == .missingColumns)
    }

    @Test func oneColumnWithNoHeaderIsRefused() {
        #expect(refusal("ada\nalan\n") == .missingColumns)
    }

    @Test func anEmptyFileIsRefused() {
        #expect(refusal("\n\n") == .emptyFile)
        #expect(refusal("username,group\n") == .emptyFile)
    }

    /// The Groups tab shows the refusal's sentence, so each one must tell the
    /// instructor what to fix. A conflict names the students, and at most ten.
    @Test func eachRefusalSaysWhatToFix() throws {
        let rows = (1...12).map { "s\($0),Lab 101\ns\($0),Lab 102" }.joined(separator: "\n")
        let conflict = try #require(refusal(rows))
        #expect(conflict == .conflictingRows(usernames: (1...10).map { "s\($0)" }))
        #expect(
            conflict.description
                == "The file puts these students in two groups: s1, s2, s3, s4, s5, s6, s7, s8, s9, s10.")
        #expect(refusal("\n")?.description == "The file has no rows.")
        #expect(refusal("ada\n")?.description == "The file needs a username column and a group column.")
        #expect(CourseGroupError.unreadableFile.description == "The file is not a readable CSV file.")
    }

    /// A group name longer than a stored group name can be is cut, not refused:
    /// a LEARN export is not the instructor's to edit.
    @Test func aLongGroupNameIsCutToTheLimit() throws {
        let long = String(repeating: "x", count: CourseGroupStore.nameLimit + 5)
        let parsed = try parse("ada,\(long)\n")
        #expect(parsed.groupByUsername["ada"]?.count == CourseGroupStore.nameLimit)
    }
}
