// Tests for the unauthenticated MCP discovery endpoints: RFC 9728 protected-
// resource metadata and the JWKS export of the ES256 signing key.

import Core
import Foundation
import JWT
import Testing
import VaporTesting

@testable import APIServer

@Suite struct MCPMetadataRoutesTests {
    private let issuer = "https://chickadee.example"
    private let resource = "https://chickadee.example/mcp"

    private func makeApp(
        advertisedScopes: [ContentScope] = MCPMode.readWrite.advertisedScopes,
        endpoints: MCPEndpoints? = nil
    ) async throws -> Application {
        let authority = try await MCPTokenAuthority.make(
            privateKeyPEM: ES256PrivateKey().pemRepresentation, keyID: "mcp-1")
        let endpoints = endpoints ?? MCPEndpoints(issuer: issuer, resource: resource, metadataOrigin: issuer)
        return try await makeTestingApplication { app in
            app.mcpTokenAuthority = authority
            try app.register(
                collection: MCPMetadataRoutes(endpoints: endpoints, advertisedScopes: advertisedScopes))
        }
    }

    /// Three different values, so a field that reads the wrong one of them
    /// shows in the document.
    private let distinctEndpoints = MCPEndpoints(
        issuer: "https://issuer.example", resource: "https://resource.example/mcp",
        metadataOrigin: "https://metadata.example")

    private func decodedBody(_ res: TestResponse) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(res.body.string.utf8))
    }

    private func scopesSupported(_ res: TestResponse) -> [String]? {
        let object =
            (try? JSONSerialization.jsonObject(with: Data(res.body.string.utf8))) as? [String: Any]
        return object?["scopes_supported"] as? [String]
    }

    @Test func protectedResourceMetadataAdvertisesServerAndScopes() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "/.well-known/oauth-protected-resource") { res async in
                #expect(res.status == .ok)
                #expect(res.headers.contentType == .json)
                let body = String(buffer: res.body)
                #expect(body.contains("\"resource\""))
                #expect(body.contains("\"authorization_servers\""))
                #expect(body.contains("chickadee.example"))
                #expect(
                    scopesSupported(res) == ["content:read", "content:write", "feedback:read", "feedback:write"])
            }
        }
    }

    /// The whole RFC 9728 document: the resource, the issuer as its only
    /// authorization server, the scopes, and the header as the only bearer
    /// method.
    @Test func protectedResourceMetadataIsTheExactDocument() async throws {
        try await withApp(try await makeApp(endpoints: distinctEndpoints)) { app in
            try await app.asyncTest(.GET, "/.well-known/oauth-protected-resource") { res async throws in
                #expect(res.status == .ok)
                let expected = JSONValue.object([
                    "resource": .string("https://resource.example/mcp"),
                    "authorization_servers": .array([.string("https://issuer.example")]),
                    "scopes_supported": .array(
                        ["content:read", "content:write", "feedback:read", "feedback:write"].map { .string($0) }),
                    "bearer_methods_supported": .array([.string("header")]),
                ])
                #expect(try decodedBody(res) == expected)
            }
        }
    }

    /// In read_only the protected-resource metadata must advertise only
    /// `content:read` — advertising `content:write` here is what made Claude
    /// request a scope the server then refused, breaking the connect flow.
    @Test func protectedResourceMetadataReadOnlyAdvertisesOnlyRead() async throws {
        try await withApp(try await makeApp(advertisedScopes: MCPMode.readOnly.advertisedScopes)) { app in
            try await app.asyncTest(.GET, "/.well-known/oauth-protected-resource") { res async in
                #expect(res.status == .ok)
                #expect(scopesSupported(res) == ["content:read", "feedback:read"])
            }
        }
    }

    @Test func authorizationServerMetadataAdvertisesEndpoints() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "/.well-known/oauth-authorization-server") { res async in
                #expect(res.status == .ok)
                // Decode rather than substring-match: Linux's JSONEncoder escapes
                // "/" as "\/", so a raw `contains("/oauth/authorize")` would miss.
                let object =
                    (try? JSONSerialization.jsonObject(with: Data(res.body.string.utf8)))
                    as? [String: Any]
                #expect((object?["authorization_endpoint"] as? String)?.hasSuffix("/oauth/authorize") == true)
                #expect((object?["token_endpoint"] as? String)?.hasSuffix("/oauth/token") == true)
                #expect((object?["registration_endpoint"] as? String)?.hasSuffix("/oauth/register") == true)
                #expect((object?["code_challenge_methods_supported"] as? [String])?.contains("S256") == true)
                #expect(
                    (object?["scopes_supported"] as? [String]) == [
                        "content:read", "content:write", "feedback:read", "feedback:write",
                    ])
                // RFC 9207 (SEP-2468): clients validate `iss` on authorization
                // responses; the metadata must advertise that we emit it.
                #expect((object?["authorization_response_iss_parameter_supported"] as? Bool) == true)
            }
        }
    }

    /// The whole RFC 8414 document. The issuer is the issuer, and each
    /// endpoint and the JWKS URI are on the metadata origin.
    @Test func authorizationServerMetadataIsTheExactDocument() async throws {
        try await withApp(try await makeApp(endpoints: distinctEndpoints)) { app in
            try await app.asyncTest(.GET, "/.well-known/oauth-authorization-server") { res async throws in
                #expect(res.status == .ok)
                #expect(res.headers.contentType == .json)
                let expected = JSONValue.object([
                    "issuer": .string("https://issuer.example"),
                    "authorization_endpoint": .string("https://metadata.example/oauth/authorize"),
                    "token_endpoint": .string("https://metadata.example/oauth/token"),
                    "registration_endpoint": .string("https://metadata.example/oauth/register"),
                    "jwks_uri": .string("https://metadata.example/.well-known/jwks.json"),
                    "scopes_supported": .array(
                        ["content:read", "content:write", "feedback:read", "feedback:write"].map { .string($0) }),
                    "response_types_supported": .array([.string("code")]),
                    "grant_types_supported": .array([.string("authorization_code"), .string("refresh_token")]),
                    "code_challenge_methods_supported": .array([.string("S256")]),
                    "token_endpoint_auth_methods_supported": .array([.string("none")]),
                    "authorization_response_iss_parameter_supported": .bool(true),
                ])
                #expect(try decodedBody(res) == expected)
            }
        }
    }

    /// The authorization-server metadata must mirror the mode too: read_only
    /// advertises only `content:read`.
    @Test func authorizationServerMetadataReadOnlyAdvertisesOnlyRead() async throws {
        try await withApp(try await makeApp(advertisedScopes: MCPMode.readOnly.advertisedScopes)) { app in
            try await app.asyncTest(.GET, "/.well-known/oauth-authorization-server") { res async in
                #expect(res.status == .ok)
                #expect(scopesSupported(res) == ["content:read", "feedback:read"])
            }
        }
    }

    @Test func jwksExportsTheSigningKey() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "/.well-known/jwks.json") { res async in
                #expect(res.status == .ok)
                let body = String(buffer: res.body)
                #expect(body.contains("\"kty\":\"EC\""))
                #expect(body.contains("P-256"))
                #expect(body.contains("\"kid\":\"mcp-1\""))
                #expect(body.contains("\"x\""))
                #expect(body.contains("\"y\""))
            }
        }
    }

    @Test func jwksWithoutAuthorityReturnsEmptyKeySet() async throws {
        let app = try await makeTestingApplication { app in
            try app.register(
                collection: MCPMetadataRoutes(
                    endpoints: MCPEndpoints(issuer: issuer, resource: resource, metadataOrigin: issuer),
                    advertisedScopes: MCPMode.readWrite.advertisedScopes))
        }
        try await withApp(app) { app in
            try await app.asyncTest(.GET, "/.well-known/jwks.json") { res async in
                #expect(res.status == .ok)
                #expect(String(buffer: res.body).contains("\"keys\":[]"))
            }
        }
    }
}
