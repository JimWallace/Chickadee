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

    /// Decodes part `index` of a compact JWS (0 is the header, 1 the payload).
    private static func jsonPart(_ index: Int, of token: String) throws -> [String: Any] {
        let parts = token.split(separator: ".")
        #expect(parts.count == 3)
        let part = try #require(parts.dropFirst(index).first)
        var base64 = String(part).replacing("-", with: "+").replacing("_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        let data = try #require(Data(base64Encoded: base64))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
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

        let object = try Self.jsonPart(1, of: token)
        #expect(object["client_id"] as? String == "client-7")
        #expect(object["agent_name"] as? String == "Agent Seven")

        let claims = try await authority.verify(token)
        #expect(claims.clientID == "client-7")
        #expect(claims.agentName == "Agent Seven")
    }

    /// Batch 146 hand mutants: `make` and `loadOrGenerate` drop the key ID
    /// they were given, and `mint` signs without a `kid`. A client that
    /// reads the JWKS picks the key by the `kid` in the token header.
    @Test func mintedTokenHeaderNamesTheGivenKeyID() async throws {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcp-key-\(UUID().uuidString).pem").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        let made = try await MCPTokenAuthority.make(
            privateKeyPEM: ES256PrivateKey().pemRepresentation, keyID: "key-made")
        let loaded = try await MCPTokenAuthority.loadOrGenerate(path: path, keyID: "key-loaded")
        for (authority, keyID) in [(made, "key-made"), (loaded, "key-loaded")] {
            #expect(await authority.keyID.string == keyID)
            let token = try await authority.mint(
                subject: "a", scopes: [.read], issuer: "i", audience: "x", ttlSeconds: 60)
            #expect(try Self.jsonPart(0, of: token)["kid"] as? String == keyID)
        }
    }

    /// Batch 146 hand mutants on `publicJWK`: `x` in place of `y`, a wrong
    /// `use`, and no public parameters. The exported JWK alone must verify a
    /// token that the authority mints. (JWTKit already gives the coordinates
    /// in unpadded base64url, so dropping the conversion changes nothing.)
    @Test func publicJWKAloneVerifiesAMintedToken() async throws {
        let authority = try await MCPTokenAuthority.make(
            privateKeyPEM: ES256PrivateKey().pemRepresentation, keyID: "k")
        let jwk = try #require(await authority.publicJWK())
        #expect(
            jwk.filter { !["x", "y"].contains($0.key) } == [
                "kty": "EC", "crv": "P-256", "use": "sig", "alg": "ES256", "kid": "k",
            ])
        for coordinate in ["x", "y"] {
            let value = try #require(jwk[coordinate])
            // 32 bytes in unpadded base64url.
            #expect(value.count == 43)
            #expect(!value.contains { "+/=".contains($0) })
        }

        let jwksJSON = try JSONEncoder().encode(["keys": [jwk]])
        let clientKeys = try await JWTKeyCollection().add(
            jwksJSON: try #require(String(bytes: jwksJSON, encoding: .utf8)))
        let token = try await authority.mint(
            subject: "agent-1", scopes: [.read], issuer: "i", audience: "x", ttlSeconds: 60)
        let claims = try await clientKeys.verify(token, as: MCPAccessTokenClaims.self)
        #expect(claims.sub.value == "agent-1")
    }

    /// Batch 146 hand mutants on `mint`: the scopes are not sorted, `iat` is
    /// left out, `exp` counts from the wall clock and not from `now`, and the
    /// `ContentScope` overload drops `now`, `clientID` or `agentName`. A `now`
    /// far from the wall clock tells the two clocks apart.
    @Test func mintWritesTheGivenTimesSortedScopesAndAttribution() async throws {
        let authority = try await MCPTokenAuthority.make(
            privateKeyPEM: ES256PrivateKey().pemRepresentation, keyID: "k")
        let now = Date().addingTimeInterval(100_000)
        let token = try await authority.mint(
            subject: "a", scopes: [.read], issuer: "i", audience: "x", ttlSeconds: 600,
            clientID: "client-7", agentName: "Agent Seven", now: now)
        let claims = try await authority.verify(token)
        let issuedAt = try #require(claims.iat?.value)
        #expect(abs(issuedAt.timeIntervalSince(now)) < 1)
        #expect(abs(claims.exp.value.timeIntervalSince(now.addingTimeInterval(600))) < 1)
        #expect(claims.clientID == "client-7")
        #expect(claims.agentName == "Agent Seven")

        let unsorted = try await authority.mint(
            subject: "a", scopeStrings: ["content:write", "admin:x", "content:read"], issuer: "i",
            audience: "x", ttlSeconds: 60)
        #expect(try Self.jsonPart(1, of: unsorted)["scope"] as? String == "admin:x content:read content:write")
    }
}
