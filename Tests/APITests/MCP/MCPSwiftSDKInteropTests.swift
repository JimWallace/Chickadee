// Tests/APITests/MCP/MCPSwiftSDKInteropTests.swift
//
// The official Swift MCP SDK's `Client` against our hand-written server, over
// real HTTP, at both protocol eras. Every other MCP suite builds its JSON-RPC
// by hand, so it can only find a mistake its author did not share. This suite
// uses a second implementation of the protocol, written by someone else, as
// the reader. If the SDK cannot connect, list or call, a real client cannot
// either. The server does not use the SDK; docs/mcp-swift-sdk.md says why.

import Foundation
import MCP
import Testing

@testable import APIServer

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@Suite(.serialized, .timeLimit(.minutes(3)))
struct MCPSwiftSDKInteropTests {
    /// One protocol era, as the SDK client is told to open it.
    struct Era: Sendable, CustomTestStringConvertible {
        let configuration: Client.Configuration
        let expectedVersion: String
        let expectsStateless: Bool
        var testDescription: String { expectedVersion }
    }

    static let eras: [Era] = [
        Era(configuration: .handshake, expectedVersion: Version.v2025_11_25, expectsStateless: false),
        Era(
            configuration: [.stateless(version: Version.v2026_07_28)],
            expectedVersion: Version.v2026_07_28, expectsStateless: true),
    ]

    @Test(arguments: eras)
    func connectsAtEachEra(era: Era) async throws {
        try await withLiveMCPServer { server in
            let client = Client(name: "chickadee-interop", version: "1.0.0", configuration: era.configuration)
            let info = try await client.connect(transport: transport(server))
            #expect(info.protocolVersion == era.expectedVersion)
            #expect(info.isStateless == era.expectsStateless)
            #expect(info.serverInfo?.name == "Chickadee MCP")
            #expect(info.capabilities.tools != nil)
            await client.disconnect()
        }
    }

    /// The SDK's default mode tries `server/discover` first, so a server that
    /// answers it is reached at the modern era with no configuration.
    @Test func defaultClientChoosesTheModernEra() async throws {
        try await withLiveMCPServer { server in
            let client = Client(name: "chickadee-interop", version: "1.0.0")
            let info = try await client.connect(transport: transport(server))
            #expect(info.protocolVersion == Version.v2026_07_28)
            await client.disconnect()
        }
    }

    /// Every tool the token's scopes admit decodes as an SDK `Tool`, across
    /// every page. A schema or annotation the SDK cannot decode fails here.
    @Test(arguments: eras)
    func listsEveryAdmittedTool(era: Era) async throws {
        try await withLiveMCPServer { server in
            let client = Client(name: "chickadee-interop", version: "1.0.0", configuration: era.configuration)
            try await client.connect(transport: transport(server))
            var names: [String] = []
            var cursor: String?
            repeat {
                let page = try await client.listTools(cursor: cursor)
                names += page.tools.map(\.name)
                cursor = page.nextCursor
            } while cursor != nil
            await client.disconnect()

            let granted: Set<ContentScope> = [.read, .write]
            let expected = MCPToolCatalog.live.all
                .filter { granted.isSuperset(of: $0.requiredScopes) }
                .map(\.name)
            #expect(names.sorted() == expected.sorted())
        }
    }

    @Test(arguments: eras)
    func callsATool(era: Era) async throws {
        try await withLiveMCPServer { server in
            let client = Client(name: "chickadee-interop", version: "1.0.0", configuration: era.configuration)
            try await client.connect(transport: transport(server))
            let result = try await client.callTool(name: GetServerInfoTool.name, arguments: [:])
            await client.disconnect()
            #expect(result.isError == false)
            #expect(result.structuredContent != nil || !result.content.isEmpty)
        }
    }

    /// An unknown tool is a JSON-RPC invalid-params error, which the SDK
    /// surfaces as `MCPError.invalidParams`.
    @Test(arguments: eras)
    func unknownToolIsInvalidParams(era: Era) async throws {
        try await withLiveMCPServer { server in
            let client = Client(name: "chickadee-interop", version: "1.0.0", configuration: era.configuration)
            try await client.connect(transport: transport(server))
            let error = await #expect(throws: MCPError.self) {
                _ = try await client.callTool(name: "no_such_tool", arguments: [:])
            }
            await client.disconnect()
            let isInvalidParams: Bool
            if case .invalidParams? = error { isInvalidParams = true } else { isInvalidParams = false }
            #expect(isInvalidParams, "got \(String(describing: error))")
        }
    }

    /// A token the server did not sign is refused before any protocol work, so
    /// the SDK cannot connect.
    @Test func refusesAForeignToken() async throws {
        try await withLiveMCPServer { server in
            let forged = LiveMCPServer(endpoint: server.endpoint, token: "not-a-token")
            let client = Client(name: "chickadee-interop", version: "1.0.0")
            await #expect(throws: (any Error).self) {
                try await client.connect(transport: transport(forged))
            }
        }
    }

    private func transport(_ server: LiveMCPServer) -> HTTPClientTransport {
        HTTPClientTransport(endpoint: server.endpoint, authorizer: StaticBearerAuthorizer(token: server.token))
    }
}

/// Sends one fixed token and never retries. The SDK drops an `Authorization`
/// header that a request modifier sets, so a bearer token has to come from an
/// authorizer.
private struct StaticBearerAuthorizer: HTTPClientAuthorizer {
    let token: String

    var maximumAuthorizationAttempts: Int { 1 }

    func authorizationHeaders(for url: URL, method: String) async throws -> [String: String] {
        ["Authorization": "Bearer \(token)"]
    }

    func handleChallenge(
        _ challenge: HTTPAuthorizationChallenge, session: URLSession
    ) async throws
        -> HTTPChallengeResult
    {
        HTTPChallengeResult(shouldRetry: false)
    }
}
