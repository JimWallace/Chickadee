// Tests/APITests/MCP/MCPOAuthRateLimitMiddlewareTests.swift
//
// The per-IP limit in front of the back-channel OAuth POSTs
// (`MCPOAuthRateLimitMiddleware`). Each test mounts the middleware on a probe
// route of its own, so the cap and the trust of `X-Forwarded-For` are set by
// the test, not by the MCP configuration.
//
// The middleware reads `Date()`, so a test controls the clock through the
// data: it seeds `login_attempts` rows with an `occurredAt` inside or outside
// the minute. No test sleeps. With no socket peer and no trusted header, the
// client address is "unknown", so the key of a request is "mcp-oauth:unknown".
//
// Mutation batch 88 added this suite. Before it, no test reached the refusal:
// every OAuth test stays far under the default cap of 30, so a limiter that
// never refused, refused at the wrong count, or sent a 429 without
// `Retry-After` passed the whole suite.

import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import APIServer

@Suite(.serialized) struct MCPOAuthRateLimitMiddlewareTests {
    private let probe = "oauth-rate-limit-probe"

    /// Mounts a GET and a POST probe behind the middleware.
    private func mountProbe(_ app: Application, perMinute: Int, trustForwardedFor: Bool) {
        let limited = app.grouped(
            MCPOAuthRateLimitMiddleware(perMinute: perMinute, trustForwardedFor: trustForwardedFor))
        limited.post(PathComponent(stringLiteral: probe)) { _ in "reached" }
        limited.get(PathComponent(stringLiteral: probe)) { _ in "reached" }
    }

    private func send(
        _ app: Application, _ method: HTTPMethod, headers: HTTPHeaders = [:]
    ) async throws -> TestResponse {
        try await app.asyncSendRequest(method, "/\(probe)", headers: headers)
    }

    private func seed(_ app: Application, key: String, count: Int, at date: Date) async throws {
        try await seedLoginAttempts(scope: LoginAttempt.Scope.ip, key: key, count: count, at: date, on: app.db)
    }

    private func attemptCount(_ app: Application, key: String) async throws -> Int {
        try await loginAttemptCount(scope: LoginAttempt.Scope.ip, key: key, on: app.db)
    }

    // Kills: a limiter that never refuses, a cap one higher or one lower than
    // `perMinute`, another status than 429, and a refusal without its
    // `Retry-After: 60`, `Cache-Control: no-store` or `rate_limited` body. An
    // OAuth client reads the first two to know when to retry and that the
    // answer must not be cached.
    @Test func thePostAfterTheCapIsRefusedWithRetryAfterAndNoStore() async throws {
        try await withTestApp { app in
            mountProbe(app, perMinute: 2, trustForwardedFor: false)

            for _ in 0..<2 {
                let allowed = try await send(app, .POST)
                #expect(allowed.status == .ok)
                #expect(allowed.body.string == "reached")
            }

            let refused = try await send(app, .POST)
            #expect(refused.status == .tooManyRequests)
            #expect(refused.headers.first(name: "Retry-After") == "60")
            #expect(refused.headers.first(name: .cacheControl) == "no-store")
            #expect(refused.headers.contentType == .json)
            // `try?`, so a mutant that sends no body fails this expectation
            // and is not counted from a thrown decode error.
            let body = try? refused.content.decode([String: String].self)
            #expect(body == ["error": "rate_limited"])
            #expect(!refused.body.string.contains("reached"))
        }
    }

    // Kills: a limiter that also counts or refuses another method. Only the
    // back-channel POSTs are limited; a GET passes through and leaves no row.
    @Test func otherMethodsPassThroughAndAreNotCounted() async throws {
        try await withTestApp { app in
            mountProbe(app, perMinute: 1, trustForwardedFor: false)

            for _ in 0..<3 {
                let get = try await send(app, .GET)
                #expect(get.status == .ok)
            }
            let rowsAfterGets = try await attemptCount(app, key: "mcp-oauth:unknown")
            #expect(rowsAfterGets == 0)

            let post = try await send(app, .POST)
            #expect(post.status == .ok)
            let rowsAfterPost = try await attemptCount(app, key: "mcp-oauth:unknown")
            #expect(rowsAfterPost == 1)
        }
    }

    // Kills: a key without the "mcp-oauth:" prefix. The /login limiter keys
    // the same table on the bare address, so without the prefix a burst of
    // sign-in attempts would block an agent's token refresh, and the reverse.
    @Test func theKeyIsSeparateFromTheLoginLimit() async throws {
        try await withTestApp { app in
            mountProbe(app, perMinute: 2, trustForwardedFor: false)
            try await seed(app, key: "unknown", count: 5, at: Date().addingTimeInterval(-5))

            #expect(try await send(app, .POST).status == .ok)
            #expect(try await attemptCount(app, key: "mcp-oauth:unknown") == 1)
            #expect(try await attemptCount(app, key: "unknown") == 5)

            try await seed(app, key: "mcp-oauth:unknown", count: 1, at: Date().addingTimeInterval(-5))
            #expect(try await send(app, .POST).status == .tooManyRequests)
        }
    }

    // Kills: a window of 61 s or more, a window of 55 s or less, and a
    // request recorded well before now (one hour early, in batch 88). A row
    // 61 s old no longer counts and is pruned on the write; a row 55 s old
    // still counts.
    @Test func theWindowIsOneMinute() async throws {
        try await withTestApp { app in
            mountProbe(app, perMinute: 2, trustForwardedFor: false)
            try await seed(app, key: "mcp-oauth:unknown", count: 2, at: Date().addingTimeInterval(-61))

            #expect(try await send(app, .POST).status == .ok)
            #expect(try await attemptCount(app, key: "mcp-oauth:unknown") == 1)

            try await seed(app, key: "mcp-oauth:unknown", count: 1, at: Date().addingTimeInterval(-55))
            #expect(try await send(app, .POST).status == .tooManyRequests)
        }
    }

    // Kills: a limiter that ignores `trustForwardedFor`, in either direction.
    // Behind the proxy the last `X-Forwarded-For` entry is the client; without
    // the proxy the header is the caller's to choose and must not set the key.
    @Test func forwardedForSetsTheKeyOnlyWhenTrusted() async throws {
        let forwarded: HTTPHeaders = ["X-Forwarded-For": "198.51.100.1, 203.0.113.9"]

        try await withTestApp { app in
            mountProbe(app, perMinute: 2, trustForwardedFor: true)
            try await seed(app, key: "mcp-oauth:203.0.113.9", count: 2, at: Date().addingTimeInterval(-5))

            #expect(try await send(app, .POST, headers: forwarded).status == .tooManyRequests)
            #expect(try await attemptCount(app, key: "mcp-oauth:unknown") == 0)
        }

        try await withTestApp { app in
            mountProbe(app, perMinute: 2, trustForwardedFor: false)
            try await seed(app, key: "mcp-oauth:203.0.113.9", count: 2, at: Date().addingTimeInterval(-5))

            #expect(try await send(app, .POST, headers: forwarded).status == .ok)
            #expect(try await attemptCount(app, key: "mcp-oauth:unknown") == 1)
            #expect(try await attemptCount(app, key: "mcp-oauth:203.0.113.9") == 2)
        }
    }
}
