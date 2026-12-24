// Tests for the ContentTool abstraction: the type-erased invoke round-trip
// (decode -> execute -> encode), the name-keyed registry, and schema/Input
// agreement.  Uses a dummy in-test tool.

import Core
import Testing
import Vapor

@testable import APIServer

@Suite struct ContentToolTests {
    private struct EchoTool: ContentTool {
        struct Input: Decodable, Sendable { let message: String }
        struct Output: Encodable, Sendable { let echoed: String }

        static let name = "echo"
        static let description = "Echoes its message back."
        static let inputSchema: JSONValue = .object([
            "type": .string("object"),
            "properties": .object([
                "message": .object(["type": .string("string")])
            ]),
            "required": .array([.string("message")]),
        ])
        static let requiredScopes: Set<ContentScope> = [.read]

        func execute(_ input: Input, _ context: ToolContext) async throws -> Output {
            Output(echoed: input.message)
        }
    }

    /// A write tool: one write scope among read scopes makes it one.
    private struct FeedbackWriteEchoTool: ContentTool {
        typealias Input = EchoTool.Input
        typealias Output = EchoTool.Output

        static let name = "feedback_echo"
        static let description = "Echoes its message back, and needs a write scope."
        static let inputSchema: JSONValue = EchoTool.inputSchema
        static let requiredScopes: Set<ContentScope> = [.read, .feedbackWrite]

        func execute(_ input: Input, _ context: ToolContext) async throws -> Output {
            Output(echoed: input.message)
        }
    }

    @Test func defaultAnnotationsMarkOnlyToolsWithNoWriteScopeReadOnly() throws {
        let readOnly = try #require(EchoTool.annotations)
        #expect(readOnly.readOnlyHint == true)
        let write = try #require(FeedbackWriteEchoTool.annotations)
        #expect(write.readOnlyHint == false)
        // Erasure carries the annotations to the registry unchanged.
        #expect(EchoTool().erased().annotations?.readOnlyHint == true)
        #expect(FeedbackWriteEchoTool().erased().annotations?.readOnlyHint == false)
    }

    @Test func memberwiseInitCarriesEveryField() async throws {
        let outputSchema: JSONValue = .object(["type": .string("object")])
        let tool = AnyContentTool(
            name: "stub",
            title: "Stub Title",
            description: "Stub description.",
            inputSchema: EchoTool.inputSchema,
            outputSchema: outputSchema,
            annotations: MCPToolAnnotations(readOnlyHint: false),
            requiredScopes: [.write],
            invoke: { _, _ in .string("ran") })
        #expect(tool.name == "stub")
        #expect(tool.title == "Stub Title")
        #expect(tool.description == "Stub description.")
        #expect(tool.inputSchema == EchoTool.inputSchema)
        #expect(tool.outputSchema == outputSchema)
        #expect(tool.annotations?.readOnlyHint == false)
        #expect(tool.requiredScopes == [.write])
        try await withApp(try await Application.make(.testing)) { app in
            let result = try await tool.invoke(.object([:]), mcpContext(app))
            #expect(result == .string("ran"))
        }
    }

    @Test func registryLooksUpByNameAndListsSorted() {
        let registry = ToolRegistry([EchoTool().erased()])
        #expect(registry.tool(named: "echo")?.name == "echo")
        #expect(registry.tool(named: "missing") == nil)
        #expect(registry.all.map(\.name) == ["echo"])
    }

    @Test func titleDerivesFromSnakeCaseName() {
        // The default title Title-Cases the snake_case name; a single-word
        // name just capitalizes.
        #expect(EchoTool.title == "Echo")
        #expect(GetServerInfoTool.title == "Get Server Info")
        #expect(SetAssignmentCourseSectionTool.title == "Set Assignment Course Section")
        #expect(EchoTool().erased().title == "Echo")
    }

    @Test func erasedInvokeDecodesRunsAndEncodes() async throws {
        try await withApp(try await Application.make(.testing)) { app in
            let context = mcpContext(app)
            let result = try await EchoTool().erased().invoke(.object(["message": .string("hi")]), context)
            #expect(result == .object(["echoed": .string("hi")]))
        }
    }

    @Test func erasedInvokeRejectsBadArguments() async throws {
        try await withApp(try await Application.make(.testing)) { app in
            let context = mcpContext(app, scopes: [.read])
            await #expect(throws: MCPToolError.self) {
                _ = try await EchoTool().erased().invoke(.object(["nope": .int(1)]), context)
            }
        }
    }

    @Test func schemaRequiredFieldAgreesWithInput() throws {
        // The schema marks `message` required; Input decodes when present and
        // fails when absent — so schema and Swift type agree.
        #expect(throws: Never.self) {
            _ = try JSONValue.object(["message": .string("ok")]).decoded(as: EchoTool.Input.self)
        }
        #expect(throws: (any Error).self) {
            _ = try JSONValue.object([:]).decoded(as: EchoTool.Input.self)
        }
    }
}
