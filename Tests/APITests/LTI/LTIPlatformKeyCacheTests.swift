// Tests/APITests/LTI/LTIPlatformKeyCacheTests.swift
//
// The platform key cache: fetch once, reuse, fetch again once when a platform
// rotates its key, and never refetch faster than the floor. The last test runs
// the live fetch against a local server.

import Foundation
import Synchronization
import Testing
import Vapor

@testable import APIServer

@Suite(.timeLimit(.minutes(1))) struct LTIPlatformKeyCacheTests {
    /// Counts fetches and serves whichever key set is current.
    final class FakeKeyServer: Sendable {
        let fetches = Mutex(0)
        let current: Mutex<String>

        let delay: Duration

        init(_ json: String, delay: Duration = .zero) {
            current = Mutex(json)
            self.delay = delay
        }

        var fetch: LTIPlatformKeyCache.Fetch {
            { _ in
                self.fetches.withLock { $0 += 1 }
                // A slow platform keeps the fetch in flight while other
                // launches arrive.
                if self.delay > .zero { try await Task.sleep(for: self.delay) }
                return self.current.withLock { $0 }
            }
        }
    }

    /// Verifies `tokens` at the same time and returns the nonces in order.
    private func verifyConcurrently(
        _ tokens: [String], cache: LTIPlatformKeyCache, platformID: UUID, now: Date
    ) async throws -> [String?] {
        try await withThrowingTaskGroup(of: (Int, String?).self) { group in
            for (index, token) in tokens.enumerated() {
                group.addTask {
                    let claims = try await cache.verify(token, platformID: platformID, jwksURL: "u", now: now)
                    return (index, claims.nonce)
                }
            }
            var nonces = [String?](repeating: nil, count: tokens.count)
            for try await (index, nonce) in group { nonces[index] = nonce }
            return nonces
        }
    }

    @Test func concurrentFirstLaunchesShareOneFetch() async throws {
        let platform = try await LTITestPlatform.make()
        defer { platform.cleanUp() }
        let server = FakeKeyServer(try await platform.jwksJSON(), delay: .milliseconds(500))
        let cache = LTIPlatformKeyCache(fetch: server.fetch)
        let nonces = (0..<8).map { "n\($0)" }
        var tokens: [String] = []
        for nonce in nonces {
            tokens.append(try await platform.sign(LTITestPlatform.claims(nonce: nonce)))
        }

        let verified = try await verifyConcurrently(tokens, cache: cache, platformID: UUID(), now: Date())
        #expect(verified == nonces)
        #expect(server.fetches.withLock { $0 } == 1)
    }

    @Test func concurrentLaunchesAfterARotationShareOneRefetch() async throws {
        let old = try await LTITestPlatform.make()
        let new = try await LTITestPlatform.make()
        defer {
            old.cleanUp()
            new.cleanUp()
        }
        let server = FakeKeyServer(try await old.jwksJSON())
        let cache = LTIPlatformKeyCache(fetch: server.fetch)
        let id = UUID()
        let start = Date()
        _ = try await cache.verify(
            try await old.sign(LTITestPlatform.claims(nonce: "a")), platformID: id, jwksURL: "u", now: start)

        let rotated = try await new.jwksJSON()
        server.current.withLock { $0 = rotated }
        let nonces = (0..<8).map { "r\($0)" }
        var tokens: [String] = []
        for nonce in nonces {
            tokens.append(try await new.sign(LTITestPlatform.claims(nonce: nonce)))
        }
        let later = start.addingTimeInterval(LTIPlatformKeyCache.refetchFloor + 1)

        let verified = try await verifyConcurrently(tokens, cache: cache, platformID: id, now: later)
        #expect(verified == nonces)
        #expect(server.fetches.withLock { $0 } == 2)
    }

    @Test func keySetIsFetchedOnceAndReused() async throws {
        let platform = try await LTITestPlatform.make()
        defer { platform.cleanUp() }
        let server = FakeKeyServer(try await platform.jwksJSON())
        let cache = LTIPlatformKeyCache(fetch: server.fetch)
        let id = UUID()
        for nonce in ["a", "b"] {
            let token = try await platform.sign(LTITestPlatform.claims(nonce: nonce))
            let claims = try await cache.verify(token, platformID: id, jwksURL: "https://lms/jwks")
            #expect(claims.nonce == nonce)
        }
        #expect(server.fetches.withLock { $0 } == 1)
    }

    @Test func rotatedKeyIsPickedUpByOneRefetch() async throws {
        let old = try await LTITestPlatform.make()
        let new = try await LTITestPlatform.make()
        defer {
            old.cleanUp()
            new.cleanUp()
        }
        let server = FakeKeyServer(try await old.jwksJSON())
        let cache = LTIPlatformKeyCache(fetch: server.fetch)
        let id = UUID()
        let start = Date()
        _ = try await cache.verify(
            try await old.sign(LTITestPlatform.claims(nonce: "a")), platformID: id, jwksURL: "u", now: start)

        let rotated = try await new.jwksJSON()
        server.current.withLock { $0 = rotated }
        let later = start.addingTimeInterval(LTIPlatformKeyCache.refetchFloor + 1)
        let claims = try await cache.verify(
            try await new.sign(LTITestPlatform.claims(nonce: "b")), platformID: id, jwksURL: "u", now: later)
        #expect(claims.nonce == "b")
        #expect(server.fetches.withLock { $0 } == 2)
    }

    @Test func refetchWaitsForTheFloor() async throws {
        let platform = try await LTITestPlatform.make()
        let impostor = try await LTITestPlatform.make()
        defer {
            platform.cleanUp()
            impostor.cleanUp()
        }
        let server = FakeKeyServer(try await platform.jwksJSON())
        let cache = LTIPlatformKeyCache(fetch: server.fetch)
        let token = try await impostor.sign(LTITestPlatform.claims(nonce: "a"))
        await #expect(throws: (any Error).self) {
            _ = try await cache.verify(token, platformID: UUID(), jwksURL: "u")
        }
        #expect(server.fetches.withLock { $0 } == 1)
    }

    /// Batch 146 hand mutants: the cache never expires, and an entry records
    /// the wall clock instead of `now`. A key set that is at least `lifetime`
    /// old is fetched again, even when the platform did not rotate its key. Fixed
    /// dates far from the wall clock tell `now` from `Date()`.
    @Test func keySetIsFetchedAgainOnceItsLifetimeEnds() async throws {
        let platform = try await LTITestPlatform.make()
        defer { platform.cleanUp() }
        let server = FakeKeyServer(try await platform.jwksJSON())
        let cache = LTIPlatformKeyCache(fetch: server.fetch)
        let id = UUID()
        let start = Date(timeIntervalSince1970: 1_000_000_000)
        let times = [start, start.addingTimeInterval(LTIPlatformKeyCache.lifetime - 1)]
        for (index, now) in times.enumerated() {
            let token = try await platform.sign(LTITestPlatform.claims(nonce: "n\(index)"))
            _ = try await cache.verify(token, platformID: id, jwksURL: "u", now: now)
        }
        #expect(server.fetches.withLock { $0 } == 1)

        let token = try await platform.sign(LTITestPlatform.claims(nonce: "late"))
        let claims = try await cache.verify(
            token, platformID: id, jwksURL: "u", now: start.addingTimeInterval(LTIPlatformKeyCache.lifetime))
        #expect(claims.nonce == "late")
        #expect(server.fetches.withLock { $0 } == 2)
    }

    /// Batch 146 hand mutant: the floor test is `>` instead of `>=`. A
    /// rotated key is picked up by a token that arrives exactly at the floor.
    @Test func rotatedKeyIsPickedUpExactlyAtTheFloor() async throws {
        let old = try await LTITestPlatform.make()
        let new = try await LTITestPlatform.make()
        defer {
            old.cleanUp()
            new.cleanUp()
        }
        let server = FakeKeyServer(try await old.jwksJSON())
        let cache = LTIPlatformKeyCache(fetch: server.fetch)
        let id = UUID()
        let start = Date()
        _ = try await cache.verify(
            try await old.sign(LTITestPlatform.claims(nonce: "a")), platformID: id, jwksURL: "u", now: start)

        let rotated = try await new.jwksJSON()
        server.current.withLock { $0 = rotated }
        let claims = try await cache.verify(
            try await new.sign(LTITestPlatform.claims(nonce: "b")), platformID: id, jwksURL: "u",
            now: start.addingTimeInterval(LTIPlatformKeyCache.refetchFloor))
        #expect(claims.nonce == "b")
        #expect(server.fetches.withLock { $0 } == 2)
    }

    /// Serves one key set per URL and records each URL it was asked for.
    final class KeySetsByURL: Sendable {
        let requested = Mutex<[String]>([])
        let keySets: [String: String]
        let delay: Duration

        init(_ keySets: [String: String], delay: Duration = .zero) {
            self.keySets = keySets
            self.delay = delay
        }

        var fetch: LTIPlatformKeyCache.Fetch {
            { url in
                self.requested.withLock { $0.append(url) }
                if self.delay > .zero { try await Task.sleep(for: self.delay) }
                return self.keySets[url] ?? ""
            }
        }
    }

    /// Batch 146 hand mutant: the cache ignores the key-set URL. When an admin
    /// changes a platform's URL, the next launch reads the new URL at once.
    /// It must not wait for the lifetime or for the refetch floor.
    @Test func aChangedKeySetURLIsFetchedAtOnce() async throws {
        let old = try await LTITestPlatform.make()
        let new = try await LTITestPlatform.make()
        defer {
            old.cleanUp()
            new.cleanUp()
        }
        let server = KeySetsByURL([
            "https://old/jwks": try await old.jwksJSON(), "https://new/jwks": try await new.jwksJSON(),
        ])
        let cache = LTIPlatformKeyCache(fetch: server.fetch)
        let id = UUID()
        let now = Date()
        _ = try await cache.verify(
            try await old.sign(LTITestPlatform.claims(nonce: "a")), platformID: id, jwksURL: "https://old/jwks",
            now: now)
        let claims = try await cache.verify(
            try await new.sign(LTITestPlatform.claims(nonce: "b")), platformID: id, jwksURL: "https://new/jwks",
            now: now)
        #expect(claims.nonce == "b")
        #expect(server.requested.withLock { $0 } == ["https://old/jwks", "https://new/jwks"])
    }

    /// Batch 146 hand mutant: the in-flight fetch is keyed by the platform
    /// alone. A launch for a new key-set URL must not join a fetch of the old
    /// URL that is still in flight.
    @Test func concurrentLaunchesForTwoKeySetURLsDoNotShareAFetch() async throws {
        let first = try await LTITestPlatform.make()
        let second = try await LTITestPlatform.make()
        defer {
            first.cleanUp()
            second.cleanUp()
        }
        let server = KeySetsByURL(
            ["u1": try await first.jwksJSON(), "u2": try await second.jwksJSON()], delay: .milliseconds(500))
        let cache = LTIPlatformKeyCache(fetch: server.fetch)
        let id = UUID()
        let now = Date()
        let tokens = [
            ("u1", try await first.sign(LTITestPlatform.claims(nonce: "one"))),
            ("u2", try await second.sign(LTITestPlatform.claims(nonce: "two"))),
        ]
        let nonces = try await withThrowingTaskGroup(of: String?.self) { group in
            for (url, token) in tokens {
                group.addTask { try await cache.verify(token, platformID: id, jwksURL: url, now: now).nonce }
            }
            var nonces: Set<String?> = []
            for try await nonce in group { nonces.insert(nonce) }
            return nonces
        }
        #expect(nonces == ["one", "two"])
        #expect(Set(server.requested.withLock { $0 }) == ["u1", "u2"])
    }

    /// Batch 146 hand mutants on the live fetch of `ltiPlatformKeyCache`: a
    /// non-200 answer is read as a key set, a body over the cap escapes as a
    /// transport error, and each read of the property makes a new cache. The
    /// other tests replace the fetch, so only this one runs it.
    @Test func liveFetchReadsTheKeySetAndNamesEachRefusal() async throws {
        let platform = try await LTITestPlatform.make()
        defer { platform.cleanUp() }
        let jwks = try await platform.jwksJSON()
        // Counts the requests that reach the server's key-set route.
        let keySet = FakeKeyServer(jwks)
        let routes: (Application) -> Void = { server in
            server.get("jwks") { _ async throws -> Response in
                Response(status: .ok, body: .init(string: try await keySet.fetch("jwks")))
            }
            // A valid key set behind a 404: only the status check refuses it.
            server.get("missing") { _ async -> Response in
                Response(status: .notFound, body: .init(string: jwks))
            }
            server.get("large") { _ async -> Response in
                Response(
                    status: .ok,
                    body: .init(string: String(repeating: "x", count: LTIHTTPTransport.maximumBodyBytes + 1))
                )
            }
        }
        try await LTITestPlatform.withLocalServer(routes: routes) { base, app in
            let id = UUID()
            for nonce in ["a", "b"] {
                let token = try await platform.sign(LTITestPlatform.claims(nonce: nonce))
                let claims = try await app.ltiPlatformKeyCache.verify(token, platformID: id, jwksURL: base + "/jwks")
                #expect(claims.nonce == nonce)
            }
            #expect(keySet.fetches.withLock { $0 } == 1)

            let token = try await platform.sign(LTITestPlatform.claims(nonce: "c"))
            await #expect(throws: LTIServiceError.rejected(.keySet, status: 404)) {
                _ = try await app.ltiPlatformKeyCache.verify(token, platformID: UUID(), jwksURL: base + "/missing")
            }
            await #expect(throws: LTIServiceError.responseTooLarge(.keySet)) {
                _ = try await app.ltiPlatformKeyCache.verify(token, platformID: UUID(), jwksURL: base + "/large")
            }
        }
    }
}
