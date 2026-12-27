// Tests/APITests/Admin/AdminDatabaseCardTests.swift
//
// The admin Overview's Database card and its change tracking
// (`DatabaseProfileService`), against the test Postgres.
//
// The card shows the live values; a read that fails shows "unavailable" and
// the page still renders. A changed configuration writes one audit entry and
// moves "Since" and "Previously"; an unchanged one writes none; two servers
// recording the same change at once write one. A change whose audit entry is
// not written throws and stores nothing. A stored row from another version of
// the code (an unknown key, a missing optional one) still compares and
// updates, once. `get_deployment_info` reports the cached reading.

import Core
import Fluent
import FluentPostgresDriver
import Foundation
import SQLKit
import Testing
import Vapor
import VaporTesting

@testable import APIServer

@Suite(.serialized, .timeLimit(.minutes(2))) final class AdminDatabaseCardTests {
    let app: Application

    init() async throws {
        app = try await makeTestApp(prefix: "chickadee-admin-database")
    }

    private func fingerprint(version: String = "16.4", maxConnections: Int = 200) -> DatabaseFingerprint {
        DatabaseFingerprint(
            serverVersion: version, dataChecksums: true, maxConnections: maxConnections,
            statStatementsLoaded: false, serverEncoding: "UTF8", collation: "C", mcpPoolSeparateRole: false)
    }

    private func auditEntries() async throws -> [APIAuditLogEntry] {
        try await APIAuditLogEntry.query(on: app.db)
            .filter(\.$action == AuditAction.databaseConfigurationChanged.rawValue)
            .all()
    }

    private func liveSetting(_ name: String) async throws -> String {
        let sql = try #require(app.db as? any SQLDatabase)
        let row = try #require(try await sql.raw("SELECT current_setting(\(bind: name)) AS value").first())
        return try row.decode(column: "value", as: String.self)
    }

    @Test func overviewShowsTheLiveDatabaseConfiguration() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginAsAdmin("database_card_admin", on: app)
            let response = try await getResponse("/admin", cookie: cookie, on: app)
            #expect(response.status == .ok)
            let body = response.body.string

            #expect(body.contains("<h2>Database</h2>"))
            #expect(body.contains(try await liveSetting("server_version")))
            #expect(body.contains(try await liveSetting("max_connections")))
            #expect(body.contains(try await liveSetting("server_encoding")))
            #expect(body.contains("<dd>Shared</dd>"))
            #expect(!body.contains("unavailable"), "every read succeeds against the test database")

            // The first reading is stored, with nothing before it and no audit entry.
            let stored = try #require(
                try await DatabaseProfileRecord.find(DatabaseProfileRecord.currentKey, on: app.db))
            #expect(stored.previous == nil)
            #expect(try await auditEntries().isEmpty)
        }
    }

    @Test func aFailedReadShowsUnavailableAndThePageStillRenders() async throws {
        try await withApp(app) { _ in
            // A dedicated MCP pool that cannot connect: nothing listens on port 1.
            let configuration = SQLPostgresConfiguration(
                hostname: "127.0.0.1", port: 1, username: "nobody", password: "nothing", database: "none",
                tls: .disable)
            app.databases.use(.postgres(configuration: configuration, maxConnectionsPerEventLoop: 1), as: .mcp)
            app.usesDedicatedMCPDatabase = true

            let cookie = try await loginAsAdmin("database_card_unavailable", on: app)
            let response = try await getResponse("/admin", cookie: cookie, on: app)
            #expect(response.status == .ok)
            let body = response.body.string
            #expect(body.contains("unavailable"))
            #expect(body.contains(try await liveSetting("server_version")), "the other reads still show")

            // A partial reading records nothing.
            #expect(try await DatabaseProfileRecord.find(DatabaseProfileRecord.currentKey, on: app.db) == nil)
        }
    }

    @Test func anMCPPoolOnTheMainRoleIsReportedAsTheSameRole() async throws {
        try await withApp(app) { _ in
            try await registerEmptyPostgresSchemaPool(on: app, as: .mcp)
            app.usesDedicatedMCPDatabase = true

            let snapshot = await DatabaseProfileService.read(app: app)
            #expect(snapshot.mcpPool == .sameRole)
            #expect(snapshot.fingerprint?.mcpPoolSeparateRole == false)
        }
    }

    @Test func aChangeWritesOneAuditEntryAndMovesSinceAndPrevious() async throws {
        try await withApp(app) { _ in
            let first = Date(timeIntervalSince1970: 1_790_000_000)
            let later = first.addingTimeInterval(3_600)
            try await DatabaseProfileService.record(fingerprint(), now: first, app: app)
            try await DatabaseProfileService.record(fingerprint(), now: later, app: app)
            #expect(try await auditEntries().isEmpty, "an unchanged configuration writes no entry")

            let upgraded = fingerprint(version: "18.1", maxConnections: 300)
            let stored = try await DatabaseProfileService.record(upgraded, now: later, app: app)
            #expect(stored.fingerprint == upgraded)
            #expect(stored.previous == fingerprint())
            #expect(abs(stored.since.timeIntervalSince(later)) < 1)

            let entries = try await auditEntries()
            #expect(entries.count == 1)
            let metadata = try #require(entries.first).metadataDictionary
            #expect(metadata["server_version"] == "16.4 → 18.1")
            #expect(metadata["max_connections"] == "200 → 300")
            #expect(metadata["collation"] == nil, "an unchanged value is not named")

            #expect(upgraded.changes(from: fingerprint()).map(\.key) == ["server_version", "max_connections"])
        }
    }

    @Test func twoServersRecordingTheSameChangeWriteOneEntry() async throws {
        try await withApp(app) { app in
            try await DatabaseProfileService.record(fingerprint(), app: app)
            for round in 1...5 {
                let next = fingerprint(maxConnections: 200 + round)
                async let one = DatabaseProfileService.record(next, app: app)
                async let two = DatabaseProfileService.record(next, app: app)
                _ = try await (one, two)
                #expect(try await auditEntries().count == round, "round \(round)")
            }
        }
    }

    @Test func overviewShowsPreviouslyAfterAChange() async throws {
        try await withApp(app) { _ in
            // The stored row says the database used to be something else.
            let live = try #require(await DatabaseProfileService.read(app: app).fingerprint)
            let old = DatabaseFingerprint(
                serverVersion: "16.4", dataChecksums: live.dataChecksums, maxConnections: live.maxConnections,
                statStatementsLoaded: live.statStatementsLoaded, serverEncoding: live.serverEncoding,
                collation: live.collation, mcpPoolSeparateRole: live.mcpPoolSeparateRole)
            try await DatabaseProfileService.record(old, app: app)

            let cookie = try await loginAsAdmin("database_card_previous", on: app)
            let body = try await getResponse("/admin", cookie: cookie, on: app).body.string
            #expect(body.contains("Previously PostgreSQL 16.4."))
            #expect(try await auditEntries().count == 1)
        }
    }

    @Test func getDeploymentInfoReportsTheCachedReading() async throws {
        try await withApp(app) { _ in
            let context = adminMCPContext(app, subject: "root")
            let before = try await GetDeploymentInfoTool().execute(.init(), context)
            #expect(before.database == nil, "no reading before the first one")

            _ = await DatabaseProfileService.snapshot(app: app)
            let output = try await GetDeploymentInfoTool().execute(.init(), context)
            let database = try #require(output.database)
            #expect(database.serverVersion == (try await liveSetting("server_version")))
            #expect(database.majorVersion == (Int(try await liveSetting("server_version_num")) ?? 0) / 10_000)
            #expect(database.maxConnections == Int(try await liveSetting("max_connections")))
            #expect(database.dataChecksums != nil)
            #expect(database.statStatementsLoaded != nil)
            #expect(database.collation != nil)
            #expect(database.sizeBytes != nil)
            #expect(database.mcpPoolConfigured == false)
            #expect(database.mcpPoolSeparateRole == false)
            #expect(database.since != nil)

            let encoded = try JSONValue(encoding: output)
            let schema = try #require(GetDeploymentInfoTool.outputSchema)
            let violations = MCPOutputSchemaValidator.violations(of: encoded, against: schema)
            #expect(violations.isEmpty, "\(violations)")
        }
    }

    @Test func aChangeWhoseAuditEntryIsNotWrittenThrowsAndStoresNothing() async throws {
        try await withApp(app) { app in
            try await DatabaseProfileService.record(fingerprint(), app: app)
            let upgraded = fingerprint(version: "18.1")
            await #expect(throws: DatabaseProfileError.auditEntryNotWritten) {
                try await DatabaseProfileService.record(upgraded, app: app) { tx in
                    ForwardingTestDatabase.refusingInserts(into: APIAuditLogEntry.schema, base: tx)
                }
            }
            let stored = try #require(
                try await DatabaseProfileRecord.find(DatabaseProfileRecord.currentKey, on: app.db))
            #expect(stored.fingerprint == fingerprint(), "the update rolled back with the audit entry")
            #expect(stored.previous == nil)
            #expect(try await auditEntries().isEmpty)

            // The next reading records the change, with its entry.
            try await DatabaseProfileService.record(upgraded, app: app)
            #expect(try await auditEntries().count == 1)
        }
    }

    /// Stores `json` as the current fingerprint, as another version of the
    /// code might have written it.
    private func storeRawFingerprint(_ json: String, since: Date) async throws {
        let sql = try #require(app.db as? any SQLDatabase)
        try await sql.raw(
            """
            INSERT INTO \(ident: DatabaseProfileRecord.schema) (key, fingerprint_json, since)
            VALUES (\(bind: DatabaseProfileRecord.currentKey), \(bind: json)::jsonb, \(bind: since))
            """
        ).run()
    }

    /// A stored fingerprint with a key this code does not know, and without
    /// the optional `localeProvider`.
    private let olderAndNewerJSON = """
        {"collation": "C", "dataChecksums": true, "futureField": 7, "maxConnections": 200,
         "mcpPoolSeparateRole": false, "serverEncoding": "UTF8", "serverVersion": "16.4",
         "statStatementsLoaded": false}
        """

    private func withProvider(_ base: DatabaseFingerprint) -> DatabaseFingerprint {
        DatabaseFingerprint(
            serverVersion: base.serverVersion, dataChecksums: base.dataChecksums,
            maxConnections: base.maxConnections, statStatementsLoaded: base.statStatementsLoaded,
            serverEncoding: base.serverEncoding, collation: base.collation,
            mcpPoolSeparateRole: base.mcpPoolSeparateRole, localeProvider: "libc")
    }

    @Test func aStoredRowOfAnotherShapeIsRewrittenOnceWithNoEntry() async throws {
        try await withApp(app) { app in
            let since = Date(timeIntervalSince1970: 1_790_000_000)
            try await storeRawFingerprint(olderAndNewerJSON, since: since)
            let current = withProvider(fingerprint())

            for _ in 1...2 {
                let stored = try await DatabaseProfileService.record(current, app: app)
                #expect(stored.fingerprint == current)
                #expect(stored.previous == nil)
                #expect(abs(stored.since.timeIntervalSince(since)) < 1, "only the shape changed")
            }
            #expect(try await auditEntries().isEmpty, "a field that was not tracked is not a change")
        }
    }

    @Test func aStoredRowOfAnotherShapeStillRecordsARealChangeOnce() async throws {
        try await withApp(app) { app in
            try await storeRawFingerprint(olderAndNewerJSON, since: Date(timeIntervalSince1970: 1_790_000_000))
            let changed = withProvider(fingerprint(maxConnections: 300))

            for _ in 1...3 {
                let stored = try await DatabaseProfileService.record(changed, app: app)
                #expect(stored.fingerprint == changed)
                #expect(stored.previous == fingerprint())
            }
            let entries = try await auditEntries()
            #expect(entries.count == 1, "one change, one entry, however often it is read")
            let metadata = try #require(entries.first).metadataDictionary
            #expect(metadata["changed"] == "max_connections")
            #expect(metadata["max_connections"] == "200 → 300")
        }
    }

    @Test func aStoredRowThatDoesNotDecodeIsReplacedWithNoEntry() async throws {
        try await withApp(app) { app in
            let since = Date(timeIntervalSince1970: 1_790_000_000)
            // A required key is missing, so the row does not decode.
            try await storeRawFingerprint(#"{"serverVersion": "16.4"}"#, since: since)
            #expect(DatabaseFingerprint.decode(jsonText: #"{"serverVersion": "16.4"}"#) == nil)

            for _ in 1...2 {
                let stored = try await DatabaseProfileService.record(fingerprint(), app: app)
                #expect(stored.fingerprint == fingerprint())
                #expect(abs(stored.since.timeIntervalSince(since)) < 1, "an unreadable row is not a change")
            }
            #expect(try await auditEntries().isEmpty)
        }
    }

    @Test func thePreviouslyNoteNamesThreeChangesInSentenceCase() async throws {
        // The class suite builds an app for every test, so this one shuts it down too.
        try await withApp(app) { _ in
            let longVersion = "18.1 (Debian 18.1-1.pgdg120+1) on x86_64-pc-linux-gnu"
            let before = DatabaseFingerprint(
                serverVersion: longVersion, dataChecksums: false, maxConnections: 100, statStatementsLoaded: false,
                serverEncoding: "SQL_ASCII", collation: "en_US.utf8", mcpPoolSeparateRole: false,
                localeProvider: "libc")
            let after = DatabaseFingerprint(
                serverVersion: "18.2", dataChecksums: true, maxConnections: 300, statStatementsLoaded: true,
                serverEncoding: "UTF8", collation: "en", mcpPoolSeparateRole: true, localeProvider: "icu")
            let changes = after.changes(from: before)
            #expect(changes.count == 8)

            let note = AdminDatabaseSection.previousText(changes)
            #expect(note == "Previously PostgreSQL \(longVersion), data checksums off, max connections 100, +5 more.")
            let words = note.split(whereSeparator: \.isWhitespace).count
            #expect(
                words <= adminDatabasePreviousNoteWordCap,
                "\(words) words is over the \(adminDatabasePreviousNoteWordCap)-word budget: \(note)")

            let one = AdminDatabaseSection.previousText(Array(changes.suffix(2)))
            #expect(one == "Previously MCP pool no separate role, locale provider libc.")
        }
    }

    @Test func eachFieldHasItsKeyLabelAndText() async throws {
        try await withApp(app) { _ in
            let off = fingerprint()
            #expect(
                off.fields.map(\.key) == [
                    "server_version", "data_checksums", "max_connections", "pg_stat_statements", "server_encoding",
                    "collation", "mcp_pool_separate_role", "locale_provider",
                ])
            #expect(
                off.fields.map(\.label) == [
                    "PostgreSQL", "Data checksums", "Max connections", "pg_stat_statements", "Encoding", "Collation",
                    "MCP pool", "Locale provider",
                ])
            #expect(
                off.fields.map(\.value) == [
                    "16.4", "on", "200", "not loaded", "UTF8", "C", "no separate role", nil,
                ])
            let on = DatabaseFingerprint(
                serverVersion: "17.2", dataChecksums: false, maxConnections: 50, statStatementsLoaded: true,
                serverEncoding: "SQL_ASCII", collation: "en", mcpPoolSeparateRole: true, localeProvider: "icu")
            #expect(
                on.fields.map(\.value) == [
                    "17.2", "off", "50", "loaded", "SQL_ASCII", "en", "separate role", "icu",
                ])
        }
    }

    @Test func aLabelReadsInASentenceInLowerCaseUnlessItsFirstWordIsANameInCapitals() async throws {
        try await withApp(app) { _ in
            func inSentence(_ label: String) -> String {
                DatabaseFingerprint.Change(key: "k", label: label, old: "a", new: "b").labelInSentence
            }
            #expect(inSentence("Max connections") == "max connections")
            #expect(inSentence("PostgreSQL") == "PostgreSQL")
            #expect(inSentence("MCP pool") == "MCP pool")
            #expect(inSentence("Locale Provider") == "locale Provider", "only the first word is checked")
            #expect(inSentence("pg_stat_statements") == "pg_stat_statements")
            #expect(inSentence("").isEmpty)
        }
    }

    @Test func aFieldThatIsNilOnEitherSideIsNotAChange() async throws {
        try await withApp(app) { _ in
            let untracked = fingerprint()
            let tracked = withProvider(fingerprint())
            #expect(tracked.changes(from: untracked).isEmpty)
            #expect(untracked.changes(from: tracked).isEmpty)
            #expect(tracked.changes(from: tracked).isEmpty, "an equal value is not a change")
            #expect(tracked.auditMetadata(from: tracked) == ["changed": ""])
        }
    }

    @Test func theAuditMetadataNamesEachChangedKeyAndItsOldAndNewValue() async throws {
        try await withApp(app) { _ in
            let before = fingerprint()
            let after = fingerprint(version: "18.1", maxConnections: 300)
            #expect(
                after.changes(from: before) == [
                    .init(key: "server_version", label: "PostgreSQL", old: "16.4", new: "18.1"),
                    .init(key: "max_connections", label: "Max connections", old: "200", new: "300"),
                ])
            #expect(
                after.auditMetadata(from: before) == [
                    "changed": "server_version, max_connections",
                    "server_version": "16.4 → 18.1",
                    "max_connections": "200 → 300",
                ])
        }
    }

    /// A reading in which every value was read, with a dedicated MCP pool on its own role.
    private func fullReading() -> DatabaseProfileSnapshot {
        DatabaseProfileSnapshot(
            serverVersion: "16.4", serverVersionNumber: 160_004, dataChecksums: true, maxConnections: 200,
            statStatementsLoaded: false, serverEncoding: "UTF8", collation: "C", localeProvider: "icu",
            sizeBytes: 1_024, mcpPool: .separateRole, observedAt: Date(timeIntervalSince1970: 1_790_000_000))
    }

    @Test(arguments: [
        (DatabaseMCPPoolState.shared, false, false as Bool?),
        (.separateRole, true, true),
        (.sameRole, true, false),
        (.unavailable, true, nil),
    ])
    func eachMCPPoolStateSaysWhetherAPoolIsConfiguredAndOnItsOwnRole(
        state: DatabaseMCPPoolState, configured: Bool, separateRole: Bool?
    ) async throws {
        try await withApp(app) { _ in
            #expect(state.isConfigured == configured)
            #expect(state.isSeparateRole == separateRole)
        }
    }

    @Test func theMajorVersionIsTheVersionNumberOverTenThousand() async throws {
        try await withApp(app) { _ in
            var reading = fullReading()
            #expect(reading.majorVersion == 16)
            reading.serverVersionNumber = 90_624
            #expect(reading.majorVersion == 9)
            reading.serverVersionNumber = nil
            #expect(reading.majorVersion == nil)
        }
    }

    @Test func aFullReadingHasAFingerprintWithItsLocaleProviderAndNoMissingField() async throws {
        try await withApp(app) { _ in
            var reading = fullReading()
            #expect(
                reading.fingerprint
                    == DatabaseFingerprint(
                        serverVersion: "16.4", dataChecksums: true, maxConnections: 200, statStatementsLoaded: false,
                        serverEncoding: "UTF8", collation: "C", mcpPoolSeparateRole: true, localeProvider: "icu"))
            #expect(reading.missingFingerprintFields.isEmpty)

            // The locale provider and the size are not required.
            reading.localeProvider = nil
            reading.sizeBytes = nil
            reading.serverVersionNumber = nil
            #expect(reading.fingerprint?.localeProvider == nil)
            #expect(reading.fingerprint != nil)
            #expect(reading.missingFingerprintFields.isEmpty)
        }
    }

    @Test(arguments: [
        "server_version", "data_checksums", "max_connections", "pg_stat_statements", "server_encoding", "collation",
        "mcp_pool_separate_role",
    ])
    func aReadingWithOneTrackedValueMissingHasNoFingerprintAndNamesThatValue(key: String) async throws {
        try await withApp(app) { _ in
            var reading = fullReading()
            switch key {
            case "server_version": reading.serverVersion = nil
            case "data_checksums": reading.dataChecksums = nil
            case "max_connections": reading.maxConnections = nil
            case "pg_stat_statements": reading.statStatementsLoaded = nil
            case "server_encoding": reading.serverEncoding = nil
            case "collation": reading.collation = nil
            default: reading.mcpPool = .unavailable
            }
            #expect(reading.fingerprint == nil)
            #expect(reading.missingFingerprintFields == [key])
        }
    }

    @Test func aReadingWithEveryTrackedValueMissingNamesThemAllInOrder() async throws {
        try await withApp(app) { _ in
            let reading = DatabaseProfileSnapshot(mcpPool: .unavailable, observedAt: Date(timeIntervalSince1970: 0))
            #expect(reading.fingerprint == nil)
            #expect(
                reading.missingFingerprintFields == [
                    "server_version", "data_checksums", "max_connections", "pg_stat_statements", "server_encoding",
                    "collation", "mcp_pool_separate_role",
                ])
        }
    }
}
