// Tests/APITests/LTI/LTIIdentityResolverTests.swift
//
// Who a launch signs in as (docs/lti-1-3.md "Identity"). The refusals are
// the security boundary: a launch must never claim an admin or MCP account,
// and never attach a second subject from one platform to one account.

import Core
import Fluent
import Foundation
import Testing
import VaporTesting

@testable import APIServer

/// A validated launch from `LTITestPlatform`, with the `username` custom
/// parameter when `username` is not nil.
private func validatedLaunch(subject: String = "subject-1", username: String? = nil) throws -> LTIValidatedLaunch {
    let claims = LTITestPlatform.claims(
        nonce: "n", subject: subject, custom: username.map { ["username": .string($0)] } ?? [:])
    let registration = LTIPlatformRegistration(
        issuer: LTITestPlatform.issuer, clientID: LTITestPlatform.clientID,
        deploymentIDs: [LTITestPlatform.deploymentID])
    return try LTILaunchValidator.validate(claims, against: registration, now: Date())
}

@Suite(.serialized) final class LTIIdentityResolverTests {
    let app: Application

    init() async throws {
        app = try await makeTestApp(prefix: "chickadee-lti-identity")
    }

    private func makePlatform(
        trustUsername: Bool?, issuer: String = "https://lms.example.edu"
    ) async throws -> APILTIPlatform {
        let platform = APILTIPlatform(
            issuer: issuer, clientID: "client", deploymentIDs: ["d"],
            authLoginURL: "https://lms.example.edu/auth", accessTokenURL: "https://lms.example.edu/token",
            jwksURL: "https://lms.example.edu/jwks", displayName: "LMS")
        platform.trustUsername = trustUsername
        try await platform.save(on: app.db)
        return platform
    }

    private func launch(subject: String = "subject-1", username: String? = nil) throws -> LTIValidatedLaunch {
        try validatedLaunch(subject: subject, username: username)
    }

    private func resolve(
        _ launch: LTIValidatedLaunch, _ platform: APILTIPlatform, authMode: AuthMode = .local
    ) async throws -> LTIIdentityResolver.Resolution {
        try await LTIIdentityResolver.resolve(launch: launch, platform: platform, authMode: authMode, on: app.db)
    }

    @Test func untrustedPlatformGivesEachSubjectAnOpaqueAccount() async throws {
        try await withApp(app) { _ in
            let platform = try await makePlatform(trustUsername: false)
            try await makeTestUser(on: app, username: "alovelace", role: "user")
            let first = try await resolve(try launch(username: "alovelace"), platform)
            #expect(first.created)
            #expect(first.user.username.hasPrefix("lti-"))
            #expect(first.user.username != "alovelace")
            let again = try await resolve(try launch(username: "alovelace"), platform)
            #expect(!again.created)
            #expect(again.user.id == first.user.id)
        }
    }

    @Test func trustedPlatformLinksToTheExistingAccount() async throws {
        try await withApp(app) { _ in
            let platform = try await makePlatform(trustUsername: true)
            // An SSO account: no local password (#2899 refuses to link one with).
            let existing = try await makeTestUser(on: app, username: "alovelace", role: "user", passwordHash: "")
            let resolution = try await resolve(try launch(username: " ALovelace "), platform)
            #expect(!resolution.created)
            #expect(resolution.user.id == existing.id)
        }
    }

    @Test(arguments: [(AuthMode.sso, "duo-oidc"), (AuthMode.local, "lti")])
    func trustedPlatformCreatesAnAccountDUOCanAdopt(mode: AuthMode, provider: String) async throws {
        try await withApp(app) { _ in
            let platform = try await makePlatform(trustUsername: true)
            let resolution = try await resolve(try launch(username: "bbabbage"), platform, authMode: mode)
            #expect(resolution.created)
            #expect(resolution.user.username == "bbabbage")
            #expect(resolution.user.authProvider == provider)
            #expect(resolution.user.externalSubject == nil)
        }
    }

    @Test(arguments: ["admin", "mcp"])
    func trustedPlatformNeverClaimsAPrivilegedAccount(role: String) async throws {
        try await withApp(app) { _ in
            let platform = try await makePlatform(trustUsername: true)
            try await makeTestUser(on: app, username: "root", role: role)
            await #expect(throws: LTIIdentityResolver.Failure.linkRefused(username: "root")) {
                try await self.resolve(try self.launch(username: "root"), platform)
            }
        }
    }

    @Test func trustedPlatformNeverGivesOneAccountTwoSubjects() async throws {
        try await withApp(app) { _ in
            let platform = try await makePlatform(trustUsername: true)
            try await makeTestUser(on: app, username: "alovelace", role: "user", passwordHash: "")
            _ = try await resolve(try launch(subject: "subject-1", username: "alovelace"), platform)
            await #expect(throws: LTIIdentityResolver.Failure.linkRefused(username: "alovelace")) {
                try await self.resolve(try self.launch(subject: "subject-2", username: "alovelace"), platform)
            }
        }
    }

    @Test(arguments: ["", "  ", "$User.username"])
    func unsubstitutedOrBlankUsernameFallsBackToAnOpaqueAccount(username: String) async throws {
        try await withApp(app) { _ in
            let platform = try await makePlatform(trustUsername: true)
            let resolution = try await resolve(try launch(username: username), platform)
            #expect(resolution.user.username.hasPrefix("lti-"))
        }
    }

    /// An opaque account whose link row is gone (for example, removed by hand)
    /// is the same person: the launch signs in to it and links it again,
    /// rather than making a second account.
    @Test func anOpaqueAccountWithoutItsLinkIsReusedAndLinkedAgain() async throws {
        try await withApp(app) { _ in
            let platform = try await makePlatform(trustUsername: false)
            let first = try await resolve(try launch(subject: "subject-9"), platform)
            #expect(first.created)
            try await APILTIIdentity.query(on: app.db).filter(\.$subject == "subject-9").delete()

            let again = try await resolve(try launch(subject: "subject-9"), platform)
            #expect(!again.created)
            #expect(again.user.id == first.user.id)
            let link = try #require(
                try await APILTIIdentity.query(on: app.db).filter(\.$subject == "subject-9").first())
            #expect(link.userID == first.user.id)
            let accounts = try await APIUser.query(on: app.db).filter(\.$username == first.user.username).count()
            #expect(accounts == 1)
        }
    }

    @Test func twoConcurrentFirstLaunchesOfOneSubjectShareOneAccount() async throws {
        try await withApp(app) { app in
            let platform = try await makePlatform(trustUsername: false)
            let validated = try launch(subject: "raced-subject")
            let db = app.db
            async let first = LTIIdentityResolver.resolve(
                launch: validated, platform: platform, authMode: .local, on: db)
            async let second = LTIIdentityResolver.resolve(
                launch: validated, platform: platform, authMode: .local, on: db)
            let (a, b) = try await (first, second)
            #expect(a.user.id == b.user.id)
            let links = try await APILTIIdentity.query(on: app.db).filter(\.$subject == "raced-subject").count()
            #expect(links == 1)
        }
    }

    /// A platform made before the trust setting existed has no value. That
    /// is not trust: the launch gets its own opaque account.
    @Test func aPlatformWithNoTrustSettingIsNotTrusted() async throws {
        try await withApp(app) { _ in
            let platform = try await makePlatform(trustUsername: nil)
            let existing = try await makeTestUser(on: app, username: "alovelace", role: "user", passwordHash: "")
            let resolution = try await resolve(try launch(username: "alovelace"), platform)
            #expect(resolution.created)
            #expect(resolution.user.id != existing.id)
            #expect(resolution.user.username.hasPrefix("lti-"))
        }
    }

    /// An account that holds the opaque name but is not an LTI account (here a
    /// local registration) is not the subject's account. The name is taken,
    /// so the launch fails: it never signs in to that account and never links
    /// it.
    @Test func aLaunchNeverClaimsANonLTIAccountWithItsOpaqueName() async throws {
        try await withApp(app) { _ in
            let platform = try await makePlatform(trustUsername: false)
            let opaque = LTIIdentityResolver.opaqueUsername(platformID: try platform.requireID(), subject: "subject-1")
            let squatter = try await makeTestUser(on: app, username: opaque, role: "user")
            await #expect(throws: (any Error).self) {
                _ = try await self.resolve(try self.launch(subject: "subject-1"), platform)
            }
            let links = try await APILTIIdentity.query(on: app.db)
                .filter(\.$userID == squatter.requireID())
                .count()
            #expect(links == 0)
        }
    }

    /// The one-subject rule is per platform. An account linked on one
    /// platform links to a trusted launch from a second platform too.
    @Test func trustedPlatformsEachLinkTheSameAccount() async throws {
        try await withApp(app) { _ in
            let first = try await makePlatform(trustUsername: true)
            let second = try await makePlatform(trustUsername: true, issuer: "https://second.example.edu")
            let existing = try await makeTestUser(on: app, username: "alovelace", role: "user", passwordHash: "")
            let onFirst = try await resolve(try launch(subject: "subject-1", username: "alovelace"), first)
            let onSecond = try await resolve(try launch(subject: "subject-1", username: "alovelace"), second)
            #expect(onFirst.user.id == existing.id)
            #expect(onSecond.user.id == existing.id)
            #expect(!onSecond.created)
        }
    }

    /// A created account is an ordinary user with no password, and it takes
    /// its email and name from the launch.
    @Test(arguments: [true, false])
    func aCreatedAccountTakesTheLaunchProfileAndHasNoPassword(trusted: Bool) async throws {
        try await withApp(app) { _ in
            let platform = try await makePlatform(trustUsername: trusted)
            let resolution = try await resolve(try launch(username: "bbabbage"), platform)
            #expect(resolution.created)
            #expect(resolution.user.role == UserRole.user.rawValue)
            #expect(resolution.user.passwordHash.isEmpty)
            #expect(resolution.user.email == "ada@example.edu")
            #expect(resolution.user.displayName == "Ada Lovelace")
        }
    }
}

/// Pure: no app. A class suite whose test never enters `withApp` leaks an
/// application that was never shut down, which Vapor traps on.
@Suite struct LTIOpaqueUsernameTests {
    @Test func opaqueUsernameIsStableAndDiffersPerSubject() {
        let platformID = UUID()
        let a = LTIIdentityResolver.opaqueUsername(platformID: platformID, subject: "a")
        #expect(a == LTIIdentityResolver.opaqueUsername(platformID: platformID, subject: "a"))
        #expect(a != LTIIdentityResolver.opaqueUsername(platformID: platformID, subject: "b"))
        #expect(a != LTIIdentityResolver.opaqueUsername(platformID: UUID(), subject: "a"))
        #expect(a.count == "lti-".count + 16)
    }

    /// The name is a fixed function of the platform and the subject, so an
    /// account made by one release is found by the next. A changed separator
    /// or a dropped leading zero changes it.
    @Test func opaqueUsernameHasAFixedValue() throws {
        let platformID = try #require(UUID(uuidString: "ABCDEF01-2345-6789-ABCD-EF0123456789"))
        #expect(
            LTIIdentityResolver.opaqueUsername(platformID: platformID, subject: "s4") == "lti-e55d06567f5089aa")
    }

    @Test(arguments: ["\talovelace\n", "\nALovelace\r\n"])
    func trustedUsernameTrimsAllWhitespaceAndLowercases(raw: String) throws {
        #expect(LTIIdentityResolver.trustedUsername(try validatedLaunch(username: raw)) == "alovelace")
    }
}
