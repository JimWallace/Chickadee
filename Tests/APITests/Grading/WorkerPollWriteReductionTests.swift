// Tests/APITests/Grading/WorkerPollWriteReductionTests.swift
//
// 2026-07 audit: the worker poll previously wrote to the DB on every poll —
// a RunnerProfile UPDATE and a RunnerSnapshot INSERT per check-in, at up to
// 1/s per runner. These tests pin the two write-reduction behaviours:
// unchanged check-ins inside the debounce/sample window persist nothing,
// while any real change (capabilities, reactivation, load shape) or an
// elapsed window persists immediately.

import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import APIServer
@testable import Core

@Suite(.serialized) final class WorkerPollWriteReductionTests {

    let app: Application

    init() async throws {
        self.app = try await makeTestApp(prefix: "chickadee-pollwrites")
    }

    private func makeProfile(capability: String = "numpy") -> RunnerCapabilityProfile {
        RunnerCapabilityProfile(
            platform: "linux",
            architecture: "x86_64",
            languageVersions: [LanguageVersion(language: "python", version: "3.11.8")],
            capabilities: [RunnerCapability(name: capability)]
        )
    }

    private func storedLastSeenAt(runnerID: String) async throws -> Date {
        let row = try #require(
            try await RunnerProfile.query(on: app.db)
                .filter(\.$runnerID == runnerID).first())
        return row.lastSeenAt
    }

    // MARK: - RunnerProfile lastSeenAt debounce

    @Test func unchangedCheckInWithinDebounceWindowSkipsWrite() async throws {
        try await withApp(app) { _ in
            let t0 = Date(timeIntervalSince1970: 1_700_000_000)
            let service = app.runnerProfiles

            _ = try await service.registerOrUpdate(
                runnerID: "runner-db1", displayName: "host-a",
                profile: makeProfile(), seenAt: t0, on: app.db)
            let persisted = try await storedLastSeenAt(runnerID: "runner-db1")
            #expect(persisted == t0)

            // 5 s later, identical payload: no write.
            _ = try await service.registerOrUpdate(
                runnerID: "runner-db1", displayName: "host-a",
                profile: makeProfile(), seenAt: t0.addingTimeInterval(5), on: app.db)
            let afterSecond = try await storedLastSeenAt(runnerID: "runner-db1")
            #expect(afterSecond == t0)
        }
    }

    @Test func unchangedCheckInAfterDebounceWindowPersists() async throws {
        try await withApp(app) { _ in
            let t0 = Date(timeIntervalSince1970: 1_700_000_000)
            let service = app.runnerProfiles

            _ = try await service.registerOrUpdate(
                runnerID: "runner-db2", displayName: "host-a",
                profile: makeProfile(), seenAt: t0, on: app.db)

            let late = t0.addingTimeInterval(RunnerProfileService.lastSeenPersistInterval + 1)
            _ = try await service.registerOrUpdate(
                runnerID: "runner-db2", displayName: "host-a",
                profile: makeProfile(), seenAt: late, on: app.db)
            let persisted = try await storedLastSeenAt(runnerID: "runner-db2")
            #expect(persisted == late)
        }
    }

    /// The slots of one runner check in at about the same moment, and each
    /// reads the same aged row. Only the first freshness write lands: a slot
    /// that read the row before that write changes nothing.
    @Test func agedCheckInFromAStaleReadDoesNotWriteAgain() async throws {
        try await withApp(app) { _ in
            let t0 = Date(timeIntervalSince1970: 1_700_000_000)
            let service = app.runnerProfiles
            let interval = RunnerProfileService.lastSeenPersistInterval

            _ = try await service.registerOrUpdate(
                runnerID: "runner-db5", displayName: "host-a",
                profile: makeProfile(), seenAt: t0, on: app.db)
            let firstSlotRead = try #require(
                try await RunnerProfile.query(on: app.db)
                    .filter(\.$runnerID == "runner-db5").first())
            let secondSlotRead = try #require(
                try await RunnerProfile.query(on: app.db)
                    .filter(\.$runnerID == "runner-db5").first())

            let firstWrite = t0.addingTimeInterval(interval + 1)
            try await service.persistFreshness(
                of: firstSlotRead, seenAt: firstWrite, interval: interval, on: app.db)
            #expect(try await storedLastSeenAt(runnerID: "runner-db5") == firstWrite)

            // The second slot still holds the t0 row and its check-in is
            // aged against it, but not against the row as stored now.
            try await service.persistFreshness(
                of: secondSlotRead, seenAt: firstWrite.addingTimeInterval(1), interval: interval, on: app.db)
            #expect(try await storedLastSeenAt(runnerID: "runner-db5") == firstWrite)
        }
    }

    /// An aged, unchanged check-in moves `lastSeenAt` and nothing else, with
    /// or without a profile in the request. A full-row save would also move
    /// `lastRegisteredAt`.
    @Test func agedUnchangedCheckInWritesOnlyLastSeen() async throws {
        try await withApp(app) { _ in
            let t0 = Date(timeIntervalSince1970: 1_700_000_000)
            let service = app.runnerProfiles
            let interval = RunnerProfileService.lastSeenPersistInterval

            _ = try await service.registerOrUpdate(
                runnerID: "runner-db6", displayName: "host-a",
                profile: makeProfile(), seenAt: t0, on: app.db)

            let withProfile = t0.addingTimeInterval(interval + 1)
            _ = try await service.registerOrUpdate(
                runnerID: "runner-db6", displayName: "host-a",
                profile: makeProfile(), seenAt: withProfile, on: app.db)
            var row = try #require(
                try await RunnerProfile.query(on: app.db)
                    .filter(\.$runnerID == "runner-db6").first())
            #expect(row.lastSeenAt == withProfile)
            #expect(row.lastRegisteredAt == t0)

            let withoutProfile = withProfile.addingTimeInterval(interval + 1)
            _ = try await service.registerOrUpdate(
                runnerID: "runner-db6", displayName: "host-a",
                profile: nil, seenAt: withoutProfile, on: app.db)
            row = try #require(
                try await RunnerProfile.query(on: app.db)
                    .filter(\.$runnerID == "runner-db6").first())
            #expect(row.lastSeenAt == withoutProfile)
            #expect(row.lastRegisteredAt == t0)
        }
    }

    @Test func changedProfilePersistsImmediatelyDespiteDebounce() async throws {
        try await withApp(app) { _ in
            let t0 = Date(timeIntervalSince1970: 1_700_000_000)
            let service = app.runnerProfiles

            _ = try await service.registerOrUpdate(
                runnerID: "runner-db3", displayName: "host-a",
                profile: makeProfile(capability: "numpy"), seenAt: t0, on: app.db)

            let result = try await service.registerOrUpdate(
                runnerID: "runner-db3", displayName: "host-a",
                profile: makeProfile(capability: "pandas"),
                seenAt: t0.addingTimeInterval(2), on: app.db)
            #expect(result.event == .updated)
            let persisted = try await storedLastSeenAt(runnerID: "runner-db3")
            #expect(persisted == t0.addingTimeInterval(2))

            let row = try #require(
                try await RunnerProfile.query(on: app.db)
                    .filter(\.$runnerID == "runner-db3").first())
            #expect(row.capabilityProfile.capabilities.map(\.name) == ["pandas"])
        }
    }

    @Test func inactiveProfileReactivatesImmediately() async throws {
        try await withApp(app) { _ in
            let t0 = Date(timeIntervalSince1970: 1_700_000_000)
            let service = app.runnerProfiles

            _ = try await service.registerOrUpdate(
                runnerID: "runner-db4", displayName: "host-a",
                profile: makeProfile(), seenAt: t0, on: app.db)
            let row = try #require(
                try await RunnerProfile.query(on: app.db)
                    .filter(\.$runnerID == "runner-db4").first())
            row.isActive = false
            try await row.save(on: app.db)

            // Within the debounce window, but the runner needs reactivating —
            // must write.
            _ = try await service.registerOrUpdate(
                runnerID: "runner-db4", displayName: "host-a",
                profile: makeProfile(), seenAt: t0.addingTimeInterval(2), on: app.db)
            let reloaded = try #require(
                try await RunnerProfile.query(on: app.db)
                    .filter(\.$runnerID == "runner-db4").first())
            #expect(reloaded.isActive == true)
            #expect(reloaded.lastSeenAt == t0.addingTimeInterval(2))
        }
    }

    /// A new display name is a real change, so it is written at once, even
    /// inside the debounce window. The name is trimmed, and a blank name
    /// leaves the stored name as it is.
    @Test func aNewDisplayNameIsWrittenInsideTheDebounceWindow() async throws {
        try await withApp(app) { _ in
            let t0 = Date(timeIntervalSince1970: 1_700_000_000)
            let service = app.runnerProfiles

            _ = try await service.registerOrUpdate(
                runnerID: "runner-db7", displayName: "host-a",
                profile: makeProfile(), seenAt: t0, on: app.db)
            _ = try await service.registerOrUpdate(
                runnerID: "runner-db7", displayName: "  host-b  ",
                profile: makeProfile(), seenAt: t0.addingTimeInterval(5), on: app.db)
            var row = try #require(
                try await RunnerProfile.query(on: app.db)
                    .filter(\.$runnerID == "runner-db7").first())
            #expect(row.displayName == "host-b")
            #expect(row.lastSeenAt == t0.addingTimeInterval(5))

            _ = try await service.registerOrUpdate(
                runnerID: "runner-db7", displayName: nil,
                profile: makeProfile(), seenAt: t0.addingTimeInterval(7), on: app.db)
            row = try #require(
                try await RunnerProfile.query(on: app.db)
                    .filter(\.$runnerID == "runner-db7").first())
            #expect(row.displayName == "host-b", "no name keeps the stored name")
            #expect(row.lastSeenAt == t0.addingTimeInterval(5), "and it is not a change")

            _ = try await service.registerOrUpdate(
                runnerID: "runner-db7", displayName: "   ",
                profile: nil, seenAt: t0.addingTimeInterval(10), on: app.db)
            row = try #require(
                try await RunnerProfile.query(on: app.db)
                    .filter(\.$runnerID == "runner-db7").first())
            #expect(row.displayName == "host-b", "a blank name does not replace the stored name")
            #expect(row.lastSeenAt == t0.addingTimeInterval(5), "and it is not a change")

            _ = try await service.registerOrUpdate(
                runnerID: "runner-db7", displayName: "host-c",
                profile: nil, seenAt: t0.addingTimeInterval(15), on: app.db)
            row = try #require(
                try await RunnerProfile.query(on: app.db)
                    .filter(\.$runnerID == "runner-db7").first())
            #expect(row.displayName == "host-c", "a check-in without a profile also writes a new name")
            #expect(row.lastSeenAt == t0.addingTimeInterval(15))
        }
    }

    // MARK: - RunnerSnapshot sampling

    private func makeSnapshot(
        workerID: String, at date: Date, activeJobs: Int, maxJobs: Int = 4
    ) -> WorkerActivitySnapshot {
        WorkerActivitySnapshot(
            workerID: workerID,
            lastActive: date,
            hostname: "host-a",
            runnerVersion: "runner/1.0",
            maxConcurrentJobs: maxJobs,
            activeJobs: activeJobs,
            lastPollAt: date,
            lastHeartbeatAt: nil,
            serverAssignedJobCountSinceStart: 0
        )
    }

    private func snapshotCount(runnerID: String) async throws -> Int {
        try await RunnerSnapshot.query(on: app.db)
            .filter(\.$runnerID == runnerID)
            .count()
    }

    // Snapshot tests use near-now timestamps: rows dated older than the
    // 30-day snapshot retention get deleted by the prune sweep that runs on
    // the first check-in, which would silently swallow the inserts.
    @Test func identicalCheckInsWithinSampleIntervalPersistOneRow() async throws {
        try await withApp(app) { _ in
            let t0 = Date().addingTimeInterval(-120)
            for offset in [0.0, 1.0, 2.0, 3.0] {
                await app.diagnostics.recordRunnerCheckIn(
                    snapshot: makeSnapshot(workerID: "runner-s1", at: t0.addingTimeInterval(offset), activeJobs: 0),
                    reason: .poll, on: app.db, logger: app.logger)
            }
            let rows = try await snapshotCount(runnerID: "runner-s1")
            #expect(rows == 1)
        }
    }

    @Test func loadShapeChangePersistsImmediately() async throws {
        try await withApp(app) { _ in
            let t0 = Date().addingTimeInterval(-120)
            await app.diagnostics.recordRunnerCheckIn(
                snapshot: makeSnapshot(workerID: "runner-s2", at: t0, activeJobs: 0),
                reason: .poll, on: app.db, logger: app.logger)
            // 1 s later a job is running — must persist despite the interval.
            await app.diagnostics.recordRunnerCheckIn(
                snapshot: makeSnapshot(workerID: "runner-s2", at: t0.addingTimeInterval(1), activeJobs: 1),
                reason: .poll, on: app.db, logger: app.logger)
            let rows = try await snapshotCount(runnerID: "runner-s2")
            #expect(rows == 2)
        }
    }

    @Test func elapsedSampleIntervalPersistsFreshRow() async throws {
        try await withApp(app) { _ in
            let t0 = Date().addingTimeInterval(-120)
            await app.diagnostics.recordRunnerCheckIn(
                snapshot: makeSnapshot(workerID: "runner-s3", at: t0, activeJobs: 0),
                reason: .poll, on: app.db, logger: app.logger)
            let later = t0.addingTimeInterval(RunnerSnapshotSampleStore.defaultSampleInterval + 1)
            await app.diagnostics.recordRunnerCheckIn(
                snapshot: makeSnapshot(workerID: "runner-s3", at: later, activeJobs: 0),
                reason: .poll, on: app.db, logger: app.logger)
            let rows = try await snapshotCount(runnerID: "runner-s3")
            #expect(rows == 2)
        }
    }
}
