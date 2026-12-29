// Tests/APITests/Groups/QuestGroupNameTests.swift
//
// Quest's class-section names shortened for the LEARN group sync: the
// section number and the component word survive, and a name that is not
// Quest's, or has a component the table does not know, keeps its LEARN name.
// `QuestGroupNameSyncTests` pins when the sync uses the short name.

import Testing

@testable import APIServer

@Suite struct QuestGroupNameTests {

    @Test(arguments: [
        ("1271-HLTH.230.101.1.LAB", "Lab 101"),
        ("1271-HLTH.230.105.1.LAB", "Lab 105"),
        ("1269-CS.135.201.1.TUT", "Tutorial 201"),
        ("1271-PHIL.145A.001.1.SEM", "Seminar 001"),
        ("  1271-HLTH.230.102.1.lab  ", "Lab 102"),
    ])
    func aQuestNameShortens(name: String, short: String) {
        #expect(QuestGroupName.short(name) == short)
    }

    @Test(arguments: [
        "Lab 101",
        "Make-up lab",
        "1271-HLTH.230.101.1.XYZ",
        "1271-HLTH.230.1011.1.LAB",
        "HLTH.230.101.1.LAB",
        "",
    ])
    func anotherNameKeepsItsLearnName(name: String) {
        #expect(QuestGroupName.short(name) == nil)
    }
}
