// Tests/APITests/LoginAttemptFixtures.swift
//
// Seeds and counts `login_attempts` rows. The rate limits read `Date()`, so a
// test controls the clock through the data: it seeds rows with an
// `occurredAt` inside or outside the window. `LoginLockoutRouteTests` (the
// /login limit and lockout) and `MCPOAuthRateLimitMiddlewareTests` (the
// back-channel OAuth limit) share these.

import Fluent
import Foundation

@testable import APIServer

/// Inserts `count` attempts under (`scope`, `key`), each at `date`.
func seedLoginAttempts(
    scope: String, key: String, count: Int, at date: Date, on db: any Database
) async throws {
    for _ in 0..<count {
        try await LoginAttempt(scope: scope, attemptKey: key, occurredAt: date).create(on: db)
    }
}

/// The number of attempts stored under (`scope`, `key`), at any time.
func loginAttemptCount(scope: String, key: String, on db: any Database) async throws -> Int {
    try await LoginAttempt.query(on: db)
        .filter(\.$scope == scope)
        .filter(\.$attemptKey == key)
        .count()
}
