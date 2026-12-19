// Tests/APITests/MCP/LiveMCPServer.swift
//
// The content MCP endpoint on a real loopback socket, for the two suites that
// test it with outside implementations: the official Swift SDK's client
// (`MCPSwiftSDKInteropTests`) and the official conformance suite
// (`MCPConformanceSuiteTests`). VaporTesting's in-memory transport is enough
// for every other MCP suite. These two need real HTTP, because the outside
// client is the point: it sends the requests, not a test helper of ours.
//
// The host and origin allowlists name the exact loopback address, as a
// production deployment names its own host. The conformance suite's DNS
// rebinding scenario needs both: an empty allowlist accepts any `Host`, and the
// scenario expects a foreign one refused.

import Foundation
import JWT
import NIOCore
import NIOPosix
import Synchronization
import Testing
import Vapor

@testable import APIServer

/// A running content MCP endpoint and a token it accepts.
struct LiveMCPServer: Sendable {
    /// `http://127.0.0.1:<port>/mcp`.
    let endpoint: URL
    /// An access token for an `mcp` service account, carrying the read and
    /// write content scopes.
    let token: String
}

private let liveIssuer = "https://chickadee.example"
private let liveResource = "https://chickadee.example/mcp"

/// Builds a test app with MCP in `read_write` mode, starts it on a loopback
/// port, runs `body`, and stops it however `body` ends.
///
/// - Parameter injectingToken: Adds the token to every request that carries
///   no `Authorization` header. The conformance CLI has no option to send a
///   bearer token, and the endpoint refuses a request without one, so its
///   suite runs with this on. The token is still verified: the injection is
///   in front of the real bearer middleware, not in place of it.
func withLiveMCPServer(
    injectingToken: Bool = false,
    _ body: (LiveMCPServer) async throws -> Void
) async throws {
    let port = try await freeLoopbackPort()
    let host = "127.0.0.1:\(port)"
    let mcp = MCPConfig(
        mode: .readWrite, allowedHosts: [host], allowedOrigins: ["http://\(host)"],
        tokenTTLSeconds: 3600, signingKeyPath: "unused",
        issuer: liveIssuer, resource: liveResource)
    let app = try await makeTestApp(appConfig: .testDefaults(mcp: mcp))
    let authority = try await MCPTokenAuthority.make(
        privateKeyPEM: ES256PrivateKey().pemRepresentation, keyID: "mcp-live")
    app.mcpTokenAuthority = authority

    try await withApp(app) { app in
        _ = try await makeTestUser(on: app, username: "interop-agent", role: "mcp")
        let token = try await authority.mint(
            subject: "interop-agent", scopes: [.read, .write],
            issuer: liveIssuer, audience: liveResource, ttlSeconds: 3600)
        let inFlight = InFlightRequests()
        app.middleware.use(inFlight)
        if injectingToken {
            app.middleware.use(BearerInjectionMiddleware(token: token))
        }
        let endpoint = try #require(URL(string: "http://\(host)/mcp"))

        // The sync `shutdown()` is `noasync`, and `defer` cannot await, so
        // the server is stopped on both exits.
        try await app.server.start(address: .hostname("127.0.0.1", port: port))
        do {
            try await body(LiveMCPServer(endpoint: endpoint, token: token))
        } catch {
            await stop(app, draining: inFlight)
            throw error
        }
        await stop(app, draining: inFlight)
    }
}

/// Shuts the server down, then waits for every request still in a handler to
/// finish before `withApp` tears the app down.
///
/// An outside client can give up on a request that the server is still
/// handling: under CI load the conformance CLI's own timeout can fire first.
/// The handler keeps running after the server stops listening, and if the app
/// is torn down under it, its next database call traps in Fluent and kills
/// the whole test process (#2423 was the same crash in another live-server
/// test). Sixty seconds stays inside both suites' time limits.
private func stop(_ app: Application, draining inFlight: InFlightRequests) async {
    await app.server.shutdown()
    let deadline = ContinuousClock.now + .seconds(60)
    while !inFlight.isIdle, ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(50))
    }
}

/// Counts the requests that are inside a handler. Registered on every live
/// MCP app so `stop(_:draining:)` can wait for them.
private final class InFlightRequests: AsyncMiddleware, Sendable {
    private let current = Mutex(0)

    /// True when no request is inside a handler.
    var isIdle: Bool { current.withLock { $0 == 0 } }

    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        current.withLock { $0 += 1 }
        defer { current.withLock { $0 -= 1 } }
        return try await next.respond(to: request)
    }
}

/// Asks the kernel for a free loopback port by binding port 0 and closing the
/// socket. Another process can take the port before the app binds it; the app
/// then fails to start and the test fails loudly, which has not happened in
/// practice.
private func freeLoopbackPort() async throws -> Int {
    let channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
        .bind(host: "127.0.0.1", port: 0)
        .get()
    let port = channel.localAddress?.port
    try await channel.close()
    return try #require(port)
}

/// Adds a fixed bearer token to a request that has none. Test-only: see
/// `withLiveMCPServer(injectingToken:)`.
private struct BearerInjectionMiddleware: AsyncMiddleware {
    let token: String

    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        if request.headers.first(name: .authorization) == nil {
            request.headers.replaceOrAdd(name: .authorization, value: "Bearer \(token)")
        }
        return try await next.respond(to: request)
    }
}
