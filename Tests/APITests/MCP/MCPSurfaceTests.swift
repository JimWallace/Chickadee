// Tests/APITests/MCP/MCPSurfaceTests.swift
//
// The shared tools/list and tools/call code of both MCP surfaces (#2339),
// driven through a stub surface whose hooks write to a journal. The content
// and admin surfaces are tested through their dispatchers elsewhere; these pin
// the order of the hooks, what each failure returns, and the outcome that
// `finish` receives, without a database.

import ChickadeeTestSupport
import Core
import Logging
import Synchronization
import Testing

@testable import APIServer

@Suite struct MCPSurfaceTests {
    // MARK: - tools/call

    @Test func aSuccessRunsEveryHookInOrderAndReturnsTheOutput() async throws {
        let context = StubContext()
        let arguments: JSONValue = .object(["x": .int(1)])
        let response = await call("echo", arguments: arguments, context: context)
        #expect(response.id == .number(4))
        #expect(response.error == nil)
        #expect(response.result == mcpToolSuccessResult(arguments))
        #expect(
            context.journal.entries == [
                "admit echo", "before echo", "run echo", "after echo", "finish echo admitted:echo success",
            ])
    }

    @Test(arguments: [nil, JSONValue.null])
    func absentArgumentsReachTheToolAsAnEmptyObject(arguments: JSONValue?) async throws {
        var params: [String: JSONValue] = ["name": .string("echo")]
        if let arguments { params["arguments"] = arguments }
        let response = await mcpToolsCallResponse(
            id: .number(4), params: .object(params), tools: Self.tools, context: StubContext())
        #expect(response.result == mcpToolSuccessResult(.object([:])))
    }

    @Test func aToolErrorIsAResultAndFinishGetsItsOutcome() async throws {
        let context = StubContext()
        let response = await call("refuse", context: context)
        #expect(response.error == nil)
        #expect(response.result == mcpToolErrorResult(.invalidArguments(detail: "bad"), tool: "refuse"))
        #expect(
            context.journal.entries == [
                "admit refuse", "before refuse", "run refuse", "finish refuse admitted:refuse invalid_arguments",
            ])
    }

    @Test func anotherErrorIsAnInternalErrorThatIsLogged() async throws {
        let log = CapturedLog()
        let context = StubContext(logger: log.logger)
        let response = await call("crash", context: context)
        #expect(response.result == nil)
        #expect(response.error == .internalError("Tool crash failed."))
        #expect(
            context.journal.entries == [
                "admit crash", "before crash", "run crash", "finish crash admitted:crash failed",
            ])
        #expect(log.single(message: "Stub MCP tool crash failed: disk on fire") != nil, "\(log.allText)")
        #expect(log.records.map(\.level) == [.error])
    }

    @Test func aRefusedAdmissionRunsNothingElse() async throws {
        let context = StubContext(refusesAdmission: true)
        let response = await call("echo", context: context)
        #expect(response.result == nil)
        #expect(response.error == .internalError("refused echo"))
        #expect(context.journal.entries == ["admit echo"])
    }

    @Test func aThrowBeforeTheToolIsAToolErrorAndTheToolDoesNotRun() async throws {
        let context = StubContext(failsBeforeInvoke: true)
        let response = await call("echo", context: context)
        #expect(response.error == nil)
        #expect(response.result == mcpToolErrorResult(.notAuthorized(detail: "not admin"), tool: "echo"))
        #expect(
            context.journal.entries == [
                "admit echo", "before echo", "finish echo admitted:echo not_authorized",
            ])
    }

    @Test func noContextIsAnInternalError() async throws {
        let response = await mcpToolsCallResponse(
            id: .number(4), params: .object(["name": .string("echo")]), tools: Self.tools,
            context: StubContext?.none)
        #expect(response.id == .number(4))
        #expect(response.error == .internalError("Tool execution context is unavailable."))
    }

    @Test func aCallWithNoNameIsInvalidParamsAndRunsNoHook() async throws {
        let context = StubContext()
        let response = await mcpToolsCallResponse(
            id: .number(4), params: .object(["arguments": .object([:])]), tools: Self.tools, context: context)
        #expect(response.error == .invalidParams("tools/call requires a \"name\" and optional \"arguments\"."))
        #expect(context.journal.entries.isEmpty)
    }

    @Test func anUnknownToolIsInvalidParamsAndRunsNoHook() async throws {
        let context = StubContext()
        let response = await call("nope", context: context)
        #expect(response.error == .invalidParams("Unknown tool: nope"))
        #expect(context.journal.entries.isEmpty)
    }

    @Test func aMissingScopeNamesEveryRequiredScopeSortedAndRunsNoHook() async throws {
        let context = StubContext(grantedScopes: [.read])
        let response = await call("write", context: context)
        #expect(response.result == nil)
        #expect(response.error == .insufficientScope("admin read write"))
        #expect(context.journal.entries.isEmpty)
    }

    @Test func coveringScopesRunTheTool() async throws {
        let context = StubContext(grantedScopes: [.admin, .read, .write])
        let response = await call("write", context: context)
        #expect(response.error == nil)
        #expect(response.result == mcpToolSuccessResult(.object([:])))
    }

    // MARK: - tools/list

    @Test func toolsListShowsOnlyTheToolsTheGrantedScopesCover() throws {
        let response = mcpToolsListResponse(
            id: .number(2), params: nil, tools: Self.tools, context: StubContext(grantedScopes: [.read]))
        #expect(try Self.listedNames(response) == ["crash", "echo", "refuse"])
    }

    @Test func toolsListWithNoContextShowsEveryTool() throws {
        let response = mcpToolsListResponse(
            id: .number(2), params: nil, tools: Self.tools, context: StubContext?.none)
        #expect(try Self.listedNames(response) == ["crash", "echo", "refuse", "write"])
    }

    /// A tools/list entry carries each field the tool has, and no key for an
    /// output schema or annotations that the tool does not have.
    @Test func aToolsListEntryCarriesEveryFieldTheToolHas() {
        let full = AnyMCPTool<StubSurface>(
            name: "full", title: "Full tool", description: "Has every field.",
            inputSchema: .object(["type": .string("object")]),
            outputSchema: .object(["type": .string("array")]),
            annotations: MCPToolAnnotations(readOnlyHint: true), requiredScopes: [.read],
            traits: MCPNoToolTraits(), invoke: { arguments, _ in arguments })
        let bare = Self.stubTool("bare") { arguments, _ in arguments }
        #expect(
            mcpToolsListEntries([full, bare]) == [
                .object([
                    "name": .string("full"),
                    "title": .string("Full tool"),
                    "description": .string("Has every field."),
                    "inputSchema": .object(["type": .string("object")]),
                    "outputSchema": .object(["type": .string("array")]),
                    "annotations": .object(["readOnlyHint": .bool(true)]),
                ]),
                .object([
                    "name": .string("bare"),
                    "title": .string("bare"),
                    "description": .string("A stub tool."),
                    "inputSchema": .object([:]),
                ]),
            ])
    }

    /// The success envelope gives the output twice: as JSON text in a
    /// `content` block, for a client that reads only text, and as
    /// `structuredContent`. The other tests in this file compare against this function,
    /// so only this test pins its shape.
    @Test func aSuccessResultCarriesTheOutputAsTextAndAsStructuredContent() {
        let output: JSONValue = .object(["count": .int(3)])
        #expect(
            mcpToolSuccessResult(output)
                == .object([
                    "content": .array([.object(["type": .string("text"), "text": .string(#"{"count":3}"#)])]),
                    "structuredContent": output,
                    "isError": .bool(false),
                ]))
    }

    // MARK: - Routing

    @Test func routingRefusesAnUnsupportedVersionWithItsName() throws {
        let routing = MCPRouting(JSONRPCRequest(jsonrpc: "1.0", id: .number(3), method: "ping", params: nil))
        guard case .refused(let response) = routing else {
            throw IssueRecorded("expected a refusal, got \(routing)")
        }
        #expect(response.id == .number(3))
        #expect(response.error == .invalidRequest("Unsupported \"jsonrpc\" version: 1.0"))
    }

    @Test func routingRefusesAnUnknownMethodWithItsName() throws {
        let routing = MCPRouting(JSONRPCRequest(jsonrpc: "2.0", id: .number(3), method: "frobnicate", params: nil))
        guard case .refused(let response) = routing else {
            throw IssueRecorded("expected a refusal, got \(routing)")
        }
        #expect(response.id == .number(3))
        #expect(response.error == .methodNotFound("frobnicate"))
    }

    @Test func routingHandsAKnownMethodOnWithItsID() throws {
        let routing = MCPRouting(JSONRPCRequest(jsonrpc: "2.0", id: .string("r"), method: "tools/call", params: nil))
        guard case .method(let method, let id) = routing else {
            throw IssueRecorded("expected a method, got \(routing)")
        }
        #expect(method == .toolsCall)
        #expect(id == .string("r"))
    }

    // MARK: - Helpers

    private func call(_ name: String, arguments: JSONValue? = nil, context: StubContext) async -> JSONRPCResponse {
        var params: [String: JSONValue] = ["name": .string(name)]
        if let arguments { params["arguments"] = arguments }
        return await mcpToolsCallResponse(id: .number(4), params: .object(params), tools: Self.tools, context: context)
    }

    private static func listedNames(_ response: JSONRPCResponse) throws -> [String] {
        guard case .object(let result)? = response.result, case .array(let tools)? = result["tools"] else {
            throw IssueRecorded("tools/list returned no tools array: \(String(describing: response.result))")
        }
        return tools.compactMap { tool in
            guard case .object(let fields) = tool, case .string(let name)? = fields["name"] else { return nil }
            return name
        }
    }

    private static let tools = MCPToolRegistry([
        stubTool("echo") { arguments, _ in arguments },
        stubTool("refuse") { _, _ in throw MCPToolError.invalidArguments(detail: "bad") },
        stubTool("crash") { _, _ in throw StubFailure.diskOnFire },
        stubTool("write", scopes: [.write, .read, .admin]) { _, _ in .object([:]) },
    ])

    private static func stubTool(
        _ name: String, scopes: Set<StubScope> = [.read],
        body: @escaping @Sendable (JSONValue, StubContext) async throws -> JSONValue
    ) -> AnyMCPTool<StubSurface> {
        AnyMCPTool(
            name: name, title: name, description: "A stub tool.", inputSchema: .object([:]),
            outputSchema: nil, annotations: nil, requiredScopes: scopes, traits: MCPNoToolTraits(),
            invoke: { arguments, context in
                context.journal.append("run \(name)")
                return try await body(arguments, context)
            })
    }
}

// MARK: - Stub surface

private enum StubScope: String, Hashable, Sendable {
    case read, write, admin
}

private enum StubFailure: Error, CustomStringConvertible {
    case diskOnFire
    var description: String { "disk on fire" }
}

/// What the stub hooks and tools did, in order.
private final class StubJournal: Sendable {
    private let stored = Mutex<[String]>([])
    func append(_ entry: String) { stored.withLock { $0.append(entry) } }
    var entries: [String] { stored.withLock { $0 } }
}

private struct StubContext: MCPCallContext, Sendable {
    var grantedScopes: Set<StubScope> = [.read]
    var logger = Logger(label: "mcp-surface.test")
    var refusesAdmission = false
    var failsBeforeInvoke = false
    let journal = StubJournal()
}

private enum StubSurface: MCPSurface {
    typealias Scope = StubScope
    typealias Context = StubContext
    typealias ToolTraits = MCPNoToolTraits
    typealias Admission = String

    static let logLabel = "Stub MCP"

    static func admit(
        _ tool: AnyMCPTool<Self>, call: MCPToolCall, context: StubContext
    ) async -> Result<String, JSONRPCError> {
        context.journal.append("admit \(call.name)")
        if context.refusesAdmission {
            return .failure(.internalError("refused \(call.name)"))
        }
        return .success("admitted:\(tool.name)")
    }

    static func beforeInvoke(_ tool: AnyMCPTool<Self>, context: StubContext) async throws {
        context.journal.append("before \(tool.name)")
        if context.failsBeforeInvoke {
            throw MCPToolError.notAuthorized(detail: "not admin")
        }
    }

    static func afterSuccess(call: MCPToolCall, context: StubContext) async {
        context.journal.append("after \(call.name)")
    }

    static func finish(
        call: MCPToolCall, admission: String, outcome: MCPToolOutcome, context: StubContext
    ) async {
        context.journal.append("finish \(call.name) \(admission) \(outcome.rawValue)")
    }
}
