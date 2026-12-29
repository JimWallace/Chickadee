// Tests for the MCP OAuth reaper: expired authorization codes and
// revoked/expired grants are deleted, while live records are preserved.

import Fluent
import Foundation
import Testing
import VaporTesting

@testable import APIServer

@Suite struct MCPOAuthReaperTests {
    @Test func reapsExpiredCodesAndDeadGrantsKeepsLiveOnes() async throws {
        try await withTestApp { app in
            let now = Date()
            // user_id is a FK to users; use a real account for all rows.
            let uid = try await makeTestUser(on: app, username: "reaper-subject").requireID()

            // Authorization codes: one expired, one still live.
            try await MCPAuthorizationCode(
                codeHash: "code-expired", clientID: "c", userID: uid, redirectURI: "r",
                codeChallenge: "x", codeChallengeMethod: "S256", scope: "content:read",
                expiresAt: now.addingTimeInterval(-60)
            ).save(on: app.db)
            try await MCPAuthorizationCode(
                codeHash: "code-live", clientID: "c", userID: uid, redirectURI: "r",
                codeChallenge: "x", codeChallengeMethod: "S256", scope: "content:read",
                expiresAt: now.addingTimeInterval(60)
            ).save(on: app.db)

            // Grants: revoked, expired, and live.
            try await MCPGrant(
                userID: uid, clientID: "c", scope: "content:read",
                refreshTokenHash: "grant-revoked", expiresAt: now.addingTimeInterval(3600),
                revoked: true
            ).save(on: app.db)
            try await MCPGrant(
                userID: uid, clientID: "c", scope: "content:read",
                refreshTokenHash: "grant-expired", expiresAt: now.addingTimeInterval(-3600)
            ).save(on: app.db)
            try await MCPGrant(
                userID: uid, clientID: "c", scope: "content:read",
                refreshTokenHash: "grant-live", expiresAt: now.addingTimeInterval(3600)
            ).save(on: app.db)

            // Consent requests: one expired, one still live.
            try await MCPConsentRequest(
                tokenHash: "consent-expired", userID: uid, clientID: "c", redirectURI: "r",
                scope: "content:read", state: "", codeChallenge: "x", codeChallengeMethod: "S256",
                expiresAt: now.addingTimeInterval(-60)
            ).save(on: app.db)
            try await MCPConsentRequest(
                tokenHash: "consent-live", userID: uid, clientID: "c", redirectURI: "r",
                scope: "content:read", state: "", codeChallenge: "x", codeChallengeMethod: "S256",
                expiresAt: now.addingTimeInterval(60)
            ).save(on: app.db)

            try await reapExpiredMCPOAuthRecords(on: app.db, logger: app.logger, now: now)

            let codeHashes = try await MCPAuthorizationCode.query(on: app.db).all().map(\.codeHash)
            #expect(codeHashes == ["code-live"])
            let grantHashes = try await MCPGrant.query(on: app.db).all().map(\.refreshTokenHash).sorted()
            #expect(grantHashes == ["grant-live"])
            let consentHashes = try await MCPConsentRequest.query(on: app.db).all().map(\.tokenHash)
            #expect(consentHashes == ["consent-live"])
        }
    }

    @Test func theMonitorSweepReapsAnExpiredCodeAndKeepsALiveOne() async throws {
        try await withTestApp { app in
            let now = Date()
            let uid = try await makeTestUser(on: app, username: "reaper-monitor-subject").requireID()
            try await MCPAuthorizationCode(
                codeHash: "monitor-code-expired", clientID: "c", userID: uid, redirectURI: "r",
                codeChallenge: "x", codeChallengeMethod: "S256", scope: "content:read",
                expiresAt: now.addingTimeInterval(-60)
            ).save(on: app.db)
            try await MCPAuthorizationCode(
                codeHash: "monitor-code-live", clientID: "c", userID: uid, redirectURI: "r",
                codeChallenge: "x", codeChallengeMethod: "S256", scope: "content:read",
                expiresAt: now.addingTimeInterval(600)
            ).save(on: app.db)

            let monitor = app.mcpOAuthReaperMonitor
            #expect(monitor.name == "MCP OAuth reaper")
            await monitor.sweepOnce(application: app)

            let codeHashes = try await MCPAuthorizationCode.query(on: app.db).all().map(\.codeHash)
            #expect(codeHashes == ["monitor-code-live"])
        }
    }

    /// A consumed code or consent request can never be redeemed again, so the
    /// reaper drops it before its expiry. An unused one that has not expired
    /// stays.
    @Test func aConsumedCodeOrConsentRequestIsReapedBeforeItExpires() async throws {
        try await withTestApp { app in
            let now = Date()
            let uid = try await makeTestUser(on: app, username: "reaper-consumed-subject").requireID()
            for (hash, consumed) in [("code-consumed", true), ("code-unused", false)] {
                try await MCPAuthorizationCode(
                    codeHash: hash, clientID: "c", userID: uid, redirectURI: "r",
                    codeChallenge: "x", codeChallengeMethod: "S256", scope: "content:read",
                    expiresAt: now.addingTimeInterval(60), consumed: consumed
                ).save(on: app.db)
            }
            for (hash, consumed) in [("consent-consumed", true), ("consent-unused", false)] {
                try await MCPConsentRequest(
                    tokenHash: hash, userID: uid, clientID: "c", redirectURI: "r",
                    scope: "content:read", state: "", codeChallenge: "x", codeChallengeMethod: "S256",
                    expiresAt: now.addingTimeInterval(600), consumed: consumed
                ).save(on: app.db)
            }

            try await reapExpiredMCPOAuthRecords(on: app.db, logger: app.logger, now: now)

            let codeHashes = try await MCPAuthorizationCode.query(on: app.db).all().map(\.codeHash)
            #expect(codeHashes == ["code-unused"])
            let consentHashes = try await MCPConsentRequest.query(on: app.db).all().map(\.tokenHash)
            #expect(consentHashes == ["consent-unused"])
        }
    }

    /// The reaper sweeps hourly. A sweep takes the leader lease for two sweep
    /// intervals (`PeriodicSweepMonitor`), so the lease ends two hours after
    /// the sweep.
    @Test func theMonitorSweepsHourly() async throws {
        try await withTestApp { app in
            let monitor = app.mcpOAuthReaperMonitor
            let before = Date()
            await monitor.sweepOnce(application: app)
            let after = Date()

            let lease = try #require(try await SweepLease.find(monitor.name, on: app.db))
            #expect(lease.expiresAt >= before.addingTimeInterval(2 * 3600 - 1))
            #expect(lease.expiresAt <= after.addingTimeInterval(2 * 3600 + 1))
        }
    }

    @Test func aSweepLogsThatItIsComplete() async throws {
        try await withTestApp { app in
            let capture = CapturedLog()
            try await reapExpiredMCPOAuthRecords(on: app.db, logger: capture.logger)
            #expect(capture.messages(at: .debug, containing: "MCP OAuth reaper sweep complete").count == 1)
        }
    }
}
