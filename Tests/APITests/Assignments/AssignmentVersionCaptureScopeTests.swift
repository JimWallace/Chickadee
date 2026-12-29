// The one version-capture scope that the web middleware and the MCP dispatcher
// share (#2259, item 4).
//
// Each side used to have its own copy of the scope and of the record loop. The
// end-to-end wiring of each side is pinned in `AssignmentVersionCaptureTests`.
// These tests pin the shared steps themselves: `begin` seeds a baseline and
// registers the setup, and `recordRegistered` snapshots each registered setup
// with the caller's origin and then leaves the scope empty.
//
// `.serialized`: the fixture writes a zip, and zip subprocesses race under
// within-suite parallelism (see `AssignmentVersionCaptureTests`).

import ChickadeeTestSupport
import Core
import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import APIServer

@Suite(.serialized, .timeLimit(.minutes(3))) final class AssignmentVersionCaptureScopeTests {

    let app: Application

    init() async throws {
        self.app = try await makeTestApp(prefix: "chickadee-vscope")
    }

    /// A setup with one test script, a published assignment and no version
    /// history. The store records only a setup that has an assignment.
    private func makeSetup() async throws -> APITestSetup {
        let courseID = UUID()
        try await APICourse(
            id: courseID, code: "VSCOPE\(UUID().uuidString.prefix(6))", name: "Scope",
            enrollmentMode: .auto
        ).save(on: app.db)
        let setupID = "vscope_\(UUID().uuidString.prefix(8))"
        let zipPath = app.testSetupsDirectory + setupID + ".zip"
        try await writeZipFixture(at: zipPath, entries: [(".placeholder", "x"), ("publictest_a.py", "a\n")])
        let manifest = try makeWorkerManifestJSON(
            testSuites: [
                ConfiguredSuiteEntry(
                    script: "publictest_a.py", tier: "public", order: 1, dependsOn: [], points: 1,
                    displayName: nil)
            ],
            includeMakefile: false, language: nil)
        let setup = APITestSetup(id: setupID, manifest: manifest, zipPath: zipPath, courseID: courseID)
        try await setup.save(on: app.db)
        try await APIAssignment(
            testSetupID: setupID, title: "Scope lab", dueAt: nil, visibility: .open,
            deadlineOverrideActive: false, courseID: courseID
        ).save(on: app.db)
        return setup
    }

    private func versions(_ setupID: String) async throws -> [APIAssignmentVersion] {
        try await APIAssignmentVersion.query(on: app.db)
            .filter(\.$testSetupID == setupID)
            .sort(\.$versionNumber)
            .all()
    }

    @Test func beginSeedsTheBaselineAndRegistersTheSetup() async throws {
        try await withApp(app) { _ in
            let setup = try await makeSetup()
            let scope = AssignmentVersionCaptureScope()

            await scope.begin(
                setup: setup, testSetupsDirectory: app.testSetupsDirectory, logger: app.logger, on: app.db)

            #expect(!scope.isEmpty)
            let history = try await versions(try setup.requireID())
            #expect(history.map(\.origin) == [AssignmentVersionOrigin.baseline])
        }
    }

    @Test func recordRegisteredSnapshotsWithTheCallersOriginAndDrains() async throws {
        try await withApp(app) { _ in
            let setup = try await makeSetup()
            let setupID = try setup.requireID()
            let scope = AssignmentVersionCaptureScope()
            await scope.begin(
                setup: setup, testSetupsDirectory: app.testSetupsDirectory, logger: app.logger, on: app.db)

            // An edit after the baseline: the snapshot must read what
            // persisted, so change the stored row, not the registered object.
            let stored = try #require(try await APITestSetup.find(setupID, on: app.db))
            try await mutateManifest(setup: stored, on: app.db) { $0.timeLimitSeconds = 45 }

            await scope.recordRegistered(
                origin: AssignmentVersionOrigin.mcp(tool: "update_suite"), actor: nil,
                testSetupsDirectory: app.testSetupsDirectory, logger: app.logger, on: app.db)

            #expect(scope.isEmpty)
            let history = try await versions(setupID)
            #expect(history.map(\.origin) == [AssignmentVersionOrigin.baseline, "mcp:update_suite"])
            #expect(history.last?.manifest.contains("45") == true)
        }
    }

    /// A baseline that cannot be written does not stop the write: the setup is
    /// still registered, so it is snapshotted once the write succeeds, and
    /// the failure is logged with the setup it concerns.
    @Test func beginWithAnUnreadableZipStillRegistersAndLogsTheFailure() async throws {
        try await withApp(app) { _ in
            let setup = try await makeSetup()
            let setupID = try setup.requireID()
            // Larger than an empty archive, so the snapshot reads it as corrupt.
            try Data(repeating: 0x41, count: 256).write(to: URL(fileURLWithPath: setup.zipPath))
            let scope = AssignmentVersionCaptureScope()
            let log = CapturedLog()

            await scope.begin(
                setup: setup, testSetupsDirectory: app.testSetupsDirectory, logger: log.logger, on: app.db)

            #expect(!scope.isEmpty)
            #expect(try await versions(setupID).isEmpty)
            let warning = try #require(log.single(message: "assignment version baseline failed"))
            #expect(warning.level == .warning)
            #expect(warning.metadata["setup"] == setupID)
            #expect(warning.error?.contains("Could not read setup zip") == true)
        }
    }

    /// One entry per setup, however often it is registered, and a drain
    /// leaves the scope empty.
    @Test func registerKeepsOneEntryPerSetupAndDrainEmptiesTheScope() async throws {
        try await withApp(app) { _ in
            let first = try await makeSetup()
            let second = try await makeSetup()
            let scope = AssignmentVersionCaptureScope()

            scope.register(first)
            scope.register(second)
            scope.register(first)

            let drained = scope.drain().compactMap(\.id).sorted()
            #expect(drained == [try first.requireID(), try second.requireID()].sorted())
            #expect(scope.isEmpty)
            #expect(scope.drain().isEmpty)
        }
    }

    /// Every registered setup is snapshotted, each with the caller's actor.
    @Test func recordRegisteredSnapshotsEverySetupWithTheActor() async throws {
        try await withApp(app) { _ in
            let actor = try await makeTestUser(
                on: app, username: "vscope-\(UUID().uuidString.prefix(6))")
            let setups = [try await makeSetup(), try await makeSetup()]
            let scope = AssignmentVersionCaptureScope()
            for setup in setups {
                await scope.begin(
                    setup: setup, testSetupsDirectory: app.testSetupsDirectory, logger: app.logger, on: app.db)
                let stored = try #require(try await APITestSetup.find(try setup.requireID(), on: app.db))
                try await mutateManifest(setup: stored, on: app.db) { $0.timeLimitSeconds = 50 }
            }

            await scope.recordRegistered(
                origin: AssignmentVersionOrigin.mcp(tool: "update_suite"), actor: actor,
                testSetupsDirectory: app.testSetupsDirectory, logger: app.logger, on: app.db)

            for setup in setups {
                let history = try await versions(try setup.requireID())
                #expect(history.map(\.origin) == [AssignmentVersionOrigin.baseline, "mcp:update_suite"])
                let edit = try #require(history.last)
                #expect(edit.actorUserID == (try actor.requireID()))
                #expect(edit.actorUsername == actor.username)
            }
        }
    }
}
