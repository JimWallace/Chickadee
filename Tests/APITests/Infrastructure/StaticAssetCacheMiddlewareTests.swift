import Core
import Testing
import VaporTesting

@testable import APIServer

@Suite struct StaticAssetCacheMiddlewareTests {

    private static let immutable = "public, max-age=31536000, immutable"

    private func makeApp() async throws -> Application {
        let app = try await Application.make(.testing)
        app.middleware.use(StaticAssetCacheMiddleware())
        app.get("styles.css") { _ -> Response in
            let res = Response(status: .ok)
            res.headers.contentType = HTTPMediaType(type: "text", subType: "css")
            res.body = .init(string: "body {}")
            return res
        }
        // Mirrors RunnerWasmCacheMiddleware's loader policy: a more specific
        // Cache-Control set further down the chain must survive.
        app.get("runner-core.js") { _ -> Response in
            let res = Response(status: .ok)
            res.headers.replaceOrAdd(name: .cacheControl, value: "no-cache")
            return res
        }
        app.get("page") { _ in "html" }
        app.post("styles.css") { _ in "posted" }
        app.get("cached.css") { _ in Response(status: .notModified) }
        app.get("missing.css") { _ in Response(status: .notFound) }
        return app
    }

    @Test func versionedAssetGetsImmutableCacheControl() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(
                .GET, "/styles.css?v=\(ChickadeeVersion.current)"
            ) { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: .cacheControl) == Self.immutable)
            }
        }
    }

    @Test func unversionedAssetKeepsDefaultRevalidation() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "/styles.css") { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: .cacheControl) == nil)
            }
        }
    }

    @Test func staleVersionIsNotStamped() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "/styles.css?v=0.0.0-stale") { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: .cacheControl) == nil)
            }
        }
    }

    @Test func existingCacheControlIsPreserved() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(
                .GET, "/runner-core.js?v=\(ChickadeeVersion.current)"
            ) { res async in
                #expect(res.headers.first(name: .cacheControl) == "no-cache")
            }
        }
    }

    @Test func nonAssetPathIsNotStamped() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(
                .GET, "/page?v=\(ChickadeeVersion.current)"
            ) { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: .cacheControl) == nil)
            }
        }
    }

    @Test func headRequestForVersionedAssetGetsImmutableCacheControl() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(
                .HEAD, "/styles.css?v=\(ChickadeeVersion.current)"
            ) { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: .cacheControl) == Self.immutable)
            }
        }
    }

    @Test func postToVersionedAssetPathIsNotStamped() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(
                .POST, "/styles.css?v=\(ChickadeeVersion.current)"
            ) { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: .cacheControl) == nil)
            }
        }
    }

    /// A conditional request that FileMiddleware answers with 304 is stamped
    /// too, so the browser stops revalidating after its first round trip.
    @Test func notModifiedVersionedAssetGetsImmutableCacheControl() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(
                .GET, "/cached.css?v=\(ChickadeeVersion.current)"
            ) { res async in
                #expect(res.status == .notModified)
                #expect(res.headers.first(name: .cacheControl) == Self.immutable)
            }
        }
    }

    /// An error must not be cached for a year: the asset can appear later
    /// under the same versioned URL.
    @Test func errorResponseForVersionedAssetIsNotStamped() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(
                .GET, "/missing.css?v=\(ChickadeeVersion.current)"
            ) { res async in
                #expect(res.status == .notFound)
                #expect(res.headers.first(name: .cacheControl) == nil)
            }
        }
    }

    @Test(arguments: [
        ("/styles.css", true),
        ("/app.js", true),
        ("/images/chickadee-icon-alt.png", true),
        ("/vendor/codemirror.js", true),
        ("/favicon.ico", true),
        ("/STYLES.CSS", true),
        ("/fonts/inter.woff2", true),
        ("/", false),
        ("/submissions/abc123", false),
        ("/testsetups/setup_1/notebook", false),
        ("/noextension", false),
        ("/css", false),
    ])
    func isCacheableAssetPath(path: String, expected: Bool) {
        #expect(StaticAssetCacheMiddleware.isCacheableAssetPath(path) == expected)
    }
}
