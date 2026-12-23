import Core
import Fluent
import Testing
import VaporTesting

@testable import APIServer

@Suite(.timeLimit(.minutes(2))) struct WorkerHMACAuthMiddlewareTests {
    private let sharedSecret = "test-shared-secret"
    private let workerID = "worker-a"

    private func makeApp() async throws -> Application {
        let app = try await Application.make(.testing)
        app.routes.defaultMaxBodySize = "10mb"
        // Replay nonces persist to the database as of #1154, so the stub app
        // needs one (accessing request.db with no default database configured
        // is a process-killing fatalError on Linux, not a catchable throw).
        do {
            try await configureEmptyPostgresTestSchema(app)
            app.migrations.add(CreateWorkerNonces())
            try await app.autoMigrate()
        } catch {
            try? await app.tearDownTestApp()
            throw error
        }
        app.workerSecretStore = WorkerSecretStore(initialOverride: sharedSecret)
        let middleware = WorkerHMACAuthMiddleware(maxClockSkewSeconds: 60, nonceTTLSeconds: 300)
        app.grouped(middleware).post("internal", "worker", "ping") { _ in
            HTTPStatus.ok
        }
        return app
    }

    private func signedHeaders(
        method: HTTPMethod,
        path: String,
        body: ByteBuffer,
        timestamp: Int64,
        nonce: String
    ) -> HTTPHeaders {
        workerHMACHeaders(
            method: method, path: path, body: body, workerSecret: sharedSecret,
            workerID: workerID, timestamp: timestamp, nonce: nonce)
    }

    @Test func acceptsValidSignature() async throws {
        let path = "/internal/worker/ping"
        let now = Int64(Date().timeIntervalSince1970)
        let body = ByteBuffer(string: #"{"ok":true}"#)
        let headers = signedHeaders(
            method: .POST,
            path: path,
            body: body,
            timestamp: now,
            nonce: UUID().uuidString
        )

        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(
                .POST, path,
                beforeRequest: { req async in
                    req.headers = headers
                    req.body = body
                },
                afterResponse: { res async in
                    #expect(res.status == .ok)
                })
        }
    }

    @Test func rejectsMissingHeaders() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(
                .POST, "/internal/worker/ping",
                beforeRequest: { req async in
                    req.headers.contentType = .json
                    req.body = ByteBuffer(string: #"{"ok":true}"#)
                },
                afterResponse: { res async in
                    #expect(res.status == .unauthorized)
                })
        }
    }

    @Test func rejectsStaleTimestamp() async throws {
        let path = "/internal/worker/ping"
        let old = Int64(Date().timeIntervalSince1970) - 10_000
        let body = ByteBuffer(string: #"{"ok":true}"#)
        let headers = signedHeaders(
            method: .POST,
            path: path,
            body: body,
            timestamp: old,
            nonce: UUID().uuidString
        )

        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(
                .POST, path,
                beforeRequest: { req async in
                    req.headers = headers
                    req.body = body
                },
                afterResponse: { res async in
                    #expect(res.status == .unauthorized)
                })
        }
    }

    /// A timestamp that is not a whole number of seconds is refused before the
    /// nonce is recorded, so the same nonce still works on a correct request.
    @Test(arguments: ["soon", "1.5e9", "+-17"])
    func rejectsANonNumericTimestampWithoutSpendingTheNonce(_ timestamp: String) async throws {
        let path = "/internal/worker/ping"
        let body = ByteBuffer(string: #"{"ok":true}"#)
        let nonce = UUID().uuidString
        var headers = signedHeaders(
            method: .POST, path: path, body: body,
            timestamp: Int64(Date().timeIntervalSince1970), nonce: nonce)
        headers.replaceOrAdd(name: WorkerHMACSigning.Header.timestamp, value: timestamp)
        let validHeaders = signedHeaders(
            method: .POST, path: path, body: body,
            timestamp: Int64(Date().timeIntervalSince1970), nonce: nonce)

        try await withApp(try await makeApp()) { app in
            let refused = try await app.asyncSendRequest(
                .POST, path,
                beforeRequest: { req async in
                    req.headers = headers
                    req.body = body
                })
            #expect(refused.status == .unauthorized)
            #expect(refused.body.string.contains("Invalid worker timestamp."))

            let accepted = try await app.asyncSendRequest(
                .POST, path,
                beforeRequest: { req async in
                    req.headers = validHeaders
                    req.body = body
                })
            #expect(accepted.status == .ok)
        }
    }

    /// A server with a blank shared secret accepts no worker request, not
    /// even one signed with that blank secret.
    @Test func rejectsEveryRequestWhenTheSecretIsBlank() async throws {
        let path = "/internal/worker/ping"
        let body = ByteBuffer(string: #"{"ok":true}"#)
        let headers = workerHMACHeaders(
            method: .POST, path: path, body: body, workerSecret: "  ",
            workerID: workerID, timestamp: Int64(Date().timeIntervalSince1970), nonce: UUID().uuidString)

        try await withApp(try await makeApp()) { app in
            await app.workerSecretStore.setRuntimeOverride("  ")
            let res = try await app.asyncSendRequest(
                .POST, path,
                beforeRequest: { req async in
                    req.headers = headers
                    req.body = body
                })
            #expect(res.status == .unauthorized)
            #expect(res.body.string.contains("Worker auth is not configured."))
        }
    }

    @Test func rejectsReplayNonce() async throws {
        let path = "/internal/worker/ping"
        let now = Int64(Date().timeIntervalSince1970)
        let nonce = UUID().uuidString
        let body = ByteBuffer(string: #"{"ok":true}"#)
        let headers = signedHeaders(
            method: .POST,
            path: path,
            body: body,
            timestamp: now,
            nonce: nonce
        )

        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(
                .POST, path,
                beforeRequest: { req async in
                    req.headers = headers
                    req.body = body
                },
                afterResponse: { res async in
                    #expect(res.status == .ok)
                })

            try await app.asyncTest(
                .POST, path,
                beforeRequest: { req async in
                    req.headers = headers
                    req.body = body
                },
                afterResponse: { res async in
                    #expect(res.status == .unauthorized)
                })
        }
    }

    @Test func rejectsBadSignature() async throws {
        let path = "/internal/worker/ping"
        let now = Int64(Date().timeIntervalSince1970)
        let body = ByteBuffer(string: #"{"ok":true}"#)
        var headers = signedHeaders(
            method: .POST,
            path: path,
            body: body,
            timestamp: now,
            nonce: UUID().uuidString
        )
        headers.replaceOrAdd(name: "X-Worker-Signature", value: "deadbeef")

        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(
                .POST, path,
                beforeRequest: { req async in
                    req.headers = headers
                    req.body = body
                },
                afterResponse: { res async in
                    #expect(res.status == .unauthorized)
                })
        }
    }

    /// Regression test: sends a real HTTP request through Vapor's HTTP server
    /// to verify the middleware accepts signed requests without touching the
    /// streamed body.
    @Test func acceptsValidSignatureOverRealHTTP() async throws {
        let path = "/internal/worker/ping"
        let now = Int64(Date().timeIntervalSince1970)
        let body = ByteBuffer(string: #"{"workerID":"test","hostname":"localhost"}"#)
        let headers = signedHeaders(
            method: .POST,
            path: path,
            body: body,
            timestamp: now,
            nonce: UUID().uuidString
        )

        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(
                method: .running(hostname: "localhost", port: 0),
                .POST,
                path,
                headers: headers,
                body: body
            ) { res async in
                #expect(res.status == .ok, "HMAC with non-empty body must succeed over real HTTP")
            }
        }
    }

    @Test func acceptsLargeValidSignatureOverRealHTTP() async throws {
        let path = "/internal/worker/ping"
        let now = Int64(Date().timeIntervalSince1970)
        let largeValue = String(repeating: "abcdefghijklmnopqrstuvwxyz0123456789", count: 4096)
        let body = ByteBuffer(string: #"{"workerID":"test","details":"\#(largeValue)"}"#)
        let headers = signedHeaders(
            method: .POST,
            path: path,
            body: body,
            timestamp: now,
            nonce: UUID().uuidString
        )

        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(
                method: .running(hostname: "localhost", port: 0),
                .POST,
                path,
                headers: headers,
                body: body
            ) { res async in
                #expect(res.status == .ok, "HMAC with a large streamed body must succeed over real HTTP")
            }
        }
    }
}
