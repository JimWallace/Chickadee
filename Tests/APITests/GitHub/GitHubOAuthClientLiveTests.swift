// Tests/APITests/GitHub/GitHubOAuthClientLiveTests.swift
//
// The live account-linking client's request builders and status rules
// (#1775): the code exchange's form body, the user read, the revoke's body
// and Basic authorization, and the installation and membership reads. Vapor's
// client is replaced with `ScriptedGitHubClient`, so nothing here reaches the
// network. `withRevokedUserToken` is tested with a recording client.

import Foundation
import NIOConcurrencyHelpers
import Testing
import Vapor
import VaporTesting

@testable import APIServer

@Suite(.serialized) final class GitHubOAuthClientLiveTests {
    static let api = "https://api.github.com"
    static let tokenURL = "POST https://github.com/login/oauth/access_token"

    let app: Application

    init() async throws {
        app = try await makeTestApp(prefix: "chickadee-github-oauth-live")
    }

    static let exchange = GitHubCodeExchange(
        clientID: "Iv1.client", clientSecret: "client-secret", code: "code123", codeVerifier: "verifier456",
        redirectURI: "https://courses.example.edu/github/callback")

    private func scripted(
        _ answers: ScriptedGitHubClient.Script
    ) -> (
        GitHubOAuthClient, NIOLockedValueBox<[ScriptedGitHubClient.Sent]>,
        NIOLockedValueBox<ScriptedGitHubClient.Script>
    ) {
        let github = app.useScriptedGitHub()
        github.script.withLockedValue { $0 = answers }
        return (.live(app: app), github.sent, github.script)
    }

    /// The exchange sends the PKCE verifier and the redirect URI as a form,
    /// and reads the token from a JSON answer.
    @Test func theCodeExchangeSendsAFormAndReadsTheToken() async throws {
        try await withApp(app) { _ throws in
            let (client, sent, _) = scripted([
                Self.tokenURL: .json(#"{"access_token":"gho_abc","token_type":"bearer","scope":""}"#)
            ])
            #expect(try await client.exchangeCode(Self.exchange) == "gho_abc")
            let request = try #require(sent.withLockedValue { $0 }.first)
            #expect(request.headers.contentType == .urlEncodedForm)
            let form = try URLEncodedFormDecoder().decode([String: String].self, from: request.body ?? "")
            #expect(
                form == [
                    "client_id": "Iv1.client", "client_secret": "client-secret", "code": "code123",
                    "code_verifier": "verifier456", "redirect_uri": "https://courses.example.edu/github/callback",
                ])
        }
    }

    /// The token endpoint answers JSON only when the request asks for it, and
    /// GitHub refuses a request with no user agent.
    @Test func theCodeExchangeAsksForJSONAndNamesChickadee() async throws {
        try await withApp(app) { _ throws in
            let (client, sent, _) = scripted([Self.tokenURL: .json(#"{"access_token":"gho_abc"}"#)])
            _ = try await client.exchangeCode(Self.exchange)
            let request = try #require(sent.withLockedValue { $0 }.first)
            #expect(request.headers.first(name: .accept) == "application/json")
            #expect(request.headers.first(name: .userAgent) == GitHubTransport.userAgent)
        }
    }

    /// A token in an answer that is not 200 is not used.
    @Test func aTokenInAFailedAnswerIsNotUsed() async throws {
        try await withApp(app) { _ throws in
            let (client, _, _) = scripted([
                Self.tokenURL: .json(#"{"access_token":"gho_abc"}"#, status: .badRequest)
            ])
            await #expect(throws: GitHubLinkError.exchangeFailed) { _ = try await client.exchangeCode(Self.exchange) }
        }
    }

    /// GitHub answers a bad code with 200 and an `error` field.
    @Test(arguments: [
        #"{"error":"bad_verification_code","error_description":"The code passed is incorrect or expired."}"#,
        #"{"access_token":""}"#,
    ])
    func aRefusedExchangeFails(body: String) async throws {
        try await withApp(app) { _ throws in
            let (client, _, _) = scripted([Self.tokenURL: .json(body)])
            await #expect(throws: GitHubLinkError.exchangeFailed) { _ = try await client.exchangeCode(Self.exchange) }
        }
    }

    @Test func fetchUserKeepsTheIDAndLoginOnly() async throws {
        try await withApp(app) { _ throws in
            let url = "GET \(Self.api)/user"
            let (client, sent, script) = scripted([url: .json(GitHubPayloadFixtures.user)])
            #expect(try await client.fetchUser("gho_abc") == GitHubUser(id: 9_001, login: "octocat"))
            #expect(sent.withLockedValue { $0 }.first?.headers.bearerAuthorization?.token == "gho_abc")
            script.withLockedValue { $0[url] = .init(status: .unauthorized) }
            await #expect(throws: GitHubLinkError.exchangeFailed) { _ = try await client.fetchUser("gho_abc") }
        }
    }

    /// The revoke names the token in the body, authenticates as the App's
    /// OAuth client, and accepts 204 or 200.
    @Test func theRevokeSendsTheTokenUnderBasicAuthorization() async throws {
        try await withApp(app) { _ throws in
            let url = "DELETE \(Self.api)/applications/Iv1.client/token"
            let (client, sent, script) = scripted([url: .init(status: .noContent)])
            try await client.revokeToken("gho_abc", "Iv1.client", "client-secret")
            let request = try #require(sent.withLockedValue { $0 }.first)
            #expect(request.body == #"{"access_token":"gho_abc"}"#)
            #expect(request.headers.basicAuthorization?.username == "Iv1.client")
            #expect(request.headers.basicAuthorization?.password == "client-secret")
            #expect(request.headers.bearerAuthorization == nil)

            script.withLockedValue { $0[url] = .init(status: .ok) }
            try await client.revokeToken("gho_abc", "Iv1.client", "client-secret")
            script.withLockedValue { $0[url] = .init(status: .notFound) }
            await #expect(throws: (any Error).self) {
                try await client.revokeToken("gho_abc", "Iv1.client", "client-secret")
            }
        }
    }

    /// A refused revoke names GitHub's status, in the error and in the log
    /// text.
    @Test func aRefusedRevokeNamesTheStatus() async throws {
        try await withApp(app) { _ throws in
            let url = "DELETE \(Self.api)/applications/Iv1.client/token"
            let (client, _, _) = scripted([url: .init(status: .notFound)])
            await #expect(throws: GitHubTokenRevokeRefused(status: 404)) {
                try await client.revokeToken("gho_abc", "Iv1.client", "client-secret")
            }
            #expect(GitHubTokenRevokeRefused(status: 404).description.contains("(HTTP 404)"))
        }
    }

    /// One call of the revoke closure: the token and the App's OAuth client
    /// credentials.
    private struct RevokeCall: Equatable {
        let token: String
        let clientID: String
        let clientSecret: String
    }

    private struct BodyFailed: Error {}

    private func recordingClient(
        revokeFails: Bool
    ) -> (GitHubOAuthClient, NIOLockedValueBox<[RevokeCall]>) {
        let calls = NIOLockedValueBox<[RevokeCall]>([])
        let client = GitHubOAuthClient(
            exchangeCode: { _ in "unused" },
            fetchUser: { _ in GitHubUser(id: 1, login: "unused") },
            revokeToken: { token, clientID, clientSecret in
                calls.withLockedValue {
                    $0.append(RevokeCall(token: token, clientID: clientID, clientSecret: clientSecret))
                }
                if revokeFails { throw GitHubTokenRevokeRefused(status: 500) }
            })
        return (client, calls)
    }

    /// The token is revoked with the App's credentials whether the body
    /// succeeds or throws, and the body's outcome is handed back as it was.
    @Test func withRevokedUserTokenRevokesAfterEveryOutcome() async throws {
        try await withApp(app) { app throws in
            let (client, calls) = recordingClient(revokeFails: false)
            let success = await client.withRevokedUserToken(
                "gho_ok", clientID: "Iv1.client", clientSecret: "client-secret", logger: app.logger
            ) { token in "read with \(token)" }
            #expect(try success.get() == "read with gho_ok")

            let failure = await client.withRevokedUserToken(
                "gho_bad", clientID: "Iv1.client", clientSecret: "client-secret", logger: app.logger
            ) { _ -> String in throw BodyFailed() }
            #expect(throws: BodyFailed.self) { _ = try failure.get() }

            #expect(
                calls.withLockedValue { $0 } == [
                    RevokeCall(token: "gho_ok", clientID: "Iv1.client", clientSecret: "client-secret"),
                    RevokeCall(token: "gho_bad", clientID: "Iv1.client", clientSecret: "client-secret"),
                ])
        }
    }

    /// Revocation is best effort: a refused revoke does not change the
    /// body's outcome.
    @Test func aFailedRevokeKeepsTheBodysOutcome() async throws {
        try await withApp(app) { app throws in
            let (client, calls) = recordingClient(revokeFails: true)
            let outcome = await client.withRevokedUserToken(
                "gho_ok", clientID: "Iv1.client", clientSecret: "client-secret", logger: app.logger
            ) { _ in 42 }
            #expect(try outcome.get() == 42)
            #expect(calls.withLockedValue { $0 }.count == 1)
        }
    }

    @Test func userInstallationsMapsEachAccount() async throws {
        try await withApp(app) { _ throws in
            let (client, _, _) = scripted([
                "GET \(Self.api)/user/installations?per_page=100": .json(
                    """
                    {"total_count":2,"installations":[
                     {"id":55,"app_id":42,"target_type":"Organization",
                      "account":{"login":"cs101-org","id":7000,"type":"Organization","site_admin":false}},
                     {"id":5,"app_id":42,"target_type":"User",
                      "account":{"login":"octocat","id":9001,"type":"User","site_admin":false}}]}
                    """)
            ])
            #expect(
                try await client.userInstallations("gho_abc") == [
                    GitHubUserInstallation(
                        installationID: 55, accountID: 7_000, accountLogin: "cs101-org", accountType: "Organization"),
                    GitHubUserInstallation(
                        installationID: 5, accountID: 9_001, accountLogin: "octocat", accountType: "User"),
                ])
        }
    }

    /// A list in an answer that is not 200 is not used.
    @Test func userInstallationsRefusesAFailedAnswer() async throws {
        try await withApp(app) { _ throws in
            let (client, _, _) = scripted([
                "GET \(Self.api)/user/installations?per_page=100": .json(
                    #"{"total_count":0,"installations":[]}"#, status: .unauthorized)
            ])
            await #expect(throws: GitHubLinkError.exchangeFailed) { _ = try await client.userInstallations("gho_abc") }
        }
    }

    /// Only an active membership has a role. Not a member (404) and not
    /// allowed to see (403) are both nil; any other failure throws.
    @Test func organizationRoleIsTheActiveRoleOrNil() async throws {
        try await withApp(app) { _ throws in
            let url = "GET \(Self.api)/user/memberships/orgs/cs101-org"
            let (client, _, script) = scripted([
                url: .json(#"{"state":"active","role":"admin","organization":{"login":"cs101-org","id":7000}}"#)
            ])
            #expect(try await client.organizationRole("gho_abc", "cs101-org") == "admin")
            script.withLockedValue { $0[url] = .json(#"{"state":"pending","role":"admin"}"#) }
            #expect(try await client.organizationRole("gho_abc", "cs101-org") == nil)
            for status in [HTTPResponseStatus.notFound, .forbidden] {
                script.withLockedValue { $0[url] = .init(status: status) }
                #expect(try await client.organizationRole("gho_abc", "cs101-org") == nil)
            }
            script.withLockedValue { $0[url] = .init(status: .badGateway) }
            await #expect(throws: GitHubLinkError.exchangeFailed) {
                _ = try await client.organizationRole("gho_abc", "cs101-org")
            }
        }
    }
}
