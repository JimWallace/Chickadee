import Testing
import VaporTesting

@testable import APIServer

/// BundleAssetCacheMiddleware stamps cache policy on the editor-bundle assets
/// that ride the SLOW path (FileMiddleware) rather than the fast path — chiefly
/// /jupyterlite/jupyter-lite.json and the lab/notebooks/repl entry HTML. Pins:
///   1. stable-name bundle files (json, html) get `no-cache` so a deploy is
///      picked up on the next load instead of waiting on cache heuristics;
///   2. content-hashed chunks still get immutable caching;
///   3. paths outside /jupyterlite/ and /pyodide/ are left untouched.
@Suite final class BundleAssetCacheMiddlewareTests {
    private let publicDir: String
    private let tempRoot: String

    init() throws {
        tempRoot =
            FileManager.default.temporaryDirectory
            .appendingPathComponent("chickadee-bundlecache-\(UUID().uuidString)")
            .path
        publicDir = tempRoot + "/Public/"
        let fixtures: [(String, String)] = [
            ("jupyterlite/jupyter-lite.json", "{}"),
            ("jupyterlite/lab/index.html", "<html></html>"),
            ("jupyterlite/build/100.5a28c9e.js", "hashed-chunk"),
            ("styles.css", "body{}"),
        ]
        for (relativePath, contents) in fixtures {
            let absolute = publicDir + relativePath
            try FileManager.default.createDirectory(
                atPath: URL(fileURLWithPath: absolute).deletingLastPathComponent().path,
                withIntermediateDirectories: true)
            try contents.write(toFile: absolute, atomically: true, encoding: .utf8)
        }
    }

    deinit { try? FileManager.default.removeItem(atPath: tempRoot) }

    private func makeApp() async throws -> Application {
        let app = try await Application.make(.testing)
        app.middleware.use(BundleAssetCacheMiddleware())
        app.middleware.use(FileMiddleware(publicDirectory: publicDir))
        return app
    }

    @Test func stableNameBundleConfigRevalidates() async throws {
        try await withApp(try await makeApp()) { app in
            for path in ["/jupyterlite/jupyter-lite.json", "/jupyterlite/lab/index.html"] {
                try await app.asyncTest(.GET, path) { res async in
                    #expect(res.status == .ok)
                    #expect(res.headers.first(name: .cacheControl) == "no-cache")
                }
            }
        }
    }

    @Test func contentHashedSlowPathChunkIsImmutable() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "/jupyterlite/build/100.5a28c9e.js") { res async in
                #expect(res.status == .ok)
                #expect(
                    res.headers.first(name: .cacheControl)
                        == "public, max-age=31536000, immutable")
            }
        }
    }

    @Test func nonBundlePathsAreUntouched() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "/styles.css") { res async in
                #expect(res.status == .ok)
                // Not under /jupyterlite/ or /pyodide/, so this middleware adds nothing.
                #expect(res.headers.first(name: .cacheControl) == nil)
            }
        }
    }

    /// A HEAD request and a 304 revalidation get the same policy as a GET, so a
    /// revalidated copy keeps revalidating.
    @Test func headAndNotModifiedGetThePolicy() async throws {
        try await withApp(try await makeApp()) { app in
            var etag: String?
            try await app.asyncTest(.HEAD, "/jupyterlite/jupyter-lite.json") { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: .cacheControl) == "no-cache")
                etag = res.headers.first(name: .eTag)
            }
            let bundleETag = try #require(etag)
            try await app.asyncTest(
                .GET, "/jupyterlite/jupyter-lite.json", headers: ["If-None-Match": bundleETag]
            ) { res async in
                #expect(res.status == .notModified)
                #expect(res.headers.first(name: .cacheControl) == "no-cache")
            }
        }
    }

    /// A bundle path gets no policy on a write method, on a status other than
    /// 200 or 304 (here a 206 range response), or when the response already
    /// carries its own Cache-Control.
    @Test func otherBundleResponsesAreUntouched() async throws {
        let app = try await makeApp()
        app.post("jupyterlite", "echo") { _ in "posted" }
        app.get("jupyterlite", "own-policy") { _ in
            Response(status: .ok, headers: ["Cache-Control": "private, max-age=60"])
        }
        try await withApp(app) { app in
            try await app.asyncTest(.POST, "/jupyterlite/echo") { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: .cacheControl) == nil)
            }
            let rangeHeaders: HTTPHeaders = ["Range": "bytes=0-0"]
            try await app.asyncTest(.GET, "/jupyterlite/jupyter-lite.json", headers: rangeHeaders) { res async in
                #expect(res.status == .partialContent)
                #expect(res.headers.first(name: .cacheControl) == nil)
            }
            try await app.asyncTest(.GET, "/jupyterlite/own-policy") { res async in
                #expect(res.status == .ok)
                #expect(res.headers[.cacheControl] == ["private, max-age=60"])
            }
        }
    }

    @Test(arguments: [
        ("/jupyterlite/build/100.5a28c9e.js", true),
        ("/jupyterlite/build/100.5a28c9e.mjs", true),
        ("/jupyterlite/build/100.5a28c9e.css", true),
        ("/jupyterlite/build/100.5a28c9e.woff", true),
        ("/jupyterlite/build/100.5a28c9e.woff2", true),
        ("/jupyterlite/build/100.5a28c9e.CSS", true),
        ("/jupyterlite/build/style.min.5a28c9e.css", true),
        ("/jupyterlite/build/5a28c9e7.js", false),
        ("/jupyterlite/build/100.5a28c9.js", false),
        ("/jupyterlite/build/100.bundled.js", false),
        ("/jupyterlite/extensions/x/static/remoteEntry.c6732262d69c5d22.js", true),
        ("/jupyterlite/build/154.377fd2862adcf65a4294.js", true),
        ("/jupyterlite/jupyter-lite.json", false),
        ("/jupyterlite/extensions/x/static/pypi/all.json", false),
        ("/jupyterlite/extensions/x/static/pypi/pyodide_kernel-0.7.2-py3-none-any.whl", false),
        ("/pyodide/pyodide.asm.wasm", false),
        ("/pyodide/pyodide.asm.js", false),
        ("/jupyterlite/lab/index.html", false),
    ])
    func contentHashDetection(path: String, expected: Bool) {
        #expect(BundleAssetCacheMiddleware.isContentHashed(path) == expected)
    }
}
