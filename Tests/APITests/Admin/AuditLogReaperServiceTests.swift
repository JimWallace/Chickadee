// Tests/APITests/Admin/AuditLogReaperServiceTests.swift
//
// Coverage for the audit_log retention reaper added in issue #555.

import Fluent
import Foundation
import Testing
import VaporTesting

@testable import APIServer

@Suite(.serialized) final class AuditLogReaperServiceTests {

    let app: Application

    init() async throws {
        self.app = try await makeTestApp(prefix: "chickadee-auditreaper")
    }

    /// Inserts an audit_log row and back-dates its `created_at` to `daysOld`
    /// days ago.  `@Timestamp(on: .create)` only fires on first insert, so a
    /// second save with an explicit `createdAt` preserves the override (a raw
    /// SQL UPDATE binding the timestamp as text trips Postgres's strict
    /// timestamptz typing).
    @discardableResult
    private func seedEntry(action: String, daysOld: Int) async throws -> UUID {
        try await seedEntry(action: action, createdAt: Date().addingTimeInterval(-Double(daysOld) * 86_400))
    }

    /// Inserts an audit_log row whose `created_at` is exactly `createdAt`.
    @discardableResult
    private func seedEntry(action: String, createdAt: Date) async throws -> UUID {
        let entry = APIAuditLogEntry(action: action)
        try await entry.save(on: app.db)
        let id = try #require(entry.id)
        entry.createdAt = createdAt
        try await entry.save(on: app.db)
        return id
    }

    private func entryExists(_ id: UUID) async throws -> Bool {
        try await APIAuditLogEntry.find(id, on: app.db) != nil
    }

    // MARK: - Reaper behaviour

    @Test func reaper_deletesEntriesOlderThanMaxAge() async throws {
        try await withApp(app) { _ in
            let stale = try await seedEntry(action: "test.stale", daysOld: 120)
            let fresh = try await seedEntry(action: "test.fresh", daysOld: 5)

            try await reapStaleAuditLogEntries(
                on: app.db,
                logger: app.logger,
                maxAge: 90 * 86_400
            )

            let staleStillThere = try await entryExists(stale)
            let freshStillThere = try await entryExists(fresh)
            #expect(staleStillThere == false, "Entry older than maxAge should be deleted")
            #expect(freshStillThere, "Entry inside the retention window must be preserved")

        }
    }

    @Test func reaper_zeroMaxAgeIsNoOp() async throws {
        try await withApp(app) { _ in
            // Operators piping to external sinks disable the reaper with
            // AUDIT_LOG_RETENTION_DAYS=0; verify the helper short-circuits.
            let recent = try await seedEntry(action: "test.recent", daysOld: 200)
            try await reapStaleAuditLogEntries(
                on: app.db,
                logger: app.logger,
                maxAge: 0
            )
            let stillThere = try await entryExists(recent)
            #expect(stillThere, "maxAge == 0 must be a no-op")

        }
    }

    @Test func reaper_handlesEmptyTableCleanly() async throws {
        try await withApp(app) { _ in
            // No rows + no error — nothing to do, no throw.
            try await reapStaleAuditLogEntries(
                on: app.db,
                logger: app.logger,
                maxAge: 1
            )

        }
    }

    @Test func theMonitorSweepDeletesAnEntryOlderThanItsMaxAge() async throws {
        try await withApp(app) { app in
            let stale = try await seedEntry(action: "test.monitor.stale", daysOld: 120)
            let fresh = try await seedEntry(action: "test.monitor.fresh", daysOld: 5)

            let monitor = app.auditLogReaperMonitor()
            #expect(monitor.name == "Audit-log reaper")
            let before = Date()
            await monitor.sweepOnce(application: app)

            #expect(try await !entryExists(stale))
            #expect(try await entryExists(fresh))
            // The sweep is hourly, so the leader lease lasts two hours.
            let lease = try #require(try await SweepLease.find(monitor.name, on: app.db))
            let ttl = lease.expiresAt.timeIntervalSince(before)
            #expect(ttl > 7_200 - 60 && ttl < 7_200 + 60, "lease TTL was \(ttl) s")
        }
    }

    /// A negative `maxAge` disables the reaper, as zero does. It does not put
    /// the cutoff in the future and delete every row.
    @Test func aNegativeMaxAgeIsANoOp() async throws {
        try await withApp(app) { _ in
            let entry = try await seedEntry(action: "test.negative", daysOld: 200)
            let fresh = try await seedEntry(action: "test.negative.fresh", daysOld: 0)

            try await reapStaleAuditLogEntries(on: app.db, logger: app.logger, maxAge: -86_400)

            #expect(try await entryExists(entry))
            #expect(try await entryExists(fresh))
        }
    }

    /// The cutoff is exclusive: a row created exactly `maxAge` before `now`
    /// stays, and a row one second older goes.
    @Test func anEntryExactlyAtTheCutoffStays() async throws {
        try await withApp(app) { _ in
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let maxAge: TimeInterval = 10 * 86_400
            let atCutoff = try await seedEntry(action: "test.cutoff", createdAt: now.addingTimeInterval(-maxAge))
            let older = try await seedEntry(action: "test.older", createdAt: now.addingTimeInterval(-maxAge - 1))

            try await reapStaleAuditLogEntries(on: app.db, logger: app.logger, maxAge: maxAge, now: now)

            #expect(try await entryExists(atCutoff))
            #expect(try await !entryExists(older))
        }
    }

    /// With no `maxAge`, the reaper keeps 90 days of rows.
    @Test func theDefaultRetentionIsNinetyDays() async throws {
        try await withApp(app) { _ in
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let day: TimeInterval = 86_400
            let kept = try await seedEntry(action: "test.89days", createdAt: now.addingTimeInterval(-89 * day))
            let reaped = try await seedEntry(action: "test.91days", createdAt: now.addingTimeInterval(-91 * day))

            try await reapStaleAuditLogEntries(on: app.db, logger: app.logger, now: now)

            #expect(try await entryExists(kept))
            #expect(try await !entryExists(reaped))
        }
    }

    /// The monitor sweeps with the `maxAge` that the registration site gives
    /// it (`AUDIT_LOG_RETENTION_DAYS`), not with the default.
    @Test func theMonitorSweepUsesTheMaxAgeItWasGiven() async throws {
        try await withApp(app) { app in
            let stale = try await seedEntry(action: "test.monitor.custom.stale", daysOld: 20)
            let fresh = try await seedEntry(action: "test.monitor.custom.fresh", daysOld: 5)

            let monitor = app.auditLogReaperMonitor(maxAge: 10 * 86_400)
            await monitor.sweepOnce(application: app)

            #expect(try await !entryExists(stale))
            #expect(try await entryExists(fresh))
        }
    }

    /// Each sweep logs its cutoff at debug level.
    @Test func aSweepLogsItsCutoff() async throws {
        try await withApp(app) { _ in
            let log = CapturedLog()
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let maxAge: TimeInterval = 10 * 86_400

            try await reapStaleAuditLogEntries(on: app.db, logger: log.logger, maxAge: maxAge, now: now)

            let cutoff = now.addingTimeInterval(-maxAge)
            #expect(log.contains(.debug, "Audit-log reaper sweep complete (cutoff=\(cutoff))"))
        }
    }
}
