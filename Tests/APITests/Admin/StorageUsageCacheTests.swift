// Tests/APITests/Admin/StorageUsageCacheTests.swift
//
// Pins the storage-breakdown cache's contract (#1382 item 5): a TTL-fresh
// context is served without recomputing, expiry recomputes, concurrent
// callers coalesce onto one computation, and failures are never cached.

import Foundation
import Testing
import Vapor

@testable import APIServer

@Suite struct StorageUsageCacheTests {

    private actor ComputeCounter {
        private(set) var count = 0
        func bump() { count += 1 }
    }

    private static func makeContext(total: String) -> AdminStorageContext {
        AdminStorageContext(rows: [], totalFormatted: total, dbBackend: "postgres", assignments: [])
    }

    @Test func servesCachedContextWithinTTLAndRecomputesAfter() async throws {
        let cache = StorageUsageCache(ttl: 60)
        let counter = ComputeCounter()
        let start = Date()

        let first = try await cache.context(now: start) {
            await counter.bump()
            return Self.makeContext(total: "1 B")
        }
        let second = try await cache.context(now: start.addingTimeInterval(30)) {
            await counter.bump()
            return Self.makeContext(total: "2 B")
        }
        #expect(first.totalFormatted == "1 B")
        #expect(second.totalFormatted == "1 B", "A TTL-fresh context is served from cache")
        #expect(await counter.count == 1)

        let third = try await cache.context(now: start.addingTimeInterval(61)) {
            await counter.bump()
            return Self.makeContext(total: "3 B")
        }
        #expect(third.totalFormatted == "3 B", "An expired context recomputes")
        #expect(await counter.count == 2)
    }

    @Test func concurrentCallersCoalesceOntoOneComputation() async throws {
        let cache = StorageUsageCache(ttl: 60)
        let counter = ComputeCounter()

        let results = await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    try await cache.context {
                        await counter.bump()
                        try await Task.sleep(for: .milliseconds(50))
                        return Self.makeContext(total: "coalesced")
                    }.totalFormatted
                }
            }
            var collected: [String] = []
            while let value = try? await group.next() {
                collected.append(value)
            }
            return collected
        }

        #expect(results == ["coalesced", "coalesced", "coalesced", "coalesced"])
        #expect(await counter.count == 1, "Concurrent callers share one in-flight computation")
    }

    @Test func failuresAreNotCached() async throws {
        struct ComputeFailed: Error {}
        let cache = StorageUsageCache(ttl: 60)
        let counter = ComputeCounter()

        await #expect(throws: ComputeFailed.self) {
            try await cache.context {
                await counter.bump()
                throw ComputeFailed()
            }
        }
        let recovered = try await cache.context {
            await counter.bump()
            return Self.makeContext(total: "ok")
        }
        #expect(recovered.totalFormatted == "ok", "The next caller retries after a failure")
        #expect(await counter.count == 2)
    }

    /// A call with no `now` is a call at the current time: it reads a context
    /// cached a moment ago, and a context it caches is fresh to a call that
    /// names the current time.
    @Test func theDefaultNowIsTheCurrentTime() async throws {
        let counter = ComputeCounter()

        let cachedWithANamedNow = StorageUsageCache(ttl: 60)
        _ = try await cachedWithANamedNow.context(now: Date()) {
            await counter.bump()
            return Self.makeContext(total: "named")
        }
        let read = try await cachedWithANamedNow.context {
            await counter.bump()
            return Self.makeContext(total: "default")
        }
        #expect(read.totalFormatted == "named", "A default-now call reads a context cached just now")

        let cachedWithTheDefaultNow = StorageUsageCache(ttl: 60)
        _ = try await cachedWithTheDefaultNow.context {
            await counter.bump()
            return Self.makeContext(total: "default")
        }
        let reread = try await cachedWithTheDefaultNow.context(now: Date()) {
            await counter.bump()
            return Self.makeContext(total: "named")
        }
        #expect(reread.totalFormatted == "default", "A context cached with the default now is fresh now")
        #expect(await counter.count == 2)
    }

    /// The application keeps one cache, with a 60-second TTL, for the storage
    /// page and the MCP tool, and a cache assigned to it replaces that one.
    @Test func theApplicationKeepsOneCacheWithASixtySecondTTL() async throws {
        let app = try await makeTestingApplication { _ in }
        try await withApp(app) { app in
            let counter = ComputeCounter()
            let start = Date(timeIntervalSince1970: 1_000)

            _ = try await app.storageUsageCache.context(now: start) {
                await counter.bump()
                return Self.makeContext(total: "1 B")
            }
            let fresh = try await app.storageUsageCache.context(now: start.addingTimeInterval(59)) {
                await counter.bump()
                return Self.makeContext(total: "2 B")
            }
            #expect(fresh.totalFormatted == "1 B", "A second access reads the same cache inside the TTL")
            let expired = try await app.storageUsageCache.context(now: start.addingTimeInterval(61)) {
                await counter.bump()
                return Self.makeContext(total: "3 B")
            }
            #expect(expired.totalFormatted == "3 B", "The cache expires after 60 seconds")
            #expect(await counter.count == 2)

            let replacement = StorageUsageCache(ttl: 5)
            app.storageUsageCache = replacement
            #expect(app.storageUsageCache === replacement)
        }
    }
}
