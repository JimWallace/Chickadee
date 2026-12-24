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

    /// The page shows each sentence as it is, so each failure keeps its own.
    @Test(arguments: [
        (GitHubCourseBindError.unavailable, "Course repositories are not available on this server."),
        (.invalidOrganization, "Type the organization's GitHub login, for example uwaterloo-cs."),
        (.stateMismatch, "The GitHub response did not match this session. Bind the organization again."),
        (.cancelled, "GitHub did not confirm the organization. Bind it again when you are ready."),
        (.exchangeFailed, "GitHub did not confirm your account. Bind the organization again."),
        (.notInstalled, "The GitHub App is not installed on that organization. Install it, then bind again."),
        (.notOwner, "Only an owner of the organization can bind it to a course."),
        (.githubFailed, "GitHub did not respond. Try again later."),
        (
            .unknownTemplate,
            "That template is not available. Mark the repository as a template on GitHub, or give the App access to it."
        ),
        (
            .templateInUse,
            "Students have made repositories from this template. It cannot be cleared or changed while they exist."
        ),
        (
            .organizationInUse,
            "This course has repositories or templates in another organization. Bind that organization again."
        ),
    ])
    func eachFailureShowsItsSentence(_ error: GitHubCourseBindError, _ sentence: String) {
        #expect(error.message == sentence)
    }

    @Test func theOrganizationRefusalGivesAnExampleLogin() {
        #expect(GitHubCourseBindError.invalidOrganization.message.contains("for example uwaterloo-cs"))
    }
}
