// Tests/APITests/MCP/MCPResourceNotFoundDataTests.swift
//
// A refused resources/read names the URI it refused in `error.data.uri`
// (SEP-2164, a SHOULD), so a client that sent several reads can tell which one
// failed. The official conformance suite checks it
// (`sep-2164-resource-not-found:sep-2164-data-uri`).

import Core
import Fluent
import Testing
import Vapor

@testable import APIServer

@Suite struct MCPResourceNotFoundDataTests {
    @Test func anUnknownResourceCarriesItsURIInTheErrorData() async throws {
        try await withTestApp { app in
            let course = try await makeTestCourse(on: app, code: "CS136", name: "Intro")
            let prof = try await makeTestUser(on: app, username: "prof", role: "instructor")
            try await makeTestEnrollment(on: app, userID: prof.requireID(), courseID: course.requireID())
            let uri = "chickadee://nothing/here"

            let response = try #require(
                await MCPDispatcher(serverInfo: MCPServerInfo(name: "t", version: "t")).dispatch(
                    JSONRPCRequest(
                        jsonrpc: "2.0", id: .number(1), method: "resources/read",
                        params: .object(["uri": .string(uri)])),
                    context: mcpContext(app, subject: "prof", scopes: [.read])))
            let error = try #require(response.error)
            #expect(error.code == JSONRPCError.invalidParamsCode)
            #expect(error.data == .object(["uri": .string(uri)]))
        }
    }
}
