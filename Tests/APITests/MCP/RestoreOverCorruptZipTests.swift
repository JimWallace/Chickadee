// Tests/APITests/MCP/RestoreOverCorruptZipTests.swift
//
// A live setup zip that `unzip` cannot read (here, 0 bytes) makes the version
// snapshot throw rather than read as empty (CorruptSetupZipTests). Restore is
// the repair for that damage, so restore_assignment_version and
// get_assignment_version must still work over it.
//
// `.serialized`: the suite touches the database and spawns zip subprocesses.

import Core
import Fluent
import Foundation
import Testing
import Vapor

@testable import APIServer

@Suite(.serialized, .timeLimit(.minutes(3)))
final class RestoreOverCorruptZipTests {
    let app: Application

    init() async throws {
        self.app = try await makeTestApp(prefix: "chickadee-vcorrupt")
    }

    private static let manifest = """
        {"schemaVersion":1,"testSuites":[\
        {"tier":"public","script":"test_a.sh","points":1}\
        ],"timeLimitSeconds":10}
        """

    /// A published assignment with one recorded version, whose live zip is
    /// then truncated to 0 bytes.
    private func damagedFixture(on app: Application) async throws -> (APIAssignment, APITestSetup) {
        let course = try await makeTestCourse(on: app, code: "VC", name: "Corrupt")
        let courseID = try course.requireID()
        let user = try await makeTestUser(on: app, username: "vc_inst", role: "instructor")
        try await makeTestEnrollment(on: app, userID: user.requireID(), courseID: courseID)

        let setupID = "vc_setup"
        try await makeTestSetup(on: app, id: setupID, courseID: courseID, manifest: Self.manifest)
        try await writeZipFixture(
            at: app.testSetupsDirectory + setupID + ".zip", entries: [("test_a.sh", "exit 0\n")])
        let assignment = try await makeTestAssignment(
            on: app, testSetupID: setupID, courseID: courseID, title: "VC Lab")
        let setup = try #require(try await APITestSetup.find(setupID, on: app.db))

        _ = try await AssignmentVersionStore.record(
            setup: setup,
            request: AssignmentVersionRequest(origin: AssignmentVersionOrigin.baseline),
            testSetupsDirectory: app.testSetupsDirectory,
            on: app.db)

        try Data().write(to: URL(fileURLWithPath: setup.zipPath))
        return (assignment, setup)
    }

    @Test func restoreRepairsAZeroByteLiveZip() async throws {
        try await withApp(app) { app in
            let (assignment, setup) = try await damagedFixture(on: app)

            let output = try await RestoreAssignmentVersionTool().execute(
                RestoreAssignmentVersionTool.Input(assignmentPublicID: assignment.publicID, version: 1),
                mcpContext(app, subject: "vc_inst"))

            #expect(output.alreadyCurrent == false)
            let live = try #require(try await APITestSetup.find(setup.id ?? "", on: app.db))
            let entries = try await listZipEntriesStrictly(zipPath: live.zipPath)
            #expect(entries == ["test_a.sh"])
        }
    }

    @Test func aVersionStaysReadableOverAZeroByteLiveZip() async throws {
        try await withApp(app) { app in
            let (assignment, _) = try await damagedFixture(on: app)

            let output = try await GetAssignmentVersionTool().execute(
                GetAssignmentVersionTool.Input(
                    assignmentPublicID: assignment.publicID, version: 1, path: "test_a.sh", maxBytes: nil),
                mcpContext(app, subject: "vc_inst"))

            #expect(output.files.map(\.path) == ["test_a.sh"])
            #expect(output.files.map(\.differsFromCurrent) == [true])
            #expect(output.content == "exit 0\n")
        }
    }
}
