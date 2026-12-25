// Tests/APITests/LTI/LTIServiceClientTests.swift
//
// The AGS client against a stand-in LMS (docs/lti-1-3.md "Grades through
// AGS"): the token request and its signed assertion, token caching, line-item
// lookup and creation, score posting, and the URL and body rules.

import Core
import Foundation
import JWT
import Testing
import Vapor

@testable import APIServer

@Suite struct LTIServiceClientTests {
    static let platform = LTIServiceClient.Platform(
        id: UUID(), clientID: "chickadee-client", accessTokenURL: LTITestGradeService.tokenURL)

    private static func toolKey() async throws -> (LTIToolKeyAuthority, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chickadee-lti-ags-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let keys = try await LTIToolKeyAuthority.loadOrGenerate(path: directory.appendingPathComponent("key").path)
        return (keys, directory)
    }

    // MARK: - Line items

    @Test func createsTheLineItemWhenTheLMSHasNone() async throws {
        let (keys, directory) = try await Self.toolKey()
        defer { try? FileManager.default.removeItem(at: directory) }
        let lms = LTITestGradeService()

        let url = try await lms.client.lineItemURL(
            resourceID: "abc123", label: "Lab 1", scoreMaximum: 10,
            lineItemsURL: LTITestGradeService.lineItemsURL, platform: Self.platform, keys: keys)

        #expect(url == LTITestGradeService.createdLineItemURL)
        let requests = await lms.requests
        #expect(requests.map(\.method) == [.POST, .GET, .POST])
        #expect(requests[1].url.contains("resource_id=abc123"))
        #expect(requests[1].authorization == "Bearer token-1")
        #expect(requests[2].contentType == LTIServiceClient.lineItemType)
        let created = try JSONDecoder().decode([String: JSONValue].self, from: Data(requests[2].body.utf8))
        #expect(created["resourceId"] == .string("abc123"))
        #expect(created["label"] == .string("Lab 1"))
        #expect(requests[2].body.contains(#""scoreMaximum":10"#))
    }

    @Test func reusesTheLineItemTheLMSAlreadyHas() async throws {
        let (keys, directory) = try await Self.toolKey()
        defer { try? FileManager.default.removeItem(at: directory) }
        let lms = LTITestGradeService()
        await lms.addExistingLineItem(resourceID: "other", url: "https://lms.example.edu/items/1")
        await lms.addExistingLineItem(resourceID: "abc123", url: "https://lms.example.edu/items/2")

        let url = try await lms.client.lineItemURL(
            resourceID: "abc123", label: "Lab 1", scoreMaximum: 10,
            lineItemsURL: LTITestGradeService.lineItemsURL, platform: Self.platform, keys: keys)

        #expect(url == "https://lms.example.edu/items/2")
        #expect(await lms.requests.map(\.method) == [.POST, .GET])
    }

    // MARK: - Tokens

    @Test func theTokenRequestCarriesAnAssertionSignedByTheToolKey() async throws {
        let (keys, directory) = try await Self.toolKey()
        defer { try? FileManager.default.removeItem(at: directory) }
        let lms = LTITestGradeService()

        try await lms.client.postScore(
            .graded(userID: "subject-1", points: 7, maximum: 10, at: Date()),
            lineItemURL: LTITestGradeService.createdLineItemURL, platform: Self.platform, keys: keys)

        let tokenRequest = try #require(await lms.requests.first)
        #expect(tokenRequest.url == LTITestGradeService.tokenURL)
        #expect(tokenRequest.contentType == "application/x-www-form-urlencoded")
        var form: [String: String] = [:]
        for pair in tokenRequest.body.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            form[parts[0]] = parts[1].removingPercentEncoding
        }
        #expect(form["grant_type"] == "client_credentials")
        #expect(form["client_assertion_type"] == "urn:ietf:params:oauth:client-assertion-type:jwt-bearer")
        #expect(form["scope"] == LTIServiceClient.agsScopes.joined(separator: " "))
        let assertion = try await LTITestPlatform.verifyAsPlatform(
            try #require(form["client_assertion"]), signedBy: keys, as: LTIClientAssertion.self)
        #expect(assertion.iss.value == "chickadee-client")
        #expect(assertion.sub.value == "chickadee-client")
        #expect(assertion.aud.value == [LTITestGradeService.tokenURL])
    }

    /// Brightspace refuses an assertion whose audience is its token URL; it
    /// expects its separate "OAuth2 Audience" value.
    @Test func theAssertionUsesThePlatformTokenAudienceWhenOneIsSet() async throws {
        let (keys, directory) = try await Self.toolKey()
        defer { try? FileManager.default.removeItem(at: directory) }
        let lms = LTITestGradeService()
        let platform = LTIServiceClient.Platform(
            id: UUID(), clientID: "chickadee-client", accessTokenURL: LTITestGradeService.tokenURL,
            tokenAudience: "https://api.brightspace.com/auth/token")

        try await lms.client.postScore(
            .graded(userID: "subject-1", points: 7, maximum: 10, at: Date()),
            lineItemURL: LTITestGradeService.createdLineItemURL, platform: platform, keys: keys)

        let tokenRequest = try #require(await lms.requests.first)
        #expect(tokenRequest.url == LTITestGradeService.tokenURL)
        var form: [String: String] = [:]
        for pair in tokenRequest.body.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            form[parts[0]] = parts[1].removingPercentEncoding
        }
        let assertion = try await LTITestPlatform.verifyAsPlatform(
            try #require(form["client_assertion"]), signedBy: keys, as: LTIClientAssertion.self)
        #expect(assertion.aud.value == ["https://api.brightspace.com/auth/token"])
    }

    /// The assertion is issued at the time it is given and is valid for
    /// five minutes from that time, not from the clock.
    @Test func theAssertionIsValidForFiveMinutesFromItsIssueTime() {
        let issuedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let assertion = LTIClientAssertion(
            clientID: "chickadee-client", audience: LTITestGradeService.tokenURL, issuedAt: issuedAt)
        #expect(assertion.iat.value == issuedAt)
        #expect(assertion.exp.value == issuedAt.addingTimeInterval(300))
    }

    /// Each assertion carries its own `jti`, so the platform can refuse a
    /// replayed one.
    @Test func eachAssertionHasItsOwnID() {
        let first = LTIClientAssertion(clientID: "chickadee-client", audience: "aud", issuedAt: Date())
        let second = LTIClientAssertion(clientID: "chickadee-client", audience: "aud", issuedAt: Date())
        #expect(first.jti.value != second.jti.value)
        #expect(UUID(uuidString: first.jti.value) != nil)
    }

    @Test func anExpiredAssertionDoesNotVerify() async throws {
        let (keys, directory) = try await Self.toolKey()
        defer { try? FileManager.default.removeItem(at: directory) }
        let expired = try await keys.sign(
            LTIClientAssertion(
                clientID: "chickadee-client", audience: LTITestGradeService.tokenURL,
                issuedAt: Date().addingTimeInterval(-600)))
        await #expect(throws: (any Error).self) {
            try await LTITestPlatform.verifyAsPlatform(expired, signedBy: keys, as: LTIClientAssertion.self)
        }
    }

    @Test func theServicePlatformCarriesTheStoredTokenAudience() throws {
        let stored = APILTIPlatform(
            issuer: "https://lms.example.edu", clientID: "chickadee-client", deploymentIDs: ["d"],
            authLoginURL: "https://lms.example.edu/auth", accessTokenURL: LTITestGradeService.tokenURL,
            jwksURL: "https://lms.example.edu/jwks", displayName: "LMS")
        let id = UUID()
        #expect(LTIServiceClient.Platform(id: id, registration: stored).tokenAudience == nil)
        stored.tokenAudience = "https://api.brightspace.com/auth/token"
        let target = LTIServiceClient.Platform(id: id, registration: stored)
        #expect(target.id == id)
        #expect(target.clientID == "chickadee-client")
        #expect(target.accessTokenURL == LTITestGradeService.tokenURL)
        #expect(target.tokenAudience == "https://api.brightspace.com/auth/token")
    }

    @Test func aTokenIsFetchedOnceAndReused() async throws {
        let (keys, directory) = try await Self.toolKey()
        defer { try? FileManager.default.removeItem(at: directory) }
        let lms = LTITestGradeService()
        let client = await lms.client
        let score = LTIScore.graded(userID: "subject-1", points: 7, maximum: 10, at: Date())

        for _ in 0..<3 {
            try await client.postScore(
                score, lineItemURL: LTITestGradeService.createdLineItemURL, platform: Self.platform, keys: keys)
        }

        let tokenRequests = await lms.requests.filter { $0.url == LTITestGradeService.tokenURL }
        #expect(tokenRequests.count == 1)
    }

    @Test func anUnauthorizedAnswerDropsTheCachedToken() async throws {
        let (keys, directory) = try await Self.toolKey()
        defer { try? FileManager.default.removeItem(at: directory) }
        let lms = LTITestGradeService()
        let client = await lms.client
        let score = LTIScore.graded(userID: "subject-1", points: 7, maximum: 10, at: Date())

        await lms.refuseNextScore(with: .unauthorized)
        await #expect(throws: LTIServiceError.rejected(.postScore, status: 401)) {
            try await client.postScore(
                score, lineItemURL: LTITestGradeService.createdLineItemURL, platform: Self.platform, keys: keys)
        }
        try await client.postScore(
            score, lineItemURL: LTITestGradeService.createdLineItemURL, platform: Self.platform, keys: keys)

        let tokenRequests = await lms.requests.filter { $0.url == LTITestGradeService.tokenURL }
        #expect(tokenRequests.count == 2)
        #expect(await lms.requests.last?.authorization == "Bearer token-2")
    }

    // MARK: - Scores

    @Test func aScoreGoesToTheLineItemScoresEndpoint() async throws {
        let (keys, directory) = try await Self.toolKey()
        defer { try? FileManager.default.removeItem(at: directory) }
        let lms = LTITestGradeService()

        try await lms.client.postScore(
            .graded(userID: "subject-1", points: 7, maximum: 10, at: Date()),
            lineItemURL: LTITestGradeService.createdLineItemURL, platform: Self.platform, keys: keys)

        let scoreRequest = try #require(await lms.requests.last)
        #expect(scoreRequest.url == LTITestGradeService.createdLineItemURL + "/scores")
        #expect(scoreRequest.contentType == LTIServiceClient.scoreType)
        let score = try #require(await lms.scores.first)
        #expect(score.userId == "subject-1")
        #expect(score.scoreGiven == 7)
        #expect(score.scoreMaximum == 10)
        #expect(score.gradingProgress == "FullyGraded")
    }

    @Test func aDeletedLineItemIsReportedAsGone() async throws {
        let (keys, directory) = try await Self.toolKey()
        defer { try? FileManager.default.removeItem(at: directory) }
        let lms = LTITestGradeService()
        await lms.refuseNextScore(with: .notFound)

        await #expect(throws: LTIServiceError.lineItemGone) {
            try await lms.client.postScore(
                .graded(userID: "subject-1", points: 7, maximum: 10, at: Date()),
                lineItemURL: LTITestGradeService.createdLineItemURL, platform: Self.platform, keys: keys)
        }
    }

    // MARK: - Memberships

    @Test func membersAreReadAcrossEveryPage() async throws {
        let (keys, directory) = try await Self.toolKey()
        defer { try? FileManager.default.removeItem(at: directory) }
        let lms = LTITestGradeService()
        let subjects = (1...5).map { "subject-\($0)" }
        await lms.setMembers(subjects.map { LTIRosterTests.member($0) }, perPage: 2)

        let members = try await lms.client.members(
            membershipsURL: LTITestGradeService.membershipsURL, platform: Self.platform, keys: keys)

        #expect(members.map(\.userID) == subjects)
        let pages = await lms.requests.filter { $0.url.hasPrefix(LTITestGradeService.membershipsURL) }
        #expect(pages.count == 3)
    }

    @Test func gradeAndRosterCallsUseSeparateTokens() async throws {
        let (keys, directory) = try await Self.toolKey()
        defer { try? FileManager.default.removeItem(at: directory) }
        let lms = LTITestGradeService()
        let client = await lms.client

        _ = try await client.members(
            membershipsURL: LTITestGradeService.membershipsURL, platform: Self.platform, keys: keys)
        try await client.postScore(
            .graded(userID: "subject-1", points: 7, maximum: 10, at: Date()),
            lineItemURL: LTITestGradeService.createdLineItemURL, platform: Self.platform, keys: keys)

        let tokenBodies = await lms.requests.filter { $0.url == LTITestGradeService.tokenURL }.map(\.body)
        #expect(tokenBodies.count == 2)
        #expect(tokenBodies[0].contains("contextmembership.readonly"))
        #expect(tokenBodies[1].contains("lti-ags"))
    }

    // MARK: - Wire rules

    @Test func theScoresURLKeepsTheLineItemQuery() {
        #expect(
            LTIServiceClient.scoresURL(forLineItem: "https://lms.example.edu/items/2?type=x")
                == "https://lms.example.edu/items/2/scores?type=x")
        #expect(
            LTIServiceClient.scoresURL(forLineItem: "https://lms.example.edu/items/2/")
                == "https://lms.example.edu/items/2/scores")
    }

    @Test func theResourceFilterKeepsTheLineItemsQuery() {
        let url = LTIServiceClient.url("https://lms.example.edu/items?type=x", addingResourceID: "abc")
        #expect(url == "https://lms.example.edu/items?type=x&resource_id=abc")
    }

    @Test func aClearingScoreSendsNoGrade() throws {
        let data = try JSONEncoder().encode(LTIScore.cleared(userID: "subject-1", at: Date()))
        let fields = try JSONDecoder().decode([String: JSONValue].self, from: data)
        #expect(fields["scoreGiven"] == nil)
        #expect(fields["scoreMaximum"] == nil)
        #expect(fields["gradingProgress"] == .string("NotReady"))
        #expect(fields["activityProgress"] == .string("Initialized"))
    }

    /// 2023-11-14 22:13:20.250 UTC. The quarter second shows whether the
    /// fractional seconds are kept. The checks read only the date and the
    /// time, because the stamp has no time zone designator.
    static let scoreDate = Date(timeIntervalSince1970: 1_700_000_000.25)

    @Test func aGradedScoreIsCompleteAndCarriesItsOwnTime() {
        let score = LTIScore.graded(userID: "subject-1", points: 7, maximum: 10, at: Self.scoreDate)
        #expect(score.activityProgress == "Completed")
        #expect(score.gradingProgress == "FullyGraded")
        #expect(score.timestamp.hasPrefix("2023-11-14T22:13:20.250"))
    }

    @Test func aClearingScoreNamesTheStudentAndCarriesItsOwnTime() {
        let score = LTIScore.cleared(userID: "subject-1", at: Self.scoreDate)
        #expect(score.userId == "subject-1")
        #expect(score.timestamp.hasPrefix("2023-11-14T22:13:20.250"))
    }

    @Test func theLineItemsURLNeedsBothScopes() {
        let url = "https://lms.example.edu/items"
        let both = LTIAGSEndpoint(
            scope: [LTIAGSEndpoint.lineItemScope, LTIAGSEndpoint.scoreScope], lineItems: url, lineItem: nil)
        let scoreOnly = LTIAGSEndpoint(scope: [LTIAGSEndpoint.scoreScope], lineItems: url, lineItem: nil)
        #expect(both.usableLineItemsURL == url)
        #expect(scoreOnly.usableLineItemsURL == nil)
    }

    @Test func onlyRecoverableFailuresAreRetried() {
        #expect(LTIServiceError.rejected(.postScore, status: 503).isRetryable)
        #expect(LTIServiceError.rejected(.token, status: 429).isRetryable)
        #expect(LTIServiceError.lineItemGone.isRetryable)
        #expect(!LTIServiceError.rejected(.postScore, status: 400).isRetryable)
        #expect(!LTIServiceError.rejected(.token, status: 403).isRetryable)
        #expect(!LTIServiceError.unreadableResponse(.token).isRetryable)
    }
}
