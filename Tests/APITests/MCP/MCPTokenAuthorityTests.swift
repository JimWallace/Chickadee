// Tests for MCPTokenAuthority and MCPAccessTokenClaims: mint/verify round-trip,
// key persistence, rejection of expired tokens, scope parsing and the wire
// names of the client attribution claims.

import Foundation
import JWT
import Testing

@testable import APIServer

@Suite struct MCPTokenAuthorityTests {
    @Test func mintAndVerifyRoundTrip() async throws {
        let authority = try await MCPTokenAuthority.make(
            privateKeyPEM: ES256PrivateKey().pemRepresentation, keyID: "mcp-1")
        let token = try await authority.mint(
            subject: "agent-1",
            scopes: [.read, .write],
            issuer: "https://chickadee.example",
            audience: "https://chickadee.example/mcp",
            ttlSeconds: 3600
        )
        let claims = try await authority.verify(token)
        #expect(claims.sub.value == "agent-1")
        #expect(claims.iss.value == "https://chickadee.example")
        #expect(claims.aud.value == ["https://chickadee.example/mcp"])
        #expect(claims.scopes == ["content:read", "content:write"])
    }

    @Test func loadOrGeneratePersistsAndReloadsSameKey() async throws {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcp-key-\(UUID().uuidString).pem").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        let first = try await MCPTokenAuthority.loadOrGenerate(path: path, keyID: "k")
        let second = try await MCPTokenAuthority.loadOrGenerate(path: path, keyID: "k")
        let firstPEM = await first.privateKeyPEM
        let secondPEM = await second.privateKeyPEM
        #expect(firstPEM == secondPEM)  // reloaded, not regenerated
    }

    @Test func rejectsExpiredToken() async throws {
        let authority = try await MCPTokenAuthority.make(
            privateKeyPEM: ES256PrivateKey().pemRepresentation, keyID: "k")
        let token = try await authority.mint(
            subject: "a", scopes: [.read], issuer: "i", audience: "x", ttlSeconds: -10)
        await #expect(throws: (any Error).self) {
            _ = try await authority.verify(token)
        }
    }

    private static func claims(scope: String?) -> MCPAccessTokenClaims {
        MCPAccessTokenClaims(
            sub: SubjectClaim(value: "agent-1"),
            iss: IssuerClaim(value: "i"),
            aud: AudienceClaim(value: "x"),
            exp: ExpirationClaim(value: Date().addingTimeInterval(60)),
            iat: nil,
            scope: scope,
            clientID: nil,
            agentName: nil
        )
    }

    /// Batch 87 hand mutants on `MCPAccessTokenClaims.scopes`: empty parts
    /// kept, and a nil `scope` read as a default scope. A token without a
    /// `scope` claim must carry no scope, so the bearer middleware refuses it.
    @Test func scopesDropEmptyPartsAndAreEmptyWithoutAScopeClaim() {
        #expect(Self.claims(scope: " content:read  content:write ").scopes == ["content:read", "content:write"])
        #expect(Self.claims(scope: nil).scopes.isEmpty)
        #expect(Self.claims(scope: "").scopes.isEmpty)
    }

    /// Batch 87 hand mutants: the coding keys of `clientID` and `agentName`
    /// lose their snake-case names. A round trip through the same struct
    /// cannot see that. A token minted before a deploy and verified after it
    /// can: its audit attribution would read nil.
    @Test func clientAttributionClaimsUseTheirSnakeCaseWireNames() async throws {
        let authority = try await MCPTokenAuthority.make(
            privateKeyPEM: ES256PrivateKey().pemRepresentation, keyID: "k")
        let token = try await authority.mint(
            subject: "user-1", scopeStrings: ["content:read"], issuer: "i", audience: "x",
            ttlSeconds: 60, clientID: "client-7", agentName: "Agent Seven")

        let payloadPart = try #require(token.split(separator: ".").dropFirst().first)
        var base64 = String(payloadPart).replacing("-", with: "+").replacing("_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        let payload = try #require(Data(base64Encoded: base64))
        let object = try #require(try JSONSerialization.jsonObject(with: payload) as? [String: Any])
        #expect(object["client_id"] as? String == "client-7")
        #expect(object["agent_name"] as? String == "Agent Seven")

        let claims = try await authority.verify(token)
        #expect(claims.clientID == "client-7")
        #expect(claims.agentName == "Agent Seven")
    }
}
