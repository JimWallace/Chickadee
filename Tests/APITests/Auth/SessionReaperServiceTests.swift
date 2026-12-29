// Tests/APITests/Auth/SessionReaperServiceTests.swift
//
// Covers reapStaleSessions — the hourly sweep that ages stale rows out of
// Vapor's `_fluent_sessions` table.  The reaper previously hand-rolled raw SQL
// comparing the `timestamp` column to a text-bound cutoff, which Postgres
// rejected (`timestamp < text`), so the sweep threw every hour and sessions
// never got reaped.  The fix moved it onto a Fluent typed query (matching
// AuditLogReaperService / UserActivityEventReaperService); these tests pin the
// deletion semantics and prove the sweep no longer throws.

import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import APIServer

@Suite(.serialized) final class SessionReaperServiceTests {

    let app: Application

    init() async throws {
        self.app = try await makeTestApp(prefix: "chickadee-reaper")
    }

    /// Creates a well-formed `_fluent_sessions` row via Vapor's own
    /// `SessionRecord` (so the json `data` column is written correctly), then
    /// stamps `created_at` explicitly through the reaper's Fluent model so the
    /// timestamp comparison is exercised on a chosen value rather than on the
    /// column DEFAULT.
    @discardableResult
    private func makeSession(key: String, createdAt: Date?) async throws -> UUID {
        let record = SessionRecord(key: SessionID(string: key), data: SessionData())
        try await record.create(on: app.db)
        let id = try record.requireID()
        let reapable = try #require(try await ReapableSession.find(id, on: app.db))
        reapable.createdAt = createdAt
        try await reapable.update(on: app.db)
        return id
    }

    @Test func reapsStaleSessionsKeepingRecentAndNullCreatedAt() async throws {
        try await withApp(app) { _ in
            let oldID = try await makeSession(
                key: "reaper-old", createdAt: Date(timeIntervalSinceNow: -30 * 24 * 60 * 60))
            let recentID = try await makeSession(
                key: "reaper-recent", createdAt: Date(timeIntervalSinceNow: -3600))
            // Pre-migration rows have NULL created_at and must be preserved.
            let nullID = try await makeSession(key: "reaper-null", createdAt: nil)

            #expect(try await ReapableSession.query(on: app.db).count() == 3)

            // Default 8-day window. Reaching here without throwing is itself the
            // Postgres regression guard (`timestamp < text` used to throw).
            try await reapStaleSessions(on: app.db, logger: app.logger)

            #expect(try await ReapableSession.find(oldID, on: app.db) == nil)
            #expect(try await ReapableSession.find(recentID, on: app.db) != nil)
            #expect(try await ReapableSession.find(nullID, on: app.db) != nil)
        }
    }

    @Test func theMonitorSweepReapsAStaleSession() async throws {
        try await withApp(app) { app in
            let oldID = try await makeSession(
                key: "reaper-monitor-old", createdAt: Date(timeIntervalSinceNow: -30 * 24 * 60 * 60))
            let recentID = try await makeSession(
                key: "reaper-monitor-recent", createdAt: Date(timeIntervalSinceNow: -3600))

            let monitor = app.sessionReaperMonitor
            #expect(monitor.name == "Session reaper")
            await monitor.sweepOnce(application: app)

            #expect(try await ReapableSession.find(oldID, on: app.db) == nil)
            #expect(try await ReapableSession.find(recentID, on: app.db) != nil)
        }
    }

    @Test func reapingIsANoOpWhenNothingIsStale() async throws {
        try await withApp(app) { _ in
            let recentID = try await makeSession(
                key: "reaper-fresh", createdAt: Date(timeIntervalSinceNow: -60))

            try await reapStaleSessions(on: app.db, logger: app.logger)

            #expect(try await ReapableSession.find(recentID, on: app.db) != nil)
        }
    }

    /// A row Vapor writes takes `created_at` from the column default. The
    /// sweep must age it out like any other row (#1810).
    @Test func reapsASessionThatTookItsTimestampFromTheColumnDefault() async throws {
        try await withApp(app) { _ in
            let record = SessionRecord(key: SessionID(string: "reaper-default"), data: SessionData())
            try await record.create(on: app.db)
            let id = try record.requireID()
            #expect(try await ReapableSession.find(id, on: app.db)?.createdAt != nil)

            // Inside the window, the row stays.
            try await reapStaleSessions(on: app.db, logger: app.logger, now: Date())
            #expect(try await ReapableSession.find(id, on: app.db) != nil)

            // Nine days later it is past the eight-day window, and goes.
            try await reapStaleSessions(
                on: app.db, logger: app.logger, now: Date(timeIntervalSinceNow: 9 * 24 * 60 * 60))
            #expect(try await ReapableSession.find(id, on: app.db) == nil)
        }
    }

    // MARK: - Mutation survivors

    /// The default window is eight days: a row seven and a half days old
    /// stays, and a row eight and a half days old goes.
    @Test func theDefaultWindowIsEightDays() async throws {
        try await withApp(app) { _ in
            let day: TimeInterval = 24 * 60 * 60
            let now = Date()
            let insideID = try await makeSession(
                key: "reaper-window-inside", createdAt: now.addingTimeInterval(-7.5 * day))
            let outsideID = try await makeSession(
                key: "reaper-window-outside", createdAt: now.addingTimeInterval(-8.5 * day))

            try await reapStaleSessions(on: app.db, logger: app.logger, now: now)

            #expect(try await ReapableSession.find(insideID, on: app.db) != nil)
            #expect(try await ReapableSession.find(outsideID, on: app.db) == nil)
        }
    }

    /// The sweep uses the given `maxAge` and `now`, and a row exactly at the
    /// cutoff is kept: only a row older than the cutoff goes.
    @Test func aSessionExactlyAtTheCutoffIsKept() async throws {
        try await withApp(app) { _ in
            let now = Date(timeIntervalSince1970: 1_790_000_000)
            let maxAge: TimeInterval = 3600
            let atCutoffID = try await makeSession(
                key: "reaper-at-cutoff", createdAt: now.addingTimeInterval(-maxAge))
            let pastCutoffID = try await makeSession(
                key: "reaper-past-cutoff", createdAt: now.addingTimeInterval(-maxAge - 1))

            try await reapStaleSessions(on: app.db, logger: app.logger, maxAge: maxAge, now: now)

            #expect(try await ReapableSession.find(atCutoffID, on: app.db) != nil)
            #expect(try await ReapableSession.find(pastCutoffID, on: app.db) == nil)
        }
    }
}
