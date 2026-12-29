import Foundation
import Testing
import VaporTesting

@testable import APIServer

/// JupyterLiteConfigFlagMiddleware injects `exposeAppInBrowser: "true"` into the
/// served JupyterLite `jupyter-lite.json` configs WITHOUT touching the checked-in
/// bundle (a verified build artifact). The flag makes `window.jupyterapp`
/// reachable in the editor iframe so the notebook page can create the per-student
/// working-copy directory in the Drive before save (JupyterLite 0.8's
/// `contents.save()` throws "Directory does not exist" otherwise). Pins:
///   1. the flag is injected into both the root and per-app configs;
///   2. an existing value is never overwritten;
///   3. a config without `jupyter-config-data` (or a non-config path) falls
///      through to the static file untouched — never a 500;
///   4. only a GET of a `jupyter-lite.json` under `/jupyterlite/`, with no
///      `..` in the path, is rewritten.
@Suite final class JupyterLiteConfigFlagMiddlewareTests {
    private let publicDir: String
    private let tempRoot: String

    init() throws {
        tempRoot =
            FileManager.default.temporaryDirectory
            .appendingPathComponent("chickadee-jlcfg-\(UUID().uuidString)").path
        publicDir = tempRoot + "/Public/"
        let fixtures: [(String, String)] = [
            (
                "jupyterlite/jupyter-lite.json",
                #"{"jupyter-config-data":{"appName":"JupyterLite","defaultKernelName":"python"}}"#
            ),
            (
                "jupyterlite/notebooks/jupyter-lite.json",
                #"{"jupyter-lite-schema-version":0,"jupyter-config-data":{"appUrl":"/notebooks"}}"#
            ),
            (
                "jupyterlite/already/jupyter-lite.json",
                #"{"jupyter-config-data":{"exposeAppInBrowser":"false"}}"#
            ),
            ("jupyterlite/weird/jupyter-lite.json", #"{"no-config-here":true}"#),
            ("jupyterlite/other.json", #"{"jupyter-config-data":{"x":1}}"#),
            (
                "jupyterlite/sw/jupyter-lite.json",
                #"{"jupyter-config-data":{"disabledExtensions":["@jupyterlite/application-extension:service-worker-manager"]}}"#
            ),
            (
                "jupyterlite/sw-exposed/jupyter-lite.json",
                #"{"jupyter-config-data":{"exposeAppInBrowser":"true","disabledExtensions":["@jupyterlite/application-extension:service-worker-manager","other:extension"]}}"#
            ),
            ("outside/jupyter-lite.json", #"{"jupyter-config-data":{"appName":"Outside"}}"#),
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

    private func makeApp(middlewareDirectory: String? = nil) async throws -> Application {
        let app = try await Application.make(.testing)
        app.middleware.use(JupyterLiteConfigFlagMiddleware(publicDirectory: middlewareDirectory ?? publicDir))
        app.middleware.use(FileMiddleware(publicDirectory: publicDir))
        return app
    }

    private func configData(_ res: TestResponse) -> [String: Any] {
        let obj = (try? JSONSerialization.jsonObject(with: Data(res.body.string.utf8))) as? [String: Any]
        return (obj?["jupyter-config-data"] as? [String: Any]) ?? [:]
    }

    @Test func injectsFlagIntoRootConfig() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "/jupyterlite/jupyter-lite.json") { res async in
                #expect(res.status == .ok)
                let cfg = self.configData(res)
                #expect(cfg["exposeAppInBrowser"] as? String == "true")
                #expect(cfg["defaultKernelName"] as? String == "python")  // existing keys preserved
            }
        }
    }

    @Test func injectsFlagIntoPerAppConfig() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "/jupyterlite/notebooks/jupyter-lite.json") { res async in
                #expect(res.status == .ok)
                let cfg = self.configData(res)
                #expect(cfg["exposeAppInBrowser"] as? String == "true")
                #expect(cfg["appUrl"] as? String == "/notebooks")
            }
        }
    }

    @Test func doesNotOverrideExistingValue() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "/jupyterlite/already/jupyter-lite.json") { res async in
                #expect(res.status == .ok)
                #expect(self.configData(res)["exposeAppInBrowser"] as? String == "false")  // left as-is
            }
        }
    }

    @Test func fallsThroughWhenNoConfigData() async throws {
        try await withApp(try await makeApp()) { app in
            // No jupyter-config-data → served as-is by FileMiddleware, never a 500.
            try await app.asyncTest(.GET, "/jupyterlite/weird/jupyter-lite.json") { res async in
                #expect(res.status == .ok)
                #expect(res.body.string.contains("no-config-here"))
                #expect(res.body.string.contains("exposeAppInBrowser") == false)
            }
        }
    }

    @Test func leavesNonJupyterLiteJsonUntouched() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "/jupyterlite/other.json") { res async in
                #expect(res.status == .ok)
                #expect(res.body.string.contains("exposeAppInBrowser") == false)
            }
        }
    }

    @Test func theRewrittenConfigIsJSONThatNoCacheKeeps() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "/jupyterlite/jupyter-lite.json") { res async in
                #expect(res.status == .ok)
                #expect(res.headers.contentType == .json)
                #expect(res.headers.first(name: "Cache-Control") == "no-cache")
            }
        }
    }

    @Test func aPublicDirectoryWithoutATrailingSlashStillResolves() async throws {
        let unslashed = String(publicDir.dropLast())
        try await withApp(try await makeApp(middlewareDirectory: unslashed)) { app in
            try await app.asyncTest(.GET, "/jupyterlite/jupyter-lite.json") { res async in
                #expect(res.status == .ok)
                #expect(self.configData(res)["exposeAppInBrowser"] as? String == "true")
            }
        }
    }

    @Test func onlyAGetRequestIsRewritten() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.POST, "/jupyterlite/jupyter-lite.json") { res async in
                // The static-file middleware serves the file as it is on disk.
                #expect(res.status == .ok)
                #expect(res.body.string.contains("exposeAppInBrowser") == false)
            }
        }
    }

    @Test func aConfigOutsideJupyterLiteIsNotRewritten() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "/outside/jupyter-lite.json") { res async in
                #expect(res.status == .ok)
                #expect(res.body.string.contains("Outside"))
                #expect(res.body.string.contains("exposeAppInBrowser") == false)
            }
        }
    }

    /// A path with `..` in it is never read by the middleware: the
    /// static-file middleware refuses it.
    @Test func aPathWithADotDotSegmentIsNotRewritten() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "/jupyterlite/notebooks/../jupyter-lite.json") { res async in
                #expect(res.status != .ok)
                #expect(res.body.string.contains("exposeAppInBrowser") == false)
            }
        }
    }

    /// With the server drive off, the exposeAppInBrowser flag alone still
    /// makes the middleware serve the rewritten config.
    @Test func theFlagIsInjectedWhenTheServerDriveIsOff() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(
                .GET, "/jupyterlite/jupyter-lite.json", headers: ["Cookie": "ck_server_drive=0"]
            ) { res async in
                #expect(res.status == .ok)
                let cfg = self.configData(res)
                #expect(cfg["exposeAppInBrowser"] as? String == "true")
                #expect(cfg[JupyterLiteConfigFlagMiddleware.serverDriveOption] == nil)
            }
        }
    }

    // MARK: - WebKit re-enables the service worker (its comlink kernel needs it)

    private static let safariUA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
        + "(KHTML, like Gecko) Version/18.2 Safari/605.1.15"
    private static let chromeUA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/149.0.0.0 Safari/537.36"

    @Test func webKitRequestEnablesTheServiceWorker() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(
                .GET, "/jupyterlite/sw/jupyter-lite.json",
                headers: ["User-Agent": Self.safariUA]
            ) { res async in
                #expect(res.status == .ok)
                let disabled = self.configData(res)["disabledExtensions"] as? [String] ?? []
                #expect(
                    !disabled.contains(JupyterLiteConfigFlagMiddleware.serviceWorkerManagerExtension),
                    "WebKit must re-enable the SW by removing its manager from disabledExtensions")
                #expect(res.headers["Vary"].contains { $0.contains("User-Agent") })
            }
        }
    }

    @Test func nonWebKitKeepsTheServiceWorkerDisabled() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(
                .GET, "/jupyterlite/sw/jupyter-lite.json",
                headers: ["User-Agent": Self.chromeUA]
            ) { res async in
                #expect(res.status == .ok)
                let disabled = self.configData(res)["disabledExtensions"] as? [String] ?? []
                #expect(
                    disabled.contains(JupyterLiteConfigFlagMiddleware.serviceWorkerManagerExtension),
                    "Chrome keeps the SAB-only path — the SW manager stays disabled")
            }
        }
    }

    /// WebKit with the server drive off and the flag already set: the removal
    /// of the SW manager alone makes the middleware serve the rewritten
    /// config, and every other disabled extension stays disabled.
    @Test func webKitRemovesOnlyTheServiceWorkerManager() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(
                .GET, "/jupyterlite/sw-exposed/jupyter-lite.json",
                headers: ["User-Agent": Self.safariUA, "Cookie": "ck_server_drive=0"]
            ) { res async in
                #expect(res.status == .ok)
                let disabled = self.configData(res)["disabledExtensions"] as? [String] ?? []
                #expect(disabled == ["other:extension"])
            }
        }
    }
}
