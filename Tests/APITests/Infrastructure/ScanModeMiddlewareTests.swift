import Fluent
import Foundation
import Testing
import VaporTesting

@testable import APIServer

@Suite struct ScanModeMiddlewareTests {

    private func makeApp(scanEnabled: Bool) async throws -> Application {
        let app = try await Application.make(.testing)
        app.middleware.use(
            ScanModeMiddleware(
                configuration: ScanModeConfiguration(enabled: scanEnabled)
            )
        )

        app.post("login") { _ in "login-ok" }
        app.post("api", "v1", "submissions") { _ in "would-submit" }
        app.post("api", "v1", "submissions", "file") { _ in "would-submit-file" }
        app.post("api", "v1", "testsetups") { _ in "would-upload" }
        app.post("instructor", ":id", "retest") { _ in "would-retest" }
        app.post("admin", "users", ":id", "delete") { _ in "would-delete" }
        app.post("admin", "users", ":id", "role") { _ in "would-role-change" }
        app.post("testsetups", ":id", "submit") { _ in "would-submit-browser" }
        app.get("dashboard") { _ in "dashboard" }
        app.get("api", "v1", "submissions") { _ in "would-list" }

        return app
    }

    @Test func gatedRoutesReturn503WhenEnabled() async throws {
        try await withApp(try await makeApp(scanEnabled: true)) { app in
            let gated: [(method: HTTPMethod, path: String)] = [
                (.POST, "/api/v1/submissions"),
                (.POST, "/api/v1/submissions/file"),
                (.POST, "/api/v1/testsetups"),
                (.POST, "/instructor/abc/retest"),
                (.POST, "/admin/users/xyz/delete"),
                (.POST, "/admin/users/xyz/role"),
                (.POST, "/testsetups/setup_42/submit"),
            ]
            for (method, path) in gated {
                try await app.asyncTest(method, path) { res async in
                    #expect(
                        res.status == .serviceUnavailable,
                        "expected 503 for \(method.rawValue) \(path), got \(res.status)"
                    )
                    #expect(res.body.string.contains("scan_mode"))
                }
            }
        }
    }

    @Test func nonGatedRoutesStillWorkWhenEnabled() async throws {
        try await withApp(try await makeApp(scanEnabled: true)) { app in
            try await app.asyncTest(.POST, "/login") { res async in
                #expect(res.status == .ok)
            }
            try await app.asyncTest(.GET, "/dashboard") { res async in
                #expect(res.status == .ok)
            }
        }
    }

    @Test func gatedRoutesPassThroughWhenDisabled() async throws {
        try await withApp(try await makeApp(scanEnabled: false)) { app in
            try await app.asyncTest(.POST, "/api/v1/submissions") { res async in
                #expect(res.status == .ok)
            }
            try await app.asyncTest(.POST, "/admin/users/x/delete") { res async in
                #expect(res.status == .ok)
            }
        }
    }

    @Test func aGetOnAGatedPathPassesThroughWhenEnabled() async throws {
        try await withApp(try await makeApp(scanEnabled: true)) { app in
            try await app.asyncTest(.GET, "/api/v1/submissions") { res async in
                #expect(res.status == .ok)
                #expect(res.body.string == "would-list")
            }
        }
    }

    @Test func aBlockedPostSaysWhenToRetryAndLogsThePath() async throws {
        let capture = CapturedLog()
        let app = try await makeApp(scanEnabled: true)
        app.logger = capture.logger
        try await withApp(app) { app in
            try await app.asyncTest(.POST, "/api/v1/submissions") { res async throws in
                #expect(res.status == .serviceUnavailable)
                #expect(res.headers.first(name: "Retry-After") == "3600")
                let body = try JSONDecoder().decode([String: String].self, from: Data(res.body.string.utf8))
                #expect(body == ["error": "scan_mode"])
            }
        }
        #expect(capture.contains(.info, "scan_mode: blocked POST /api/v1/submissions"))
    }

    @Test(arguments: [
        "/api/v1/submissions",
        "/api/v1/submissions/",
        "/api/v1/submissions/file",
        "/api/v1/submissions/browser-result",
        "/api/v1/submissions/runner-submit",
        "/api/v1/testsetups",
        "/api/v1/testsetups/",
        "/testsetups/setup_42/submit",
        "/instructor/abc/retest",
        "/instructor/abc/submissions/def/retest",
        "/admin/users/xyz/delete",
        "/admin/users/xyz/role",
    ])
    func gatedPathIsGated(_ path: String) {
        #expect(ScanModeMiddleware.isGatedPath(path))
    }

    @Test(arguments: [
        "/login",
        "/api/v1/submissions/abc",
        "/testsetups/setup_42",
        "/assignments/abc/submit",
        "/instructor/abc/submissions",
        "/admin/abc/retest",
        "/admin/users/xyz",
        "/api/v1/users/xyz/delete",
        "/api/v1/users/xyz/role",
    ])
    func otherPathIsNotGated(_ path: String) {
        #expect(!ScanModeMiddleware.isGatedPath(path))
    }

    @Test func scanModeIsOffUnlessTheEnvironmentTurnsItOn() async throws {
        #expect(!ScanModeConfiguration.default.enabled)
        let unset = try await withTestEnvironment(["SCAN_MODE": nil]) {
            ScanModeConfiguration.fromEnvironment().enabled
        }
        #expect(!unset)
        let set = try await withTestEnvironment(["SCAN_MODE": "true"]) {
            ScanModeConfiguration.fromEnvironment().enabled
        }
        #expect(set)
    }
}
