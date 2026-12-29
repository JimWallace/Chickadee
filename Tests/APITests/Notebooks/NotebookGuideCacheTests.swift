// Tests/APITests/Notebooks/NotebookGuideCacheTests.swift
//
// The per-student guide cache: a hit inside the lifetime, a rebuild at and
// after it, and least-recently-used eviction past the entry limit. The route
// suites (`NotebookGuideRoutesTests`, `WorkbenchPreviewRoutesTests`) read the
// guide through the cache, but each request there builds a new key, so they
// cannot see a hit, an expiry or an eviction.

import Foundation
import Testing

@testable import APIServer

@Suite struct NotebookGuideCacheTests {

    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func key(_ setupID: String) -> NotebookGuideCache.Key {
        NotebookGuideCache.Key(
            userID: UUID(uuidString: "00000000-0000-0000-0000-000000000001") ?? UUID(),
            setupID: setupID, submissionID: nil, graded: false, manifestDigest: "digest")
    }

    /// A guide that names `tag`, so a test can tell which build it came from.
    private func guide(_ tag: String) -> NotebookGuide {
        NotebookGuide(
            version: NotebookGuide.currentVersion, language: tag, attempt: nil, tasks: [],
            starterSources: [:], reflections: [])
    }

    /// Counts the builds, and returns a guide named for each.
    private actor Builds {
        private(set) var count = 0
        func next() -> String {
            count += 1
            return "build-\(count)"
        }
    }

    private func read(
        _ cache: NotebookGuideCache, _ setupID: String, at seconds: TimeInterval, builds: Builds
    ) async -> String? {
        let made = await cache.guide(for: key(setupID), now: start.addingTimeInterval(seconds)) {
            guide(await builds.next())
        }
        return made.language
    }

    @Test func aReadInsideTheLifetimeIsAHitAndAReadAtTheLifetimeRebuilds() async {
        let cache = NotebookGuideCache(maxEntries: 4, lifetime: 120)
        let builds = Builds()

        #expect(await read(cache, "a", at: 0, builds: builds) == "build-1")
        #expect(await read(cache, "a", at: 119, builds: builds) == "build-1")
        #expect(await builds.count == 1)
        // An entry is fresh while its age is below the lifetime, so exactly
        // 120 seconds is stale.
        #expect(await read(cache, "a", at: 120, builds: builds) == "build-2")
        // The rebuilt entry starts a new lifetime from the time it was made.
        #expect(await read(cache, "a", at: 239, builds: builds) == "build-2")
        #expect(await builds.count == 2)
    }

    @Test func eachKeyHasItsOwnEntry() async {
        let cache = NotebookGuideCache(maxEntries: 4, lifetime: 120)
        let builds = Builds()

        #expect(await read(cache, "a", at: 0, builds: builds) == "build-1")
        #expect(await read(cache, "b", at: 1, builds: builds) == "build-2")
        #expect(await read(cache, "a", at: 2, builds: builds) == "build-1")
        #expect(await read(cache, "b", at: 3, builds: builds) == "build-2")
        #expect(await builds.count == 2)
    }

    @Test func pastTheLimitTheLeastRecentlyUsedEntryGoes() async {
        let cache = NotebookGuideCache(maxEntries: 2, lifetime: 120)
        let builds = Builds()

        _ = await read(cache, "a", at: 0, builds: builds)
        _ = await read(cache, "b", at: 1, builds: builds)
        // A hit makes "a" the most recently used, so "b" is the oldest.
        #expect(await read(cache, "a", at: 2, builds: builds) == "build-1")
        // A third key makes three entries against a limit of two.
        #expect(await read(cache, "c", at: 3, builds: builds) == "build-3")
        #expect(await builds.count == 3)

        // "a" and "c" stay. "b" went, so it is built again.
        #expect(await read(cache, "a", at: 4, builds: builds) == "build-1")
        #expect(await read(cache, "c", at: 5, builds: builds) == "build-3")
        #expect(await builds.count == 3)
        #expect(await read(cache, "b", at: 6, builds: builds) == "build-4")
    }

    @Test func aCacheAtItsLimitKeepsEveryEntry() async {
        let cache = NotebookGuideCache(maxEntries: 2, lifetime: 120)
        let builds = Builds()

        _ = await read(cache, "a", at: 0, builds: builds)
        _ = await read(cache, "b", at: 1, builds: builds)
        #expect(await read(cache, "a", at: 2, builds: builds) == "build-1")
        #expect(await read(cache, "b", at: 3, builds: builds) == "build-2")
        #expect(await builds.count == 2)
    }

    @Test func aRebuildOfAnExpiredEntryDoesNotEvictAnotherKey() async {
        let cache = NotebookGuideCache(maxEntries: 2, lifetime: 120)
        let builds = Builds()

        _ = await read(cache, "a", at: 0, builds: builds)
        _ = await read(cache, "b", at: 100, builds: builds)
        // "a" is stale and is built again under the same key: still two
        // entries, so nothing is evicted.
        #expect(await read(cache, "a", at: 150, builds: builds) == "build-3")
        #expect(await read(cache, "b", at: 151, builds: builds) == "build-2")
        #expect(await read(cache, "a", at: 152, builds: builds) == "build-3")
        #expect(await builds.count == 3)
    }

    @Test func aLimitBelowOneStillKeepsOneEntry() async {
        let cache = NotebookGuideCache(maxEntries: 0, lifetime: 120)
        let builds = Builds()

        #expect(await read(cache, "a", at: 0, builds: builds) == "build-1")
        #expect(await read(cache, "a", at: 1, builds: builds) == "build-1")
        #expect(await read(cache, "b", at: 2, builds: builds) == "build-2")
        #expect(await read(cache, "a", at: 3, builds: builds) == "build-3")
        #expect(await builds.count == 3)
    }
}
