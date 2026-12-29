// Tests/APITests/Admin/UserActivityMiddlewareTests.swift
//
// The activity-refresh debounce must stay strictly below the idle timeout, or
// SessionIdleTimeoutMiddleware logs out an actively-browsing user whose
// `last_seen_at` hasn't refreshed in time (regression: admin panel navigation
// signed users out after ~1 minute under a 1-minute test ceiling).

import Fluent
import Foundation
import Testing
import Vapor

@testable import APIServer

@Suite(.serialized) struct UserActivityMiddlewareTests {

    @Test func debounceStaysBelowShortTimeout() {
        // 1-minute test ceiling: debounce must be well under 60 s.
        let window = UserActivityMiddleware.debounceWindow(forIdleTimeoutSeconds: 60)
        #expect(window == 20)
        #expect(window < 60)
    }

    @Test func debounceCapsAtSixtyForLongTimeout() {
        // 30-minute production ceiling: keep the 60 s DB-write optimization.
        #expect(UserActivityMiddleware.debounceWindow(forIdleTimeoutSeconds: 30 * 60) == 60)
    }

    @Test func debounceStaysBelowTimeoutAcrossRange() {
        for timeout: TimeInterval in [30, 60, 90, 120, 300, 600, 1800] {
            let window = UserActivityMiddleware.debounceWindow(forIdleTimeoutSeconds: timeout)
            #expect(window < timeout, "debounce \(window) must be < timeout \(timeout)")
        }
    }

    @Test func disabledGateKeepsDefaultDebounce() {
        #expect(UserActivityMiddleware.debounceWindow(forIdleTimeoutSeconds: 0) == 60)
    }

    // MARK: - respond(to:chainingTo:)

    /// Sends one request through the middleware as `user`, optionally marked as
    /// a background poll.
    private func send(
        _ middleware: UserActivityMiddleware, as user: APIUser, on app: Application,
        backgroundRefresh: Bool = false
    ) async throws {
        let request = makeTestRequest(on: app, url: URI(path: "/admin/users"))
        if backgroundRefresh {
            request.headers.add(name: UserActivityMiddleware.backgroundRefreshHeader, value: "1")
        }
        request.auth.login(user)
        _ = try await middleware.respond(to: request, chainingTo: PassthroughResponder())
    }

    @Test func aFirstVisitStampsTheCallerAndNoOtherUser() async throws {
        try await withTestApp { app in
            let caller = try await makeTestUser(on: app, username: "activity_first", role: "student")
            let callerID = try caller.requireID()
            let other = try await makeTestUser(on: app, username: "activity_other", role: "student")
            let otherID = try other.requireID()
            let stale = Date().addingTimeInterval(-3600)
            other.lastSeenAt = stale
            try await other.save(on: app.db)

            let before = Date()
            let loaded = try #require(try await APIUser.find(callerID, on: app.db))
            #expect(loaded.lastSeenAt == nil)
            try await send(UserActivityMiddleware(debounceWindow: 60), as: loaded, on: app)

            // The authenticated instance carries the new value for the rest of
            // the request, and the row has it too.
            let inMemory = try #require(loaded.lastSeenAt)
            #expect(inMemory.timeIntervalSince(before) >= -1)
            let stored = try #require(try await APIUser.find(callerID, on: app.db)?.lastSeenAt)
            #expect(abs(stored.timeIntervalSince(inMemory)) < 1)

            // The update is scoped to the caller's row.
            let otherAfter = try #require(try await APIUser.find(otherID, on: app.db)?.lastSeenAt)
            #expect(abs(otherAfter.timeIntervalSince(stale)) < 1)
        }
    }

    @Test func aVisitInsideTheDebounceWindowWritesNothing() async throws {
        try await withTestApp { app in
            let user = try await makeTestUser(on: app, username: "activity_recent", role: "student")
            let userID = try user.requireID()
            let recent = Date().addingTimeInterval(-10)
            user.lastSeenAt = recent
            try await user.save(on: app.db)

            let loaded = try #require(try await APIUser.find(userID, on: app.db))
            try await send(UserActivityMiddleware(debounceWindow: 60), as: loaded, on: app)

            let stored = try #require(try await APIUser.find(userID, on: app.db)?.lastSeenAt)
            #expect(abs(stored.timeIntervalSince(recent)) < 1)
        }
    }

    @Test func activityEventsSkipPollsAndKeepOnePerWindowWithTheRole() async throws {
        try await withTestApp { app in
            let user = try await makeTestUser(on: app, username: "activity_events", role: "admin")
            let userID = try user.requireID()
            let middleware = UserActivityMiddleware(debounceWindow: 60)

            func events() async throws -> [APIUserActivityEvent] {
                try await APIUserActivityEvent.query(on: app.db).filter(\.$userID == userID).all()
            }

            // A background poll is not activity: no row.
            try await send(
                middleware, as: try #require(try await APIUser.find(userID, on: app.db)), on: app,
                backgroundRefresh: true)
            #expect(try await events().isEmpty)

            // Two genuine visits inside one throttle window: one row, for this
            // user, with the role at the time of the request.
            for _ in 0..<2 {
                try await send(middleware, as: try #require(try await APIUser.find(userID, on: app.db)), on: app)
            }
            let recorded = try await events()
            #expect(recorded.count == 1)
            #expect(try #require(recorded.first).role == "admin")
        }
    }
}
