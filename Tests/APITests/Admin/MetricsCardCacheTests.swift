import Foundation
import Testing
import Vapor

@testable import APIServer

@Suite struct MetricsCardCacheTests {
    private func emptyResponse(now: Date = Date()) -> MetricsCardSeriesResponse {
        MetricsCardSeriesResponse(generatedAt: now, windows: [])
    }

    /// A second call inside the TTL must return the cached value without
    /// running the (expensive) compute closure again.
    @Test func cachesWithinTTL() async throws {
        let cache = MetricsCardCache(ttl: 60)
        let counter = Counter()
        let base = Date(timeIntervalSince1970: 1_000)

        _ = try await cache.series(now: base) {
            await counter.increment()
            return emptyResponse()
        }
        _ = try await cache.series(now: base.addingTimeInterval(30)) {
            await counter.increment()
            return emptyResponse()
        }

        #expect(await counter.value == 1)
    }

    /// Past the TTL the cache recomputes.
    @Test func recomputesAfterTTL() async throws {
        let cache = MetricsCardCache(ttl: 60)
        let counter = Counter()
        let base = Date(timeIntervalSince1970: 1_000)

        _ = try await cache.series(now: base) {
            await counter.increment()
            return emptyResponse()
        }
        _ = try await cache.series(now: base.addingTimeInterval(61)) {
            await counter.increment()
            return emptyResponse()
        }

        #expect(await counter.value == 2)
    }

    /// Concurrent callers on a cold cache must coalesce onto one computation
    /// — this is what stops the heavy scan from stacking on the DB pool.
    @Test func concurrentCallersShareOneComputation() async throws {
        let cache = MetricsCardCache(ttl: 60)
        let counter = Counter()
        let base = Date(timeIntervalSince1970: 1_000)

        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    _ = try await cache.series(now: base) {
                        await counter.increment()
                        // Hold long enough that all callers pile up behind the
                        // single in-flight task.
                        try? await Task.sleep(for: .milliseconds(50))
                        return emptyResponse()
                    }
                }
            }
            try await group.waitForAll()
        }

        #expect(await counter.value == 1)
    }

    /// A failed computation is not cached: the next caller retries.
    @Test func doesNotCacheFailures() async throws {
        struct Boom: Error {}
        let cache = MetricsCardCache(ttl: 60)
        let counter = Counter()
        let base = Date(timeIntervalSince1970: 1_000)

        await #expect(throws: Boom.self) {
            _ = try await cache.series(now: base) {
                await counter.increment()
                throw Boom()
            }
        }
        _ = try await cache.series(now: base.addingTimeInterval(1)) {
            await counter.increment()
            return emptyResponse()
        }

        #expect(await counter.value == 2)
    }

    /// A call with no `now` is a call at the current time: it reads a series
    /// cached a moment ago, and a series it caches is fresh to a call that
    /// names the current time.
    @Test func theDefaultNowIsTheCurrentTime() async throws {
        let counter = Counter()

        let cachedWithANamedNow = MetricsCardCache(ttl: 60)
        _ = try await cachedWithANamedNow.series(now: Date()) {
            await counter.increment()
            return emptyResponse()
        }
        _ = try await cachedWithANamedNow.series {
            await counter.increment()
            return emptyResponse()
        }
        #expect(await counter.value == 1, "A default-now call reads a series cached just now")

        let cachedWithTheDefaultNow = MetricsCardCache(ttl: 60)
        _ = try await cachedWithTheDefaultNow.series {
            await counter.increment()
            return emptyResponse()
        }
        _ = try await cachedWithTheDefaultNow.series(now: Date()) {
            await counter.increment()
            return emptyResponse()
        }
        #expect(await counter.value == 2, "A series cached with the default now is fresh now")
    }

    /// The application keeps one cache, with a 60-second TTL, for every
    /// caller, and a cache assigned to it replaces that one.
    @Test func theApplicationKeepsOneCacheWithASixtySecondTTL() async throws {
        let app = try await makeTestingApplication { _ in }
        try await withApp(app) { app in
            let counter = Counter()
            let base = Date(timeIntervalSince1970: 1_000)

            _ = try await app.metricsCardCache.series(now: base) {
                await counter.increment()
                return emptyResponse()
            }
            _ = try await app.metricsCardCache.series(now: base.addingTimeInterval(59)) {
                await counter.increment()
                return emptyResponse()
            }
            #expect(await counter.value == 1, "A second access reads the same cache inside the TTL")
            _ = try await app.metricsCardCache.series(now: base.addingTimeInterval(61)) {
                await counter.increment()
                return emptyResponse()
            }
            #expect(await counter.value == 2, "The cache expires after 60 seconds")

            let replacement = MetricsCardCache(ttl: 5)
            app.metricsCardCache = replacement
            #expect(app.metricsCardCache === replacement)
        }
    }

    private actor Counter {
        private(set) var value = 0
        func increment() { value += 1 }
    }
}
