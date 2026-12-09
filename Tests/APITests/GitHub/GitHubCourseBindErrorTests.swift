// Tests/APITests/GitHub/GitHubCourseBindErrorTests.swift
//
// The sentences that the course GitHub page shows when binding an
// organization fails. The bind flow redirects with the failure's raw value in
// the `error` query item, and the page reads it back, so the raw value is part
// of the contract. A value that names no failure shows nothing.

import Testing

@testable import APIServer

@Suite struct GitHubCourseBindErrorTests {

    static let allCases: [GitHubCourseBindError] = [
        .unavailable, .invalidOrganization, .stateMismatch, .cancelled, .exchangeFailed, .notInstalled,
        .notOwner, .githubFailed, .unknownTemplate, .templateInUse, .organizationInUse,
    ]

    @Test(arguments: allCases)
    func theRawValueComesBackFromTheQuery(_ error: GitHubCourseBindError) {
        #expect(GitHubCourseBindError(rawValue: error.rawValue) == error)
    }

    @Test func anUnknownQueryValueNamesNoFailure() {
        #expect(GitHubCourseBindError(rawValue: "<script>") == nil)
        #expect(GitHubCourseBindError(rawValue: "Unavailable") == nil, "the raw value is case-sensitive")
    }

    @Test func everyFailureHasItsOwnSentence() {
        let messages = Self.allCases.map(\.message)
        #expect(Set(messages).count == messages.count, "two failures share one sentence")
        for message in messages {
            #expect(message.hasSuffix("."), "\(message) does not end as a sentence")
            #expect(!message.contains("!"))
        }
    }

    /// A failure in the OAuth round trip is fixed by binding again, so each
    /// of those sentences says so.
    @Test func theRoundTripFailuresTellTheInstructorToBindAgain() {
        let bindAgain = Self.allCases.filter { $0.message.contains("Bind") || $0.message.contains("bind again") }
        #expect(bindAgain == [.stateMismatch, .cancelled, .exchangeFailed, .notInstalled, .organizationInUse])
    }

    @Test func theOrganizationRefusalGivesAnExampleLogin() {
        #expect(GitHubCourseBindError.invalidOrganization.message.contains("for example uwaterloo-cs"))
    }
}
