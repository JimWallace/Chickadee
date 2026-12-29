// Round-trip tests for the JSON-RPC 2.0 framing types used by the MCP endpoint.

import Core
import Foundation
import Testing

@testable import APIServer

@Suite struct MCPCodecTests {
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    @Test func decodesRequestWithIntegerID() throws {
        let json = #"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}"#
        let request = try decoder.decode(JSONRPCRequest.self, from: Data(json.utf8))
        #expect(request.jsonrpc == "2.0")
        #expect(request.id == .number(1))
        #expect(request.method == "tools/list")
        #expect(request.isNotification == false)
    }

    @Test func decodesRequestWithStringID() throws {
        let json = #"{"jsonrpc":"2.0","id":"abc","method":"ping"}"#
        let request = try decoder.decode(JSONRPCRequest.self, from: Data(json.utf8))
        #expect(request.id == .string("abc"))
        #expect(request.params == nil)
    }

    @Test func decodesNotificationWhenIDAbsent() throws {
        let json = #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#
        let request = try decoder.decode(JSONRPCRequest.self, from: Data(json.utf8))
        #expect(request.isNotification)
        #expect(request.id == nil)
    }

    @Test func distinguishesExplicitNullIDFromNotification() throws {
        let json = #"{"jsonrpc":"2.0","id":null,"method":"ping"}"#
        let request = try decoder.decode(JSONRPCRequest.self, from: Data(json.utf8))
        #expect(request.isNotification == false)
        #expect(request.id == .null)
    }

    /// JSON-RPC allows only a string, an integer or null as an `id`. Any
    /// other JSON value makes the whole request unreadable.
    @Test(arguments: ["true", "1.5", #"{"n":1}"#, "[1]"])
    func refusesAnIDThatIsNotAStringIntegerOrNull(id: String) {
        let json = #"{"jsonrpc":"2.0","id":"# + id + #","method":"ping"}"#
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(JSONRPCRequest.self, from: Data(json.utf8))
        }
    }

    @Test func encodesSuccessResponse() throws {
        let response = JSONRPCResponse.success(id: .number(7), result: .object(["ok": .bool(true)]))
        let roundTripped = try decoder.decode(JSONValue.self, from: encoder.encode(response))
        #expect(
            roundTripped
                == .object([
                    "jsonrpc": .string("2.0"),
                    "id": .int(7),
                    "result": .object(["ok": .bool(true)]),
                ]))
    }

    @Test func encodesErrorResponseWithNullIDFallback() throws {
        let response = JSONRPCResponse.failure(id: nil, error: .methodNotFound("frobnicate"))
        let roundTripped = try decoder.decode(JSONValue.self, from: encoder.encode(response))
        #expect(
            roundTripped
                == .object([
                    "jsonrpc": .string("2.0"),
                    "id": .null,
                    "error": .object([
                        "code": .int(-32_601),
                        "message": .string("Method not found: frobnicate"),
                    ]),
                ]))
    }

    @Test func errorResponseOmitsResultKey() throws {
        let response = JSONRPCResponse.failure(id: .number(1), error: .invalidParams("bad"))
        let roundTripped = try decoder.decode(JSONValue.self, from: encoder.encode(response))
        let fields = try #require(roundTripped.objectFields)
        #expect(fields["result"] == nil)
        #expect(fields["error"] != nil)
    }

    @Test func typedDecodingFromJSONValue() throws {
        struct Args: Decodable, Equatable {
            let courseCode: String
            let limit: Int
        }
        let value = JSONValue.object(["courseCode": .string("CS136"), "limit": .int(10)])
        let args = try value.decoded(as: Args.self)
        #expect(args == Args(courseCode: "CS136", limit: 10))
    }

    /// Mutation batch 151: the request keeps its `params` as sent.
    @Test func decodesRequestParams() throws {
        let json = #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"ping","arguments":{"n":1}}}"#
        let request = try decoder.decode(JSONRPCRequest.self, from: Data(json.utf8))
        #expect(
            request.params
                == .object([
                    "name": .string("ping"),
                    "arguments": .object(["n": .int(1)]),
                ]))
    }

    /// Mutation batch 151: a response echoes each kind of `id` in its own JSON
    /// type. A string id stays a string, and a number stays a number.
    @Test(arguments: [
        (JSONRPCID.string("req-1"), JSONValue.string("req-1")),
        (JSONRPCID.number(42), JSONValue.int(42)),
        (JSONRPCID.null, JSONValue.null),
    ])
    func aResponseEchoesTheIDInItsOwnType(id: JSONRPCID, expected: JSONValue) throws {
        let response = JSONRPCResponse.success(id: id, result: .object([:]))
        let fields = try #require(try decoder.decode(JSONValue.self, from: encoder.encode(response)).objectFields)
        #expect(fields["id"] == expected)
    }

    /// Mutation batch 151: each standard JSON-RPC 2.0 error has the code that
    /// the specification gives it. A client reads the code, so it must not
    /// move.
    @Test func eachStandardErrorHasItsSpecCodeAndMessage() {
        #expect(JSONRPCError.parseError() == JSONRPCError(code: -32_700, message: "Parse error"))
        #expect(JSONRPCError.invalidRequest("bad") == JSONRPCError(code: -32_600, message: "bad"))
        #expect(JSONRPCError.methodNotFound("x") == JSONRPCError(code: -32_601, message: "Method not found: x"))
        #expect(JSONRPCError.invalidParams("bad") == JSONRPCError(code: -32_602, message: "Invalid params: bad"))
        #expect(JSONRPCError.internalError("boom") == JSONRPCError(code: -32_603, message: "boom"))
    }

    /// Mutation batch 151: the three MCP protocol codes are the values that the
    /// 2026-07-28 specification defines, and the scope denial keeps -32001.
    @Test func eachMCPErrorCodeIsTheSpecValue() {
        #expect(JSONRPCError.headerMismatchCode == -32_020)
        #expect(JSONRPCError.missingRequiredClientCapabilityCode == -32_021)
        #expect(JSONRPCError.unsupportedProtocolVersionCode == -32_022)
        #expect(JSONRPCError.insufficientScopeCode == -32_001)
        #expect(
            JSONRPCError.headerMismatch("the name header is required.")
                == JSONRPCError(code: -32_020, message: "Header mismatch: the name header is required."))
        #expect(
            JSONRPCError.insufficientScope("content:read content:write")
                == JSONRPCError(
                    code: -32_001, message: "Insufficient scope.", data: .string("content:read content:write")))
        #expect(
            JSONRPCError.unsupportedProtocolVersion(requested: "1900-01-01")
                == JSONRPCError(
                    code: -32_022,
                    message: "Unsupported protocol version",
                    data: .object([
                        "supported": .array(MCPProtocol.advertisedVersions.map { .string($0) }),
                        "requested": .string("1900-01-01"),
                    ])))
    }

    /// Mutation batch 151: the `text` block of a tool result is compact JSON,
    /// with no line breaks or indentation.
    @Test func encodedStringIsCompactJSON() throws {
        let value = JSONValue.object(["items": .array([.int(1), .int(2)])])
        #expect(try value.encodedString() == #"{"items":[1,2]}"#)
    }
}

private extension JSONValue {
    /// The underlying object dictionary, or nil if this value is not an object.
    var objectFields: [String: JSONValue]? {
        if case .object(let fields) = self { return fields }
        return nil
    }
}
