// Tests for MCPConfig defaults and its wiring into AppConfig.

import Testing

@testable import APIServer

@Suite struct MCPConfigTests {
    @Test func defaultIsOffWithSensibleValues() {
        let config = MCPConfig.default
        #expect(config.mode == .off)
        #expect(config.allowedHosts.isEmpty)
        #expect(config.allowedOrigins.isEmpty)
        #expect(config.tokenTTLSeconds == 86_400)
        #expect(config.issuer == nil)
        #expect(config.resource == nil)
        #expect(config.signingKeyPath == ".mcp-signing-key")
    }

    @Test func appConfigTestDefaultsIncludeOffMCP() {
        #expect(AppConfig.testDefaults().mcp.mode == .off)
    }

    @Test(arguments: [
        ("off", MCPMode.off),
        ("read_only", .readOnly),
        ("readonly", .readOnly),
        ("read-only", .readOnly),
        ("read", .readOnly),
        ("read_write", .readWrite),
        ("readwrite", .readWrite),
        ("on", .readWrite),
        ("true", .readWrite),
        ("RW", .readWrite),
        ("  read_only  ", .readOnly),
        ("garbage", .off),
        ("", .off),
    ])
    func parsesEnvValues(_ raw: String, _ expected: MCPMode) {
        #expect(MCPMode.parse(raw) == expected)
    }

    @Test func parseNilIsOff() {
        #expect(MCPMode.parse(nil) == .off)
    }

    @Test func scopeCeilingMatchesMode() {
        #expect(MCPMode.off.scopeCeiling.isEmpty)
        #expect(MCPMode.readOnly.scopeCeiling == [.read, .feedbackRead])
        #expect(MCPMode.readWrite.scopeCeiling == [.read, .write, .feedbackRead, .feedbackWrite])
        #expect(MCPMode.off.isMounted == false)
        #expect(MCPMode.readOnly.isMounted)
        #expect(MCPMode.readWrite.isMounted)
    }

    /// `advertisedScopes` is the single source of truth for the discovery
    /// metadata and DCR; order is stable (read before write) for deterministic
    /// JSON output.
    @Test func advertisedScopesMatchMode() {
        #expect(MCPMode.off.advertisedScopes.isEmpty)
        #expect(MCPMode.readOnly.advertisedScopes == [.read, .feedbackRead])
        #expect(MCPMode.readWrite.advertisedScopes == [.read, .write, .feedbackRead, .feedbackWrite])
    }

    /// `scopeCeiling` (the set used for per-request clamping) must always be the
    /// set projection of `advertisedScopes`, so the runtime can never honor a
    /// scope the metadata didn't advertise — or vice versa.
    @Test func scopeCeilingIsTheSetOfAdvertisedScopes() {
        for mode in MCPMode.allCases {
            #expect(mode.scopeCeiling == Set(mode.advertisedScopes))
        }
    }
}

// MARK: - Reading the environment and the init defaults
//
// Mutation batch 152 (2026-12-28) mutated `MCPConfig.swift` by hand. Muter
// makes no mutant in that file (it has no comparison, no logical connector,
// no ternary and no discarded call), and before these tests no test read
// `fromEnvironment` past `MCP_MODE`. So a variable read from the wrong key, a
// changed fallback, a removed floor or a changed init default was not seen.

extension MCPConfigTests {
    /// Every variable that `fromEnvironment` reads, cleared, so that the host
    /// environment cannot change a result.
    private static let cleared: [String: String?] = [
        "MCP_MODE": nil, "MCP_ALLOWED_HOSTS": nil, "MCP_ALLOWED_ORIGINS": nil,
        "MCP_TOKEN_TTL_SECONDS": nil, "MCP_SIGNING_KEY_PATH": nil, "MCP_ISSUER": nil,
        "MCP_RESOURCE": nil, "MCP_ACCESS_TOKEN_TTL_SECONDS": nil, "MCP_GRANT_TTL_DAYS": nil,
        "MCP_OAUTH_RATE_LIMIT_PER_MIN": nil, "MCP_MAX_REGISTERED_CLIENTS": nil,
        "MCP_MAX_REDIRECT_URIS": nil, "MCP_ALLOW_OPEN_GUARDS": nil,
    ]

    private static func config(
        workDir: String = "/srv/chickadee/", _ overrides: [String: String]
    ) async throws -> MCPConfig {
        var environment = cleared
        for (key, value) in overrides { environment[key] = value }
        return try await withTestEnvironment(environment) {
            MCPConfig.fromEnvironment(workDir: workDir)
        }
    }

    /// Each field comes from its own variable. The values differ from every
    /// default, and the hosts and origins differ from each other, so a field
    /// that reads another key, or ignores its key, fails here.
    @Test func fromEnvironmentReadsEachFieldFromItsOwnVariable() async throws {
        let config = try await Self.config([
            "MCP_MODE": "read_write",
            "MCP_ALLOWED_HOSTS": "chickadee.example, Alt.Example",
            "MCP_ALLOWED_ORIGINS": "https://chickadee.example",
            "MCP_TOKEN_TTL_SECONDS": "7200",
            "MCP_SIGNING_KEY_PATH": "/keys/mcp.pem",
            "MCP_ISSUER": "https://issuer.example",
            "MCP_RESOURCE": "https://chickadee.example/mcp",
            "MCP_ACCESS_TOKEN_TTL_SECONDS": "300",
            "MCP_GRANT_TTL_DAYS": "90",
            "MCP_OAUTH_RATE_LIMIT_PER_MIN": "12",
            "MCP_MAX_REGISTERED_CLIENTS": "250",
            "MCP_MAX_REDIRECT_URIS": "3",
            "MCP_ALLOW_OPEN_GUARDS": "yes",
        ])
        #expect(config.mode == .readWrite)
        #expect(config.allowedHosts == ["chickadee.example", "alt.example"])
        #expect(config.allowedOrigins == ["https://chickadee.example"])
        #expect(config.tokenTTLSeconds == 7200)
        #expect(config.signingKeyPath == "/keys/mcp.pem")
        #expect(config.issuer == "https://issuer.example")
        #expect(config.resource == "https://chickadee.example/mcp")
        #expect(config.accessTokenTTLSeconds == 300)
        #expect(config.grantTTLDays == 90)
        #expect(config.oauthRateLimitPerMin == 12)
        #expect(config.maxRegisteredClients == 250)
        #expect(config.maxRedirectURIsPerClient == 3)
        #expect(config.allowOpenTransportGuards)
    }

    /// With no variable set, each field takes the default that its doc
    /// comment states, and the signing key goes in the work directory.
    @Test func fromEnvironmentUsesTheDocumentedDefaultsWhenNothingIsSet() async throws {
        let config = try await Self.config([:])
        #expect(config.mode == .off)
        #expect(config.allowedHosts.isEmpty)
        #expect(config.allowedOrigins.isEmpty)
        #expect(config.tokenTTLSeconds == 86_400)
        #expect(config.signingKeyPath == "/srv/chickadee/.mcp-signing-key")
        #expect(config.issuer == nil)
        #expect(config.resource == nil)
        #expect(config.accessTokenTTLSeconds == 600)
        #expect(config.grantTTLDays == 120)
        #expect(config.oauthRateLimitPerMin == 30)
        #expect(config.maxRegisteredClients == 1000)
        #expect(config.maxRedirectURIsPerClient == 5)
        #expect(config.allowOpenTransportGuards == false)
    }

    /// The three OAuth limits never go below 1. A limit of 0 would refuse
    /// every token request, every registration, or every redirect URI.
    @Test(arguments: ["0", "-5"])
    func fromEnvironmentFloorsTheOAuthLimitsAtOne(_ raw: String) async throws {
        let config = try await Self.config([
            "MCP_OAUTH_RATE_LIMIT_PER_MIN": raw,
            "MCP_MAX_REGISTERED_CLIENTS": raw,
            "MCP_MAX_REDIRECT_URIS": raw,
        ])
        #expect(config.oauthRateLimitPerMin == 1)
        #expect(config.maxRegisteredClients == 1)
        #expect(config.maxRedirectURIsPerClient == 1)
    }

    /// A value that does not parse falls back to the default, as an unset
    /// variable does.
    @Test func fromEnvironmentIgnoresAValueThatDoesNotParse() async throws {
        let config = try await Self.config([
            "MCP_TOKEN_TTL_SECONDS": "a day",
            "MCP_GRANT_TTL_DAYS": "forever",
            "MCP_ALLOW_OPEN_GUARDS": "maybe",
        ])
        #expect(config.tokenTTLSeconds == 86_400)
        #expect(config.grantTTLDays == 120)
        #expect(config.allowOpenTransportGuards == false)
    }

    /// The memberwise init keeps each argument, and its defaults match the
    /// documented values. Most MCP suites build an `MCPConfig` with this init and
    /// rely on these defaults.
    @Test func initKeepsItsArgumentsAndDefaultsTheRest() {
        let config = MCPConfig(
            mode: .readOnly,
            allowedHosts: ["chickadee.example"],
            allowedOrigins: ["https://chickadee.example"],
            tokenTTLSeconds: 60,
            signingKeyPath: "/keys/mcp.pem",
            issuer: "https://issuer.example",
            resource: "https://chickadee.example/mcp"
        )
        #expect(config.mode == .readOnly)
        #expect(config.allowedHosts == ["chickadee.example"])
        #expect(config.allowedOrigins == ["https://chickadee.example"])
        #expect(config.tokenTTLSeconds == 60)
        #expect(config.signingKeyPath == "/keys/mcp.pem")
        #expect(config.issuer == "https://issuer.example")
        #expect(config.resource == "https://chickadee.example/mcp")
        #expect(config.accessTokenTTLSeconds == 600)
        #expect(config.grantTTLDays == 120)
        #expect(config.oauthRateLimitPerMin == 30)
        #expect(config.maxRegisteredClients == 1000)
        #expect(config.maxRedirectURIsPerClient == 5)
        #expect(config.allowOpenTransportGuards == false)
    }
}
