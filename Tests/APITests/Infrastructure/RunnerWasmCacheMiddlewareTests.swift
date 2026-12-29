import Fluent
import Testing
import VaporTesting

@testable import APIServer

@Suite struct RunnerWasmCacheMiddlewareTests {

    private func makeApp() async throws -> Application {
        let app = try await Application.make(.testing)
        app.middleware.use(RunnerWasmCacheMiddleware())
        // Stand in for FileMiddleware's static-file responses.
        app.get("runner-wasm", "RunnerWasm.deadbeef.wasm") { _ in "wasmbytes" }
        app.get("runner-wasm", "runner-core.js") { _ in "loader" }
        app.get("styles.css") { _ in "css" }
        // Paths that only look like the runner's.
        app.get("vendor", "lib.wasm") { _ in "otherwasm" }
        app.get("runner-wasm-legacy", "RunnerWasm.old.wasm") { _ in "oldwasm" }
        app.get("runner-wasm", "README.txt") { _ in "readme" }
        // FileMiddleware sets its own headers; these stand in for them.
        app.get("runner-wasm", "RunnerWasm.served.wasm") { _ in
            Response(
                status: .ok,
                headers: [
                    "Content-Type": "application/octet-stream", "Cache-Control": "max-age=0",
                ],
                body: .init(string: "wasmbytes"))
        }
        app.get("runner-wasm", "served-core.js") { _ in
            Response(
                status: .ok,
                headers: ["Content-Type": "text/javascript", "Cache-Control": "max-age=0"],
                body: .init(string: "loader"))
        }
        return app
    }

    @Test func hashedWasmIsImmutableAndApplicationWasm() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "/runner-wasm/RunnerWasm.deadbeef.wasm") { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: .contentType) == "application/wasm")
                #expect(
                    res.headers.first(name: .cacheControl) == "public, max-age=31536000, immutable")
            }
        }
    }

    @Test func loaderRevalidates() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "/runner-wasm/runner-core.js") { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: .cacheControl) == "no-cache")
            }
        }
    }

    @Test func unrelatedAssetIsUntouched() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "/styles.css") { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: .cacheControl) == nil)
            }
        }
    }

    @Test func onlyTheRunnerFolderIsRewritten() async throws {
        // A wasm file elsewhere, and a folder whose name only starts with the
        // runner's, keep the headers that they came with.
        try await withApp(try await makeApp()) { app in
            for path in ["/vendor/lib.wasm", "/runner-wasm-legacy/RunnerWasm.old.wasm"] {
                try await app.asyncTest(.GET, path) { res async in
                    #expect(res.status == .ok)
                    #expect(res.headers.first(name: .cacheControl) == nil, "\(path)")
                    #expect(res.headers.first(name: .contentType) != "application/wasm", "\(path)")
                }
            }
        }
    }

    @Test func otherRunnerFilesAreUntouched() async throws {
        // Only the two artifacts have a policy. Any other file in the folder
        // keeps the default caching.
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "/runner-wasm/README.txt") { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: .cacheControl) == nil)
            }
        }
    }

    @Test func wasmHeadersReplaceTheStaticFileHeaders() async throws {
        // FileMiddleware already set a Content-Type and may set a
        // Cache-Control. A second value beside it would leave the browser
        // to choose, so the middleware must replace each, not add.
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "/runner-wasm/RunnerWasm.served.wasm") { res async in
                #expect(res.status == .ok)
                #expect(res.headers[.contentType] == ["application/wasm"])
                #expect(res.headers[.cacheControl] == ["public, max-age=31536000, immutable"])
            }
        }
    }

    @Test func loaderKeepsItsTypeAndGetsOneCachePolicy() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "/runner-wasm/served-core.js") { res async in
                #expect(res.status == .ok)
                #expect(res.headers[.contentType] == ["text/javascript"])
                #expect(res.headers[.cacheControl] == ["no-cache"])
            }
        }
    }
}
