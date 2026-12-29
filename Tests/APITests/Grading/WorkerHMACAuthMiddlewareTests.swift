import Core
import Fluent
import Testing
import VaporTesting

@testable import APIServer

@Suite(.serialized, .timeLimit(.minutes(2))) struct WorkerHMACAuthMiddlewareTests {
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
        app.grouped(middleware).post("internal", "worker", "conflict") { _ in
            HTTPStatus.conflict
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
            method: .POST, path: path, body: body, workerSecret: "",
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

    /// The body that `send` posts and that `headers` signs.
    private static let okBody = #"{"ok":true}"#

    private func send(
        _ app: Application, path: String = "/internal/worker/ping", headers: HTTPHeaders
    ) async throws
        -> TestResponse
    {
        let body = ByteBuffer(string: Self.okBody)
        return try await app.asyncSendRequest(
            .POST, path,
            beforeRequest: { req async in
                req.headers = headers
                req.body = body
            })
    }

    private func headers(
        path: String = "/internal/worker/ping",
        timestamp: Int64 = Int64(Date().timeIntervalSince1970), nonce: String = UUID().uuidString
    )
        -> HTTPHeaders
    {
        signedHeaders(
            method: .POST, path: path, body: ByteBuffer(string: Self.okBody), timestamp: timestamp, nonce: nonce)
    }

    /// The route table builds the middleware with its defaults, so they are
    /// the production values.
    @Test func theDefaultsAreASixtySecondWindowAndAFiveMinuteNonce() {
        let middleware = WorkerHMACAuthMiddleware()
        #expect(middleware.maxClockSkewSeconds == 60)
        #expect(middleware.nonceTTLSeconds == 300)
        #expect(WorkerHMACAuthMiddleware.maxWorkerIDBytes == 256)
    }

    /// The window is two-sided: a timestamp far in the future is refused too.
    @Test func rejectsAFutureTimestamp() async throws {
        let future = Int64(Date().timeIntervalSince1970) + 10_000
        try await withApp(try await makeApp()) { app in
            let res = try await send(app, headers: headers(timestamp: future))
            #expect(res.status == .unauthorized)
            #expect(res.body.string.contains("outside the accepted window"))
        }
    }

    /// A timestamp exactly `maxClockSkewSeconds` old is still in the window.
    /// The test reads the clock before and after the request, and judges
    /// only an attempt where both reads are the same second, because then
    /// the middleware read that second too.
    @Test func acceptsATimestampExactlyAtTheEdgeOfTheWindow() async throws {
        try await withApp(try await makeApp()) { app in
            var judged = false
            for _ in 0..<5 where !judged {
                let before = Int64(Date().timeIntervalSince1970)
                let res = try await send(app, headers: headers(timestamp: before - 60))
                guard Int64(Date().timeIntervalSince1970) == before else { continue }
                judged = true
                #expect(res.status == .ok)
            }
            #expect(judged, "no attempt finished inside one second")
        }
    }

    /// The configured secret is trimmed, so a secret saved with surrounding
    /// whitespace still verifies a request signed with the bare secret.
    @Test func trimsWhitespaceAroundTheConfiguredSecret() async throws {
        try await withApp(try await makeApp()) { app in
            await app.workerSecretStore.setRuntimeOverride("  \(sharedSecret)\n")
            let res = try await send(app, headers: headers())
            #expect(res.status == .ok)
        }
    }

    /// The body hash is compared without regard to case: an upper-case hex
    /// header names the same bytes.
    @Test func acceptsAnUpperCaseBodyHash() async throws {
        var upper = headers()
        let hash = try #require(upper.first(name: WorkerHMACSigning.Header.bodyHash))
        upper.replaceOrAdd(name: WorkerHMACSigning.Header.bodyHash, value: hash.uppercased())
        try await withApp(try await makeApp()) { app in
            let res = try await send(app, headers: upper)
            #expect(res.status == .ok)
        }
    }

    /// The nonce row is keyed `<worker id>:<nonce>`, or `_anonymous:<nonce>`
    /// without a worker id, and it expires `nonceTTLSeconds` after the
    /// request.
    @Test func theNonceRowIsKeyedByWorkerAndExpiresAfterTheTTL() async throws {
        let named = UUID().uuidString
        let anonymous = UUID().uuidString
        var anonymousHeaders = headers(nonce: anonymous)
        anonymousHeaders.remove(name: WorkerHMACSigning.Header.workerID)
        try await withApp(try await makeApp()) { app in
            let start = Date()
            #expect(try await send(app, headers: headers(nonce: named)).status == .ok)
            #expect(try await send(app, headers: anonymousHeaders).status == .ok)

            let rows = try await WorkerNonce.query(on: app.db).all()
            #expect(Set(rows.compactMap(\.id)) == ["\(workerID):\(named)", "_anonymous:\(anonymous)"])
            for row in rows {
                let ttl = row.expiresAt.timeIntervalSince(start)
                #expect(ttl > 290 && ttl < 310, "expires \(ttl)s after the request")
            }
        }
    }

    /// The handler's 409 does not mark the worker active; a success does.
    @Test func aConflictResponseDoesNotMarkTheWorkerActive() async throws {
        try await withApp(try await makeApp()) { app in
            let conflict = headers(path: "/internal/worker/conflict")
            let refused = try await send(app, path: "/internal/worker/conflict", headers: conflict)
            #expect(refused.status == .conflict)
            #expect(await app.workerActivityStore.snapshot(for: workerID) == nil)

            #expect(try await send(app, headers: headers()).status == .ok)
            #expect(await app.workerActivityStore.snapshot(for: workerID) != nil)
        }
    }

    /// An empty nonce header counts as missing, even on a request signed
    /// with that empty nonce, and no nonce row is stored.
    @Test func rejectsAnEmptyNonceHeader() async throws {
        try await withApp(try await makeApp()) { app in
            let res = try await send(app, headers: headers(nonce: ""))
            #expect(res.status == .unauthorized)
            #expect(res.body.string.contains("Missing worker auth header: \(WorkerHMACSigning.Header.nonce)"))
            #expect(try await WorkerNonce.query(on: app.db).count() == 0)
        }
    }
}
