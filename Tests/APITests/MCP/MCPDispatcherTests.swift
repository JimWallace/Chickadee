// Unit tests for the MCP JSON-RPC dispatcher: lifecycle methods, notification
// handling, and error mapping.  Pure logic — no Vapor app required.

import Core
import Testing

@testable import APIServer

@Suite struct MCPDispatcherTests {
    private let dispatcher = MCPDispatcher(
        serverInfo: MCPServerInfo(name: "Chickadee MCP", version: "test-1.2.3")
    )

    private func request(
        _ method: String,
        id: JSONRPCID? = .number(1),
        params: JSONValue? = nil
    ) -> JSONRPCRequest {
        JSONRPCRequest(jsonrpc: "2.0", id: id, method: method, params: params)
    }

    @Test func initializeReturnsProtocolVersionAndServerInfo() async throws {
        let response = try #require(await dispatcher.dispatch(request("initialize")))
        let result = try #require(response.result?.objectFields)
        #expect(result["protocolVersion"] == .string("2025-11-25"))

        let serverInfo = try #require(result["serverInfo"]?.objectFields)
        #expect(serverInfo["name"] == .string("Chickadee MCP"))
        #expect(serverInfo["version"] == .string("test-1.2.3"))
        // No title was supplied here, so it is omitted from the wire.
        #expect(serverInfo["title"] == nil)

        let capabilities = try #require(result["capabilities"]?.objectFields)
        #expect(capabilities["tools"] == .object(["listChanged": .bool(false)]))
        // v1 advertises tools + resources; neither pushes list-change
        // notifications and resources are not subscribable.
        #expect(
            capabilities["resources"]
                == .object(["subscribe": .bool(false), "listChanged": .bool(false)]))

        // The result carries server-level instructions that teach the agent the
        // domain model and workflow up front.
        let instructions = try #require(result["instructions"]?.stringValue)
        #expect(instructions.contains("list_courses"))
        #expect(instructions.contains("validation"))
        // The instructions steer agents toward native check types and frame
        // author_script as a last-resort escape hatch (regression guard for the
        // "prefer native" steering).
        #expect(instructions.contains("Prefer native check types"))
        #expect(instructions.contains("escape hatch"))
    }

    @Test func initializeEchoesSupportedRequestedProtocolVersion() async throws {
        // Lifecycle spec: when the client requests a revision the server
        // supports, the server responds with that same revision.
        let response = try #require(
            await dispatcher.dispatch(
                request(
                    "initialize",
                    params: .object(["protocolVersion": .string("2025-06-18")]))))
        let result = try #require(response.result?.objectFields)
        #expect(result["protocolVersion"] == .string("2025-06-18"))
    }

    @Test func initializeAnswersLatestForUnsupportedRequestedVersion() async throws {
        // An unsupported requested revision gets the latest the server
        // speaks; the client then decides whether to continue.
        let response = try #require(
            await dispatcher.dispatch(
                request(
                    "initialize",
                    params: .object(["protocolVersion": .string("1999-01-01")]))))
        let result = try #require(response.result?.objectFields)
        #expect(result["protocolVersion"] == .string("2025-11-25"))
    }

    @Test func initializeToleratesMalformedParams() async throws {
        // A lenient initialize maximises client compatibility: unreadable
        // params fall back to the server-chosen version rather than erroring.
        let response = try #require(
            await dispatcher.dispatch(
                request(
                    "initialize",
                    params: .object(["protocolVersion": .int(42)]))))
        let result = try #require(response.result?.objectFields)
        #expect(result["protocolVersion"] == .string("2025-11-25"))
    }

    /// A client that names neither itself nor a revision is logged as
    /// `unknown` and `none`, and gets the latest legacy revision.
    @Test func initializeLogsAClientThatSaysNothingAboutItself() throws {
        let log = CapturedLog()
        let surface = MCPInitializeSurface(
            capabilities: .toolsOnly, serverInfo: MCPServerInfo(name: "Chickadee MCP", version: "test-1.2.3"),
            instructions: "Read the docs.", logLabel: "MCP")
        let response = mcpInitializeResponse(id: .number(1), params: nil, surface: surface, logger: log.logger)
        #expect(response.result?.objectFields?["protocolVersion"] == .string("2025-11-25"))
        #expect(
            log.single(
                message:
                    "MCP initialize: client=unknown/unknown requestedProtocolVersion=none negotiated=2025-11-25")
                != nil, "\(log.allText)")
    }

    @Test func pingReturnsEmptyObject() async throws {
        let response = try #require(await dispatcher.dispatch(request("ping")))
        #expect(response.result == .object([:]))
        #expect(response.error == nil)
    }

    /// `notifications/initialized` is a notification; sent with an id, it is
    /// acknowledged with an empty result, not refused.
    @Test func initializedWithAnIdIsAcknowledged() async throws {
        let response = try #require(await dispatcher.dispatch(request("notifications/initialized", id: .number(7))))
        #expect(response.id == .number(7))
        #expect(response.result == .object([:]))
        #expect(response.error == nil)
    }

    @Test func notificationReturnsNoResponse() async throws {
        let response = await dispatcher.dispatch(request("notifications/initialized", id: nil))
        #expect(response == nil)
    }

    @Test func unknownMethodReturnsMethodNotFound() async throws {
        let response = try #require(await dispatcher.dispatch(request("frobnicate")))
        #expect(response.error?.code == -32_601)
    }

    @Test func unknownNotificationIsSilentlyIgnored() async throws {
        let response = await dispatcher.dispatch(request("frobnicate", id: nil))
        #expect(response == nil)
    }

    @Test func badJSONRPCVersionReturnsInvalidRequest() async throws {
        let bad = JSONRPCRequest(jsonrpc: "1.0", id: .number(9), method: "ping", params: nil)
        let response = try #require(await dispatcher.dispatch(bad))
        #expect(response.error?.code == -32_600)
    }

    @Test func toolsListIsEmptyForNow() async throws {
        let response = try #require(await dispatcher.dispatch(request("tools/list")))
        #expect(response.result == .object(["tools": .array([])]))
    }

    @Test func resourcesListWithoutContextErrors() async throws {
        // resources/list is course-scoped, so it needs an execution context;
        // dispatched without one (as here) it reports an internal error rather
        // than leaking an unscoped listing. The DB-backed happy path is covered
        // in MCPResourcesTests.
        let response = try #require(await dispatcher.dispatch(request("resources/list")))
        #expect(response.error?.code == -32_603)
    }

    @Test func resourcesReadWithoutContextErrors() async throws {
        let response = try #require(
            await dispatcher.dispatch(
                request("resources/read", params: .object(["uri": .string("chickadee://x")]))))
        #expect(response.error?.code == -32_603)
    }
}

private extension JSONValue {
    /// The underlying object dictionary, or nil if this value is not an object.
    var objectFields: [String: JSONValue]? {
        if case .object(let fields) = self { return fields }
        return nil
    }

    /// The underlying string, or nil if this value is not a string.
    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }
}
