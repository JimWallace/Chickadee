import Fluent
import Testing
import VaporTesting

@testable import APIServer

@Suite struct COEPMiddlewareTests {

    /// Wires both isolation middlewares the way `AppMiddleware` does (which now
    /// passes `true` unconditionally); the parameter drives both on/off cases.
    private func makeApp(isolateNotebook: Bool = false) async throws -> Application {
        let app = try await Application.make(.testing)
        app.middleware.use(NotebookAssetIsolationMiddleware(enabled: isolateNotebook))
        app.middleware.use(COEPMiddleware(isolateNotebook: isolateNotebook))

        app.get("testsetups", ":testSetupID", "notebook") { _ in "notebook" }
        app.get("instructor", ":assignmentID", "validate") { _ in "validate" }
        app.get("instructor", ":assignmentID", "workbench") { _ in "workbench" }
        app.get("instructor", ":assignmentID", "edit") { _ in "edit" }
        app.get("jupyterlite", "notebooks", "index.html") { _ in "iframe" }
        app.get("python-grading-worker.js") { _ in "// python grading worker" }
        app.get("r-grading-worker.js") { _ in "// r grading worker" }
        app.get("freeze-watchdog-worker.js") { _ in "// freeze worker" }
        app.get("eval-worker.js") { _ in "// auto-compute worker" }
        app.get("plain") { _ in "plain" }

        return app
    }

    // MARK: - Flag OFF (default) preserves the long-standing behaviour

    @Test func notebookPageIsNotIsolatedByDefault() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "/testsetups/setup_123/notebook") { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: "Cross-Origin-Opener-Policy") == nil)
                #expect(res.headers.first(name: "Cross-Origin-Embedder-Policy") == nil)
            }
        }
    }

    @Test func jupyterliteAssetsAreNotIsolatedByDefault() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "/jupyterlite/notebooks/index.html") { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: "Cross-Origin-Embedder-Policy") == nil)
                #expect(res.headers.first(name: "Cross-Origin-Resource-Policy") == nil)
            }
        }
    }

    // MARK: - Flag ON isolates the editor page AND its iframe assets

    @Test func notebookPageIsIsolatedWhenEnabled() async throws {
        try await withApp(try await makeApp(isolateNotebook: true)) { app in
            try await app.asyncTest(.GET, "/testsetups/setup_123/notebook") { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: "Cross-Origin-Opener-Policy") == "same-origin")
                #expect(res.headers.first(name: "Cross-Origin-Embedder-Policy") == "require-corp")
            }
        }
    }

    @Test func jupyterliteAssetsAreIsolatedWhenEnabled() async throws {
        try await withApp(try await makeApp(isolateNotebook: true)) { app in
            try await app.asyncTest(.GET, "/jupyterlite/notebooks/index.html") { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: "Cross-Origin-Opener-Policy") == "same-origin")
                #expect(res.headers.first(name: "Cross-Origin-Embedder-Policy") == "require-corp")
                #expect(res.headers.first(name: "Cross-Origin-Resource-Policy") == "same-origin")
            }
        }
    }

    // MARK: - Always: validate isolated, unrelated pages untouched

    @Test func validatePageAlwaysReceivesCOEPHeaders() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "/instructor/assignment_123/validate") { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: "Cross-Origin-Opener-Policy") == "same-origin")
                #expect(res.headers.first(name: "Cross-Origin-Embedder-Policy") == "require-corp")
            }
        }
    }

    @Test func unrelatedPageNeverReceivesCOEPHeaders() async throws {
        try await withApp(try await makeApp(isolateNotebook: true)) { app in
            try await app.asyncTest(.GET, "/plain") { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: "Cross-Origin-Opener-Policy") == nil)
                #expect(res.headers.first(name: "Cross-Origin-Embedder-Policy") == nil)
            }
        }
    }

    // MARK: - App Web Worker scripts spawned by the isolated notebook page
    //
    // A dedicated worker created by a require-corp page must itself be served
    // with COEP, or the browser blocks the worker (ERR_BLOCKED_BY_RESPONSE) —
    // which silently broke browser grading + the freeze failover.

    @Test func isolatedPageWorkerScriptsReceiveCOEPWhenEnabled() async throws {
        try await withApp(try await makeApp(isolateNotebook: true)) { app in
            for path in [
                "/python-grading-worker.js", "/r-grading-worker.js", "/freeze-watchdog-worker.js",
            ] {
                try await app.asyncTest(.GET, path) { res async in
                    #expect(res.status == .ok)
                    #expect(
                        res.headers.first(name: "Cross-Origin-Embedder-Policy") == "require-corp",
                        "\(path) must carry COEP so an isolated page can spawn the worker")
                    #expect(
                        res.headers.first(name: "Cross-Origin-Resource-Policy") == "same-origin")
                }
            }
        }
    }

    /// The notebook page spawns each grading worker with its `?v=` cache-buster
    /// (`gradingWorkerFactory` in `grading-executors.js`). The allowlist is
    /// matched on the path, so the query does not hide the worker. A mutant
    /// that matched the whole URL, query included, survived every older test:
    /// they all request the worker with no query.
    @Test func aGradingWorkerWithItsCacheBusterReceivesCOEP() async throws {
        try await withApp(try await makeApp(isolateNotebook: true)) { app in
            try await app.asyncTest(
                .GET, "/python-grading-worker.js?v=0.6.1", headers: ["User-Agent": Self.chromeUA]
            ) { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: "Cross-Origin-Embedder-Policy") == "require-corp")
                #expect(res.headers.first(name: "Cross-Origin-Resource-Policy") == "same-origin")
            }
        }
    }

    @Test func autoComputeWorkerScriptIsNotForcedIsolated() async throws {
        // /eval-worker.js is spawned only by the (non-isolated) assignment
        // editor pages, so it must NOT be forced require-corp.
        try await withApp(try await makeApp(isolateNotebook: true)) { app in
            try await app.asyncTest(.GET, "/eval-worker.js?lang=python") { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: "Cross-Origin-Embedder-Policy") == nil)
            }
        }
    }

    @Test func workerScriptsAreNotIsolatedWhenDisabled() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "/python-grading-worker.js") { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: "Cross-Origin-Embedder-Policy") == nil)
            }
        }
    }

    // MARK: - WebKit gets the NON-isolated comlink + service-worker transport
    //
    // The kernel deadlocks on the SharedArrayBuffer/`coincident` path on WebKit,
    // so a WebKit User-Agent must NOT be cross-origin isolated even when the
    // editor is enabled. Chrome/Edge/Firefox keep the isolated path. The
    // responses also carry `Vary: User-Agent` so a shared cache can't hand one
    // engine's body to the other. See EditorBrowserEngine.

    private static let safariUA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
        + "(KHTML, like Gecko) Version/18.2 Safari/605.1.15"
    private static let chromeUA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/149.0.0.0 Safari/537.36"

    private func variesOnUserAgent(_ res: TestResponse) -> Bool {
        res.headers["Vary"].contains { $0.contains("User-Agent") }
    }

    @Test func notebookPageIsNotIsolatedForWebKit() async throws {
        try await withApp(try await makeApp(isolateNotebook: true)) { app in
            try await app.asyncTest(
                .GET, "/testsetups/setup_123/notebook",
                headers: ["User-Agent": Self.safariUA]
            ) { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: "Cross-Origin-Embedder-Policy") == nil)
                #expect(variesOnUserAgent(res))
            }
        }
    }

    @Test func notebookPageStaysIsolatedForChrome() async throws {
        try await withApp(try await makeApp(isolateNotebook: true)) { app in
            try await app.asyncTest(
                .GET, "/testsetups/setup_123/notebook",
                headers: ["User-Agent": Self.chromeUA]
            ) { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: "Cross-Origin-Embedder-Policy") == "require-corp")
                #expect(variesOnUserAgent(res))
            }
        }
    }

    @Test func iframeAssetsAreNotIsolatedForWebKit() async throws {
        try await withApp(try await makeApp(isolateNotebook: true)) { app in
            try await app.asyncTest(
                .GET, "/jupyterlite/notebooks/index.html",
                headers: ["User-Agent": Self.safariUA]
            ) { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: "Cross-Origin-Embedder-Policy") == nil)
            }
        }
    }

    @Test func iframeAssetsStayIsolatedForChrome() async throws {
        try await withApp(try await makeApp(isolateNotebook: true)) { app in
            try await app.asyncTest(
                .GET, "/jupyterlite/notebooks/index.html",
                headers: ["User-Agent": Self.chromeUA]
            ) { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: "Cross-Origin-Embedder-Policy") == "require-corp")
            }
        }
    }

    @Test func validatePageIsNotIsolatedForWebKit() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(
                .GET, "/instructor/assignment_123/validate",
                headers: ["User-Agent": Self.safariUA]
            ) { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: "Cross-Origin-Embedder-Policy") == nil)
            }
        }
    }

    // MARK: - Assignment workbench: the whole ancestor chain must be isolated

    // Cross-origin isolation is a property of the entire frame chain.  If the
    // workbench is not isolated, the JupyterLite editor iframe cannot be either
    // — `crossOriginIsolated` goes false inside it and the kernel silently
    // drops off SharedArrayBuffer onto the service-worker transport, with no
    // error anywhere.
    //
    // #1266 merged the workbench into one document, so the chain is one link
    // shorter: there is no `…/workbench/panel` wrapper to isolate any more.
    // The requirement on the workbench itself is unchanged, and these two tests
    // are the only place it is stated executably.

    @Test(arguments: [
        "/instructor/assignment_123/workbench"
    ])
    func workbenchChainIsIsolatedForChrome(path: String) async throws {
        try await withApp(try await makeApp(isolateNotebook: true)) { app in
            try await app.asyncTest(
                .GET, path, headers: ["User-Agent": Self.chromeUA]
            ) { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: "Cross-Origin-Opener-Policy") == "same-origin")
                #expect(res.headers.first(name: "Cross-Origin-Embedder-Policy") == "require-corp")
                #expect(variesOnUserAgent(res), "Isolation varies by engine, so the response must Vary")
            }
        }
    }

    @Test(arguments: [
        "/instructor/assignment_123/workbench"
    ])
    func workbenchChainIsNotIsolatedForWebKit(path: String) async throws {
        try await withApp(try await makeApp(isolateNotebook: true)) { app in
            try await app.asyncTest(
                .GET, path, headers: ["User-Agent": Self.safariUA]
            ) { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: "Cross-Origin-Embedder-Policy") == nil)
            }
        }
    }

    @Test func workbenchIsNotIsolatedWhenDisabled() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(
                .GET, "/instructor/assignment_123/workbench", headers: ["User-Agent": Self.chromeUA]
            ) { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: "Cross-Origin-Embedder-Policy") == nil)
            }
        }
    }

    /// Production passes `true`; the default is the unit-test seam, and it
    /// must leave the notebook and workbench pages unisolated.
    @Test func defaultInitDoesNotIsolateTheNotebook() {
        #expect(COEPMiddleware().isolateNotebook == false)
    }

    /// A query string is not part of the path, so it does not hide a page
    /// that needs isolation.
    @Test(arguments: [
        "/testsetups/setup_123/notebook?kernel=python",
        "/instructor/assignment_123/validate?run=1",
    ])
    func queryStringDoesNotHideAnIsolatedPage(path: String) async throws {
        try await withApp(try await makeApp(isolateNotebook: true)) { app in
            try await app.asyncTest(.GET, path, headers: ["User-Agent": Self.chromeUA]) { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: "Cross-Origin-Embedder-Policy") == "require-corp")
            }
        }
    }

    /// The notebook, workbench and validate rules match only their own route
    /// shapes: the right first component, three components, and the page name
    /// as the last component.
    @Test(arguments: [
        "/testsetups/setup_123/extra/notebook",
        "/submissions/setup_123/notebook",
        "/instructor/assignment_123/extra/workbench",
        "/courses/assignment_123/workbench",
        "/instructor/validate/edit",
    ])
    func lookalikeRoutesAreNotIsolated(path: String) async throws {
        let app = try await makeApp(isolateNotebook: true)
        app.get(path.split(separator: "/").map { PathComponent(stringLiteral: String($0)) }) { _ in
            "lookalike"
        }
        try await withApp(app) { app in
            try await app.asyncTest(.GET, path, headers: ["User-Agent": Self.chromeUA]) { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: "Cross-Origin-Opener-Policy") == nil)
                #expect(res.headers.first(name: "Cross-Origin-Embedder-Policy") == nil)
            }
        }
    }

    /// The editor rule matches the `/jupyterlite/` directory, not every path
    /// that starts with the same letters. A mutant that dropped the trailing
    /// slash from the prefix survived the older tests, which request only
    /// paths inside the directory.
    @Test func aPathThatOnlyStartsLikeTheEditorDirectoryIsNotIsolated() async throws {
        let app = try await makeApp(isolateNotebook: true)
        app.get("jupyterlite-old", "index.html") { _ in "lookalike" }
        try await withApp(app) { app in
            try await app.asyncTest(
                .GET, "/jupyterlite-old/index.html", headers: ["User-Agent": Self.chromeUA]
            ) { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: "Cross-Origin-Embedder-Policy") == nil)
                #expect(res.headers.first(name: "Cross-Origin-Resource-Policy") == nil)
            }
        }
    }

    /// The regression that matters most: the workbench rule must not widen to
    /// the rest of `/instructor/*`.  The standalone edit page is reached by
    /// every instructor on every assignment and has no business being isolated.
    @Test func plainEditPageStaysUnisolated() async throws {
        try await withApp(try await makeApp(isolateNotebook: true)) { app in
            try await app.asyncTest(
                .GET, "/instructor/assignment_123/edit", headers: ["User-Agent": Self.chromeUA]
            ) { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: "Cross-Origin-Opener-Policy") == nil)
                #expect(res.headers.first(name: "Cross-Origin-Embedder-Policy") == nil)
            }
        }
    }

    // MARK: - The header helpers on `Response`

    /// The helper replaces a value that is already on the response. With an
    /// added second value, `first(name:)` would still read the old value, and
    /// a browser would see two conflicting policies.
    @Test func isolationReplacesAnEarlierValueOfEachHeader() {
        let response = Response()
        response.headers.add(name: "Cross-Origin-Opener-Policy", value: "same-origin-allow-popups")
        response.headers.add(name: "Cross-Origin-Embedder-Policy", value: "unsafe-none")
        response.headers.add(name: "Cross-Origin-Resource-Policy", value: "cross-origin")
        response.setCrossOriginIsolationHeaders()
        #expect(response.headers["Cross-Origin-Opener-Policy"] == ["same-origin"])
        #expect(response.headers["Cross-Origin-Embedder-Policy"] == ["require-corp"])
        #expect(response.headers["Cross-Origin-Resource-Policy"] == ["same-origin"])
    }

    /// `Vary: User-Agent` is added to a `Vary` the response already has (for
    /// example `Accept-Encoding` from a precompressed asset), for every engine.
    @Test(arguments: [chromeUA, safariUA])
    func isolationKeepsAnEarlierVary(userAgent: String) async throws {
        try await withApp(try await Application.make(.testing)) { app in
            let request = Request(
                application: app, method: .GET, url: "/jupyterlite/notebooks/index.html",
                headers: ["User-Agent": userAgent], on: app.eventLoopGroup.next())
            let response = Response()
            response.headers.add(name: "Vary", value: "Accept-Encoding")
            response.applyCrossOriginIsolation(for: request)
            #expect(response.headers["Vary"] == ["Accept-Encoding", "User-Agent"])
        }
    }
}
