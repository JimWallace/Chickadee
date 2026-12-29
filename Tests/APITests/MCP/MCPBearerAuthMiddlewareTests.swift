// Tests for MCPBearerAuthMiddleware: missing/invalid token, audience binding,
// insufficient-scope, and the happy path surfacing the principal.

import JWT
import Testing
import VaporTesting

@testable import APIServer

@Suite struct MCPBearerAuthMiddlewareTests {
    private let issuer = "https://chickadee.example"
    private let resource = "https://chickadee.example/mcp"
    private let metadataURL = "https://chickadee.example/.well-known/oauth-protected-resource"

    /// Builds a test app with the authority set and a `/guarded` route behind
    /// the middleware that echoes the principal.
    private func makeGuardedApp(installAuthority: Bool = true) async throws -> (Application, MCPTokenAuthority) {
        let authority = try await MCPTokenAuthority.make(
            privateKeyPEM: ES256PrivateKey().pemRepresentation, keyID: "k")
        let app = try await makeTestingApplication { app in
            if installAuthority { app.mcpTokenAuthority = authority }
            // The middleware clamps token scopes to the mode's ceiling; mounting it
            // at all implies a mounted, write-capable mode in production.
            app.appConfig = .testDefaults(
                mcp: MCPConfig(
                    mode: .readWrite, allowedHosts: [], allowedOrigins: [],
                    tokenTTLSeconds: 3600, signingKeyPath: "unused", issuer: issuer, resource: resource))
            let middleware = MCPBearerAuthMiddleware(
                expectedIssuer: issuer, expectedAudience: resource, resourceMetadataURL: metadataURL)
            app.grouped(middleware).get("guarded") { req in
                guard let principal = req.mcpPrincipal else { return "none" }
                let scopes = principal.grantedScopes.map(\.rawValue).sorted().joined(separator: ",")
                return "\(principal.subject):\(scopes)"
            }
        }
        return (app, authority)
    }

    @Test func missingTokenReturns401WithChallenge() async throws {
        let (app, _) = try await makeGuardedApp()
        try await withApp(app) { app in
            try await app.asyncTest(.GET, "/guarded") { res async in
                #expect(res.status == .unauthorized)
                #expect(res.headers.first(name: .wwwAuthenticate)?.contains("resource_metadata=") == true)
            }
        }
    }

    @Test func validTokenPassesAndSurfacesPrincipal() async throws {
        let (app, authority) = try await makeGuardedApp()
        try await withApp(app) { app in
            let token = try await authority.mint(
                subject: "agent", scopes: [.read, .write],
                issuer: issuer, audience: resource, ttlSeconds: 3600)
            try await app.asyncTest(
                .GET, "/guarded", headers: ["Authorization": "Bearer \(token)"]
            ) { res async in
                #expect(res.status == .ok)
                #expect(String(buffer: res.body) == "agent:content:read,content:write")
            }
        }
    }

    @Test func wrongAudienceReturns401() async throws {
        let (app, authority) = try await makeGuardedApp()
        try await withApp(app) { app in
            let token = try await authority.mint(
                subject: "a", scopes: [.read],
                issuer: issuer, audience: "https://evil.example/mcp", ttlSeconds: 3600)
            try await app.asyncTest(
                .GET, "/guarded", headers: ["Authorization": "Bearer \(token)"]
            ) { res async in
                #expect(res.status == .unauthorized)
            }
        }
    }

    @Test func tokenWithoutContentScopeReturns403() async throws {
        let (app, authority) = try await makeGuardedApp()
        try await withApp(app) { app in
            let token = try await authority.mint(
                subject: "a", scopes: [],
                issuer: issuer, audience: resource, ttlSeconds: 3600)
            try await app.asyncTest(
                .GET, "/guarded", headers: ["Authorization": "Bearer \(token)"]
            ) { res async in
                #expect(res.status == .forbidden)
                #expect(res.headers.first(name: .wwwAuthenticate)?.contains("insufficient_scope") == true)
            }
        }
    }

    /// The challenge for a request with no token names no error (RFC 6750
    /// section 3.1): the client has not tried to authenticate yet.
    @Test func missingTokenChallengeNamesNoError() async throws {
        let (app, _) = try await makeGuardedApp()
        try await withApp(app) { app in
            try await app.asyncTest(.GET, "/guarded") { res async in
                #expect(res.status == .unauthorized)
                #expect(res.headers.first(name: .wwwAuthenticate) == "Bearer resource_metadata=\"\(metadataURL)\"")
            }
        }
    }

    @Test func wrongAudienceChallengeSaysInvalidToken() async throws {
        let (app, authority) = try await makeGuardedApp()
        try await withApp(app) { app in
            let token = try await authority.mint(
                subject: "a", scopes: [.read],
                issuer: issuer, audience: "https://chickadee.example/admin-mcp", ttlSeconds: 3600)
            try await app.asyncTest(
                .GET, "/guarded", headers: ["Authorization": "Bearer \(token)"]
            ) { res async in
                #expect(res.status == .unauthorized)
                #expect(
                    res.headers.first(name: .wwwAuthenticate)
                        == "Bearer resource_metadata=\"\(metadataURL)\", error=\"invalid_token\"")
            }
        }
    }

    /// A server that mounts the gate without a token authority is
    /// misconfigured. The request fails as a server error, not as a
    /// challenge that tells the client to get a new token.
    @Test func aMissingTokenAuthorityIsAServerError() async throws {
        let (app, authority) = try await makeGuardedApp(installAuthority: false)
        try await withApp(app) { app in
            let token = try await authority.mint(
                subject: "agent", scopes: [.read],
                issuer: issuer, audience: resource, ttlSeconds: 3600)
            try await app.asyncTest(
                .GET, "/guarded", headers: ["Authorization": "Bearer \(token)"]
            ) { res async in
                #expect(res.status == .internalServerError)
                #expect(res.headers.first(name: .wwwAuthenticate) == nil)
            }
        }
    }
}
