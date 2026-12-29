// Tests/APITests/Groups/QuestGroupNameSyncTests.swift
//
// The LEARN group sync names Quest's lab groups "Lab 101": a first sync makes
// them with the short name, a group already synced under the long name is
// renamed in place (same row), a lab made in Chickadee as "Lab 101" takes the
// LEARN group (so does one made under the long name), one other group does
// not stop the labs shortening, and two names that would clash, with each
// other or with a lab the set kept after LEARN dropped it, keep LEARN's names.

import Fluent
import Foundation
import Testing
import VaporTesting

@testable import APIServer

@Suite(.serialized) struct QuestGroupNameSyncTests {

    private static let lab101 = CourseGroupStore.SyncedGroup(externalID: "9101", name: "1271-HLTH.230.101.1.LAB")
    private static let lab102 = CourseGroupStore.SyncedGroup(externalID: "9102", name: "1271-HLTH.230.102.1.LAB")

    /// Makes the course's set read LEARN group category 44.
    private func learnGroupsSet(courseID: UUID, on app: Application) async throws -> APICourseGroupSet {
        let set = try await CourseGroupStore.setSource(.learnGroups, courseID: courseID, on: app.db)
        set.externalID = "44"
        try await set.save(on: app.db)
        return set
    }

    /// A course with a group set reading LEARN group category 44.
    private func syncedSet(on app: Application, code: String) async throws -> APICourseGroupSet {
        let course = try await makeTestCourse(on: app, code: code)
        return try await learnGroupsSet(courseID: try course.requireID(), on: app)
    }

    private func names(_ set: APICourseGroupSet, on app: Application) async throws -> [String: String] {
        let rows = try await CourseGroupStore.groups(inSet: try set.requireID(), on: app.db)
        return Dictionary(uniqueKeysWithValues: rows.compactMap { row in row.externalID.map { ($0, row.name) } })
    }

    @Test func aFirstSyncNamesQuestLabsShort() async throws {
        try await withTestApp { app in
            let set = try await syncedSet(on: app, code: "QGN1")

            _ = try await CourseGroupStore.applySync(
                [Self.lab101, Self.lab102], members: [:], to: set, now: Date(), on: app.db)

            #expect(try await names(set, on: app) == ["9101": "Lab 101", "9102": "Lab 102"])
        }
    }

    @Test func aGroupSyncedUnderTheLongNameIsRenamedInPlace() async throws {
        try await withTestApp { app in
            let set = try await syncedSet(on: app, code: "QGN2")
            let old = APICourseGroup(
                setID: try set.requireID(), name: "1271-HLTH.230.101.1.LAB", sortOrder: 0, externalID: "9101")
            try await old.save(on: app.db)

            let result = try await CourseGroupStore.applySync(
                [Self.lab101], members: [:], to: set, now: Date(), on: app.db)

            #expect(result.renamed == 1)
            let row = try #require(try await APICourseGroup.find(old.id, on: app.db))
            #expect(row.name == "Lab 101")
        }
    }

    @Test func aLabMadeHereUnderTheShortNameTakesTheLearnGroup() async throws {
        try await withTestApp { app in
            let course = try await makeTestCourse(on: app, code: "QGN3")
            let courseID = try course.requireID()
            let made = try await CourseGroupStore.createSet(courseID: courseID, name: "Labs", on: app.db)
            let lab = try await CourseGroupStore.addGroup(named: "Lab 101", to: made, on: app.db)
            let set = try await learnGroupsSet(courseID: courseID, on: app)

            _ = try await CourseGroupStore.applySync([Self.lab101], members: [:], to: set, now: Date(), on: app.db)

            let rows = try await CourseGroupStore.groups(inSet: try set.requireID(), on: app.db)
            #expect(rows.map(\.id) == [lab.id], "no second Lab 101")
            #expect(rows.first?.externalID == "9101")
        }
    }

    @Test func aBatchThatCannotShortenApartKeepsLearnNames() async throws {
        try await withTestApp { app in
            let set = try await syncedSet(on: app, code: "QGN4")
            let crossListed = CourseGroupStore.SyncedGroup(externalID: "9201", name: "1271-HLTH.630.101.1.LAB")

            _ = try await CourseGroupStore.applySync(
                [Self.lab101, crossListed], members: [:], to: set, now: Date(), on: app.db)

            #expect(
                try await names(set, on: app)
                    == ["9101": "1271-HLTH.230.101.1.LAB", "9201": "1271-HLTH.630.101.1.LAB"])
        }
    }

    @Test func oneOtherGroupDoesNotStopTheQuestLabsShortening() async throws {
        try await withTestApp { app in
            let set = try await syncedSet(on: app, code: "QGN5")
            let makeUp = CourseGroupStore.SyncedGroup(externalID: "9300", name: "Make-up lab")

            _ = try await CourseGroupStore.applySync(
                [Self.lab101, Self.lab102, makeUp], members: [:], to: set, now: Date(), on: app.db)

            #expect(try await names(set, on: app) == ["9101": "Lab 101", "9102": "Lab 102", "9300": "Make-up lab"])
        }
    }

    @Test func aLabKeptAfterLearnDroppedItKeepsItsNameToItself() async throws {
        try await withTestApp { app in
            let set = try await syncedSet(on: app, code: "QGN6")
            // An old Lab 101 that LEARN no longer lists, kept because it held a
            // session: a new section 101 must not take the same name.
            let kept = APICourseGroup(setID: try set.requireID(), name: "Lab 101", sortOrder: 0, externalID: "8101")
            try await kept.save(on: app.db)
            let setupID = "qgn6_setup"
            let courseID = set.courseID
            try await makeTestSetup(on: app, id: setupID, courseID: courseID)
            let assignment = try await makeTestAssignment(on: app, testSetupID: setupID, courseID: courseID)
            _ = try await ActivitySessionStore.open(
                assignmentID: try assignment.requireID(), groupID: try kept.requireID(), by: nil, now: Date(),
                on: app.db)

            _ = try await CourseGroupStore.applySync([Self.lab101], members: [:], to: set, now: Date(), on: app.db)

            let rows = try await names(set, on: app)
            #expect(rows["8101"] == "Lab 101")
            #expect(rows["9101"] == "1271-HLTH.230.101.1.LAB")
        }
    }

    @Test func aLabMadeHereUnderTheLongNameStillTakesTheLearnGroup() async throws {
        try await withTestApp { app in
            let course = try await makeTestCourse(on: app, code: "QGN7")
            let courseID = try course.requireID()
            let made = try await CourseGroupStore.createSet(courseID: courseID, name: "Labs", on: app.db)
            let lab = try await CourseGroupStore.addGroup(named: "1271-HLTH.230.101.1.LAB", to: made, on: app.db)
            let set = try await learnGroupsSet(courseID: courseID, on: app)

            _ = try await CourseGroupStore.applySync([Self.lab101], members: [:], to: set, now: Date(), on: app.db)

            let rows = try await CourseGroupStore.groups(inSet: try set.requireID(), on: app.db)
            #expect(rows.map(\.id) == [lab.id], "no second lab")
            #expect(rows.first?.name == "Lab 101")
        }
    }
}
