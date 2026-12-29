// Tests/APITests/MCP/MCPModernRevisionRulesTests.swift
//
// Three transport rules of the 2026-07-28 revision that the official
// conformance suite found broken (scenarios
// `sep-2575-http-server-header-mismatch-400` and
// `sep-2575-http-server-method-not-found-404-{initialize,ping}`):
//
//  - A version header that disagrees with the body's `_meta` version is a
//    HeaderMismatch (-32020), even when the body names a version this server
//    does not speak. Comparing first stops an intermediary routing on one
//    value while the server judges the other.
//  - `initialize` and `ping` do not exist at 2026-07-28: a request declaring
//    that revision gets HTTP 404 and -32601.
//  - The server is dual-era (#1218), so a 2025-11-25 client still reaches both.

import Core
import Testing
import VaporTesting

@testable import APIServer

@Suite struct MCPModernRevisionRulesTests {
    /// Stands in for MCPBearerAuthMiddleware, as in MCPModernProtocolTests.
    private struct StubPrincipalMiddleware: AsyncMiddleware {
        let principal: MCPPrincipal
        func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
            request.mcpPrincipal = principal
            return try await next.respond(to: request)
        }
    }

    private func makeApp() async throws -> Application {
        try await makeTestingApplication { app in
            let dispatcher = MCPDispatcher(
                serverInfo: MCPServerInfo(name: "Chickadee MCP", version: "test-9.9.9"),
                tools: ToolRegistry([]))
            let principal = MCPPrincipal(subject: "tester", grantedScopes: Set(ContentScope.allCases))
            try app.grouped(StubPrincipalMiddleware(principal: principal))
                .register(collection: MCPRoutes(dispatcher: dispatcher, configuration: .init()))
        }
    }

    private func modernBody(method: String, version: String = MCPProtocol.modernVersion) -> String {
        """
        {"jsonrpc":"2.0","id":1,"method":"\(method)","params":{"_meta":{\
        "\(MCPMetaKey.protocolVersion)":"\(version)",\
        "\(MCPMetaKey.clientCapabilities)":{}}}}
        """
    }

    private func modernHeaders(method: String, version: String = MCPProtocol.modernVersion) -> HTTPHeaders {
        [
            "Content-Type": "application/json",
            MCPHeader.protocolVersion: version,
            MCPHeader.method: method,
        ]
    }

    private func errorCode(_ body: String) throws -> JSONValue? {
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(body.utf8))
        guard case .object(let fields) = value, case .object(let error)? = fields["error"] else { return nil }
        return error["code"]
    }

    // MARK: - Header mismatch before version support

    @Test func unknownBodyVersionUnderTheModernHeaderIsAHeaderMismatch() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(
                .POST, "/mcp", headers: modernHeaders(method: "server/discover"),
                body: ByteBuffer(string: modernBody(method: "server/discover", version: "v999.0.0"))
            ) { res async throws in
                #expect(res.status == .badRequest)
                #expect(try errorCode(res.body.string) == .int(JSONRPCError.headerMismatchCode))
            }
        }
    }

    @Test func unknownVersionInHeaderAndBodyIsStillUnsupported() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(
                .POST, "/mcp", headers: modernHeaders(method: "server/discover", version: "v999.0.0"),
                body: ByteBuffer(string: modernBody(method: "server/discover", version: "v999.0.0"))
            ) { res async throws in
                #expect(res.status == .badRequest)
                #expect(try errorCode(res.body.string) == .int(JSONRPCError.unsupportedProtocolVersionCode))
            }
        }
    }

    // MARK: - Methods the modern revision removed

    @Test(arguments: ["initialize", "ping"])
    func removedMethodIs404AtTheModernRevision(method: String) async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(
                .POST, "/mcp", headers: modernHeaders(method: method),
                body: ByteBuffer(string: modernBody(method: method))
            ) { res async throws in
                #expect(res.status == .notFound)
                #expect(try errorCode(res.body.string) == .int(JSONRPCError.methodNotFoundCode))
            }
        }
    }

    @Test(arguments: ["initialize", "ping"])
    func removedMethodStillAnswersALegacyClient(method: String) async throws {
        try await withApp(try await makeApp()) { app in
            let body = #"{"jsonrpc":"2.0","id":1,"method":"\#(method)","params":{"protocolVersion":"2025-11-25"}}"#
            try await app.asyncTest(
                .POST, "/mcp", headers: ["Content-Type": "application/json"],
                body: ByteBuffer(string: body)
            ) { res async throws in
                #expect(res.status == .ok)
                #expect(try errorCode(res.body.string) == nil)
            }
        }
    }

    @Test func onlyInitializeAndPingAreRemoved() {
        let removed = [
            MCPMethod.initialize, .initialized, .ping, .serverDiscover, .toolsList, .toolsCall, .resourcesList,
            .resourcesRead,
        ]
        .filter(\.removedInModernRevision)
        #expect(removed == [.initialize, .ping])
    }
}
