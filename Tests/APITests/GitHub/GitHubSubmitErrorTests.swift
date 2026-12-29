// Tests/APITests/GitHub/GitHubSubmitErrorTests.swift
//
// The sentences that the GitHub submit page shows for each failure. The page
// reads the failure back from the `error` query item by its raw value, so the
// raw value is part of the contract too. A failure that the student cannot fix
// must point to the upload form, which always stays available.

import Testing

@testable import APIServer

@Suite struct GitHubSubmitErrorTests {

    static let allCases: [GitHubSubmitError] = [
        .unavailable, .notLinked, .linkedAccountGone, .notInstalled, .repositoryNotFound, .notOwner,
        .commitNotFound, .githubFailed, .tokenRejected, .tooLarge, .empty, .unreadable, .rateLimited,
        .repositoryNameTaken, .noCourseRepository, .notPrivate,
    ]

    @Test(arguments: allCases)
    func theRawValueComesBackFromTheQuery(_ error: GitHubSubmitError) {
        #expect(GitHubSubmitError(rawValue: error.rawValue) == error)
    }

    /// The page reads the failure back by this exact value, so a renamed
    /// value would make an old link name no failure.
    @Test func eachFailureKeepsItsQueryValue() {
        #expect(
            Self.allCases.map(\.rawValue) == [
                "unavailable", "notLinked", "linkedAccountGone", "notInstalled", "repositoryNotFound", "notOwner",
                "commitNotFound", "githubFailed", "tokenRejected", "tooLarge", "empty", "unreadable", "rateLimited",
                "repositoryNameTaken", "noCourseRepository", "notPrivate",
            ])
    }

    @Test func anUnknownQueryValueNamesNoFailure() {
        #expect(GitHubSubmitError(rawValue: "somethingElse") == nil)
        #expect(GitHubSubmitError(rawValue: "") == nil)
    }

    @Test func everyFailureHasItsOwnSentence() {
        let messages = Self.allCases.map(\.message)
        #expect(Set(messages).count == messages.count, "two failures share one sentence")
        for message in messages {
            #expect(message.hasSuffix("."), "\(message) does not end as a sentence")
            #expect(!message.contains("!"))
        }
    }

    /// A failure on the GitHub side, or in the server, leaves the student
    /// with the upload form. A failure the student fixes on GitHub or on the
    /// account page tells them what to do instead.
    @Test func onlyTheFailuresTheStudentCannotFixPointToTheUploadForm() {
        let pointing = Self.allCases.filter { $0.message.contains("use the upload form") }
        #expect(pointing == [.githubFailed, .tokenRejected, .tooLarge, .rateLimited])
        let capitalised = Self.allCases.filter { $0.message.contains("Use the upload form") }
        #expect(capitalised == [.unavailable, .unreadable])
    }

    /// The page shows each sentence as it is, so each failure keeps its own.
    @Test(arguments: [
        (GitHubSubmitError.unavailable, "GitHub submission is not available for this assignment. Use the upload form."),
        (.notLinked, "Link a GitHub account on your account page first."),
        (
            .linkedAccountGone,
            "Your linked GitHub account no longer exists. Link your account again on your account page."
        ),
        (.notInstalled, "Install the GitHub App on your GitHub account, then try again."),
        (.repositoryNotFound, "That repository is not available. Choose one from the list."),
        (.notOwner, "You can submit only a repository that your linked GitHub account owns."),
        (.commitNotFound, "That branch or commit was not found. Choose it again."),
        (.githubFailed, "GitHub did not respond. Try again later, or use the upload form."),
        (.tokenRejected, "GitHub refused the App's access. Try again, or use the upload form."),
        (.tooLarge, "The commit is larger than 10 MB. Remove large files, or use the upload form."),
        (.empty, "The commit has no files to submit."),
        (.unreadable, "The files in that commit could not be read. Use the upload form."),
        (.rateLimited, "GitHub is busy. Try again in a few minutes, or use the upload form."),
        (
            .repositoryNameTaken,
            "The course organization already has a repository with that name. Ask course staff."
        ),
        (.noCourseRepository, "Make your course repository first."),
        (
            .notPrivate,
            "This repository is public, so anyone can read your solution. Make it private on GitHub, then try again."
        ),
    ])
    func eachFailureShowsItsSentence(_ error: GitHubSubmitError, _ sentence: String) {
        #expect(error.message == sentence)
    }

    @Test func theSizeRefusalNamesTheLimitInMegabytes() {
        #expect(GitHubTarball.maxFileBytes == 10 * 1_048_576)
        #expect(
            GitHubSubmitError.tooLarge.message
                == "The commit is larger than 10 MB. Remove large files, or use the upload form.")
    }

    @Test func thePublicRepositoryRefusalSaysWhyAndWhatToDo() {
        let message = GitHubSubmitError.notPrivate.message
        #expect(message.contains("anyone can read your solution"))
        #expect(message.hasSuffix("Make it private on GitHub, then try again."))
    }
}
