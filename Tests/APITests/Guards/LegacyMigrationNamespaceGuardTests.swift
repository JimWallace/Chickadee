// Tests/APITests/Guards/LegacyMigrationNamespaceGuardTests.swift
//
// The server refuses to boot on a database whose migration history uses a
// module-derived namespace from v0.4.200 or earlier (#2282). Replaces the
// tests of the old rename, which could no longer produce a working database.

import Fluent
import Foundation
import Testing
import Vapor

@testable import APIServer

@Suite(.serialized)
struct LegacyMigrationNamespaceGuardTests {

    private func migrationNames(_ db: any Database) async throws -> [String] {
        try await MigrationLog.query(on: db).all().map(\.name)
    }

    /// Our migrations record under the module-independent "chickadee." namespace
    /// (via `ChickadeeMigration`), not the module-qualified default. This is what
    /// makes a future module rename harmless.
    @Test func migrationsUseCanonicalChickadeeNamespace() async throws {
        let app = try await Application.make(.testing)
        try await withApp(app) { app in
            try await configureTestDatabase(app)
            let names = try await migrationNames(app.db)
            #expect(names.contains("chickadee.CreateUsers"))
            #expect(!names.contains { $0.hasPrefix("APIServer.") })
            #expect(!names.contains { $0.hasPrefix("chickadee_server.") })
        }
    }

    /// One history row under either legacy namespace stops the boot, and the
    /// error names it.
    @Test(arguments: ["chickadee_server.", "APIServer."])
    func refusesALegacyNamespace(_ prefix: String) async throws {
        let app = try await Application.make(.testing)
        try await withApp(app) { app in
            try await configureTestDatabase(app)
            let log = try #require(
                try await MigrationLog.query(on: app.db).filter(\.$name == "chickadee.CreateUsers").first())
            log.name = prefix + "CreateUsers"
            try await log.save(on: app.db)

            let error = try #require(throws: LegacyMigrationNamespaceError.self) {
                try refuseLegacyMigrationNamespace(on: app)
            }
            #expect(error.legacyRows == 1)
            #expect(error.description.contains(prefix + "CreateUsers"))
        }
    }

    /// On a normal (already-canonical) database the check passes and changes
    /// nothing.
    @Test func passesWhenNoLegacyRowsArePresent() async throws {
        let app = try await Application.make(.testing)
        try await withApp(app) { app in
            try await configureTestDatabase(app)
            let before = try await migrationNames(app.db).sorted()
            try refuseLegacyMigrationNamespace(on: app)
            let after = try await migrationNames(app.db).sorted()
            #expect(before == after)
        }
    }

    /// Every legacy row is counted, and the example is the smallest name, not
    /// the first row in the history.
    @Test func countsEveryLegacyRowAndNamesTheSmallest() async throws {
        let app = try await Application.make(.testing)
        try await withApp(app) { app in
            try await configureTestDatabase(app)
            let logs = try await MigrationLog.query(on: app.db).all()
            let first = try #require(logs.first { $0.name == "chickadee.CreateUsers" })
            let last = try #require(logs.last { $0.name.hasPrefix("chickadee.") && $0.name != "chickadee.CreateUsers" })
            let lastSuffix = String(last.name.dropFirst("chickadee.".count))
            first.name = "chickadee_server.CreateUsers"
            try await first.save(on: app.db)
            last.name = "APIServer." + lastSuffix
            try await last.save(on: app.db)

            let error = try #require(throws: LegacyMigrationNamespaceError.self) {
                try refuseLegacyMigrationNamespace(on: app)
            }
            #expect(error.legacyRows == 2)
            #expect(error.example == "APIServer." + lastSuffix)
            #expect(error.description.contains("records 2 migration(s)"))
        }
    }

    /// A database with no migration history (no `_fluent_migrations` table)
    /// passes the check, because there is no history to check.
    @Test func passesWhenThereIsNoMigrationTable() async throws {
        let app = try await Application.make(.testing)
        try await withApp(app) { app in
            try await configureTestDatabase(app)
            try await app.db.schema("_fluent_migrations").delete()
            #expect(throws: Never.self) {
                try refuseLegacyMigrationNamespace(on: app)
            }
        }
    }
}
