// Tests/APITests/GitHub/GitHubAppJWTTests.swift
//
// The App JWT (docs/github-submissions.md slice 3): signed RS256 with the
// PKCS#1 key GitHub issues, `iss` set to the App ID, and a lifetime inside
// GitHub's ten-minute maximum.

import CryptoExtras
import Foundation
import JWT
import Testing

@testable import APIServer

@Suite struct GitHubAppJWTTests {
    @Test func signsWithAPKCS1KeyAndVerifiesWithItsPublicHalf() async throws {
        let key = try _RSA.Signing.PrivateKey(keySize: .bits2048)
        #expect(key.pemRepresentation.contains("BEGIN RSA PRIVATE KEY"))
        let now = Date()
        let token = try await GitHubAppJWT.sign(appID: 42, privateKeyPEM: key.pemRepresentation, now: now)

        let publicKey = try Insecure.RSA.PublicKey(pem: key.publicKey.pemRepresentation)
        let keys = await JWTKeyCollection().add(rsa: publicKey, digestAlgorithm: .sha256)
        let payload = try await keys.verify(token, as: GitHubAppJWT.self)
        #expect(payload.iss.value == "42")
        #expect(payload.iat.value <= now)
        #expect(payload.exp.value.timeIntervalSince(payload.iat.value) <= 600)
    }

    @Test func headerNamesRS256() async throws {
        let key = try _RSA.Signing.PrivateKey(keySize: .bits2048)
        let token = try await GitHubAppJWT.sign(appID: 7, privateKeyPEM: key.pemRepresentation)
        let header = try #require(token.split(separator: ".").first)
        var base64 = header.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        let json = try #require(Data(base64Encoded: base64))
        let decoded = try JSONDecoder().decode([String: String].self, from: json)
        #expect(decoded["alg"] == "RS256")
    }

    /// `iat` is back-dated by the clock skew and `exp` is `lifetime` after
    /// `now`, not after `iat`. The test above allows any `iat` up to `now` and
    /// any lifetime up to ten minutes, so an `iat` that was not back-dated, or
    /// an `exp` counted from the back-dated `iat`, passed it. GitHub refuses a
    /// token whose `iat` is ahead of its own clock, so the back-dating matters.
    @Test func claimsAreBackDatedByTheClockSkewAndExpireOneLifetimeAfterNow() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let payload = GitHubAppJWT(appID: 42, now: now)
        #expect(payload.iss.value == "42")
        #expect(payload.iat.value == Date(timeIntervalSince1970: 1_800_000_000 - 60))
        #expect(payload.exp.value == Date(timeIntervalSince1970: 1_800_000_000 + 540))
    }

    /// `verify` checks the expiry. When it returned without the check, a token
    /// that expired an hour ago still verified, and no test saw it.
    @Test func verifyRefusesAnExpiredToken() async throws {
        let key = try _RSA.Signing.PrivateKey(keySize: .bits2048)
        let token = try await GitHubAppJWT.sign(
            appID: 42, privateKeyPEM: key.pemRepresentation, now: Date().addingTimeInterval(-3600))

        let publicKey = try Insecure.RSA.PublicKey(pem: key.publicKey.pemRepresentation)
        let keys = await JWTKeyCollection().add(rsa: publicKey, digestAlgorithm: .sha256)
        let error = await #expect(throws: JWTError.self) {
            _ = try await keys.verify(token, as: GitHubAppJWT.self)
        }
        // The signature is good, so the refusal must be the expiry claim.
        #expect(error?.errorType == .claimVerificationFailure)
    }

    @Test func refusesAKeyThatIsNotAPEM() async {
        await #expect(throws: (any Error).self) {
            _ = try await GitHubAppJWT.sign(appID: 1, privateKeyPEM: "pem")
        }
    }
}
