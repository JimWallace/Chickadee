// Tests/APITests/GitHub/GitHubAppRegistrationTests.swift
//
// The App row and its secrets file are read together (#1771): a missing or
// corrupt file is reported as what it is, not as "no App", and the admin
// page names it.

import ChickadeeTestSupport
import Fluent
import Foundation
import Testing
import VaporTesting

@testable import APIServer

@Suite(.serialized) final class GitHubAppRegistrationTests {
    let app: Application
    let directory: URL
    var secretsPath: String { directory.appendingPathComponent(".github-app-secrets").path }

    init() async throws {
        app = try await makeTestApp(prefix: "chickadee-github-registration")
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chickadee-github-registration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        app.githubAppSecretsFilePath = secretsPath
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    private func registerRow() async throws {
        try await APIGitHubApp(
            conversion: GitHubManifestConversion(
                id: 42, slug: "chickadee-courses", name: "Chickadee", clientID: "Iv1.client",
                clientSecret: "client-secret", webhookSecret: "hook", pem: "pem",
                htmlURL: "https://github.com/apps/chickadee-courses", owner: nil)
        ).save(on: app.db)
    }

    private func writeSecrets() throws {
        try GitHubAppSecrets(privateKeyPEM: "pem", clientSecret: "client-secret", webhookSecret: "hook")
            .write(path: secretsPath)
    }

    private func writeCorruptSecrets() throws {
        try Data("not json".utf8).write(to: URL(fileURLWithPath: secretsPath))
    }

    private func state() async throws -> GitHubAppRegistration.State {
        try await GitHubAppRegistration.state(req: makeTestRequest(on: app))
    }

    private func resolved() async throws -> Bool {
        try await GitHubAppRegistration.resolve(req: makeTestRequest(on: app)) != nil
    }

    @Test func noRowIsNoApp() async throws {
        try await withApp(app) { _ in
            try writeSecrets()
            guard case .none = try await state() else { throw IssueRecorded("expected .none") }
            #expect(try await resolved() == false)
        }
    }

    @Test func aRowWithItsFileIsRegistered() async throws {
        try await withApp(app) { _ in
            try await registerRow()
            try writeSecrets()
            guard case .registered(_, let secrets) = try await state() else {
                throw IssueRecorded("expected .registered")
            }
            #expect(secrets.webhookSecret == "hook")
            #expect(try await resolved())
        }
    }

    @Test func aMissingFileIsReportedWithItsPath() async throws {
        try await withApp(app) { _ in
            try await registerRow()
            let state = try await state()
            #expect(state.problem == .missing(path: secretsPath))
            #expect(state.app != nil)
            #expect(try await resolved() == false)
        }
    }

    @Test func aCorruptFileIsReportedAsUnreadable() async throws {
        try await withApp(app) { _ in
            try await registerRow()
            try writeCorruptSecrets()
            let state = try await state()
            guard case .unreadable(let path, _)? = state.problem else { throw IssueRecorded("expected .unreadable") }
            #expect(path == secretsPath)
            #expect(try await resolved() == false)
        }
    }

    // A registered state carries its App and no problem. Mutation batch 95: a
    // registered state whose `app` read nil survived, and the admin page reads
    // `app` to decide whether to show the App at all.
    @Test func aRegisteredStateCarriesItsAppAndNoProblem() async throws {
        try await withApp(app) { _ in
            try await registerRow()
            try writeSecrets()
            let state = try await state()
            #expect(state.app?.appID == 42)
            #expect(state.problem == nil)
        }
    }

    // A file that will not decode is not reported as missing, and keeps the
    // decoder's reason for the log. Mutation batch 95: `isMissing` true for an
    // unreadable file, and an empty reason, both survived.
    @Test func anUnreadableFileIsNotMissingAndKeepsItsReason() async throws {
        try await withApp(app) { _ in
            try await registerRow()
            try writeCorruptSecrets()
            let problem = try #require(try await state().problem)
            #expect(problem.isMissing == false)
            guard case .unreadable(_, let reason) = problem else { throw IssueRecorded("expected .unreadable") }
            #expect(!reason.isEmpty)
            #expect(GitHubAppRegistration.SecretsProblem.missing(path: secretsPath).isMissing)
        }
    }

    // The log line names the problem, with the decoder's reason only for a
    // file that will not decode. Mutation batch 95: dropping "missing" or the
    // reason from `logDescription` survived.
    @Test func theLogDescriptionNamesTheProblem() async throws {
        try await withApp(app) { _ in
            #expect(
                GitHubAppRegistration.SecretsProblem.missing(path: "/srv/secrets").logDescription
                    == "secrets file missing at /srv/secrets")
            #expect(
                GitHubAppRegistration.SecretsProblem.unreadable(path: "/srv/secrets", reason: "bad JSON")
                    .logDescription == "secrets file unreadable at /srv/secrets: bad JSON")
        }
    }

    // `resolve` logs an unusable file at error level, with its path and its
    // problem, so a lost file shows in the log and not only as a 404 (#1771).
    // Mutation batch 95: removing the log line, or its problem text, survived.
    @Test func resolveLogsAnUnavailableFileAtErrorLevel() async throws {
        try await withApp(app) { app in
            try await registerRow()
            let log = CapturedLog()
            let req = makeTestRequest(on: app)
            req.logger = log.logger

            #expect(try await GitHubAppRegistration.resolve(req: req) == nil)

            let record = try #require(log.record(.error, containing: "GitHub App secrets unavailable"))
            #expect(record.metadata["path"] == secretsPath)
            #expect(record.metadata["problem"] == "secrets file missing at \(secretsPath)")
        }
    }

    // The admin page says "unreadable", not "missing", and names the path.
    // Mutation batch 95: `isMissing` true for an unreadable file, and an empty
    // `path` for one, both survived, because the page test covered only a
    // missing file.
    @Test func theAdminPageNamesAnUnreadableFile() async throws {
        try await withApp(app) { app in
            try await registerRow()
            try writeCorruptSecrets()
            let cookie = try await loginUser(
                username: "gh_reg_admin2", password: "testpassword", role: "admin", on: app)
            try await app.asyncTest(
                .GET, "/admin/github",
                beforeRequest: { req in req.headers.add(name: .cookie, value: cookie) },
                afterResponse: { res in
                    #expect(res.status == .ok)
                    #expect(res.body.string.contains("Secrets file unreadable."))
                    #expect(res.body.string.contains("<code>\(secretsPath)</code>"))
                })
        }
    }

    @Test func theAdminPageNamesAMissingFile() async throws {
        try await withApp(app) { app in
            try await registerRow()
            let cookie = try await loginUser(username: "gh_reg_admin", password: "testpassword", role: "admin", on: app)
            try await app.asyncTest(
                .GET, "/admin/github",
                beforeRequest: { req in req.headers.add(name: .cookie, value: cookie) },
                afterResponse: { res in
                    #expect(res.status == .ok)
                    #expect(res.body.string.contains("Secrets file missing."))
                    #expect(res.body.string.contains("<code>\(secretsPath)</code>"))
                    #expect(res.body.string.contains("tier-danger\">Unavailable"))
                })
        }
    }

    @Test func theWebhookRefusesDeliveriesWithoutTheFile() async throws {
        try await withApp(app) { app in
            try await registerRow()
            try await app.asyncTest(
                .POST, "/github/webhook",
                beforeRequest: { req in
                    req.headers.add(name: "X-GitHub-Event", value: "push")
                    req.headers.add(name: "X-Hub-Signature-256", value: "sha256=00")
                },
                afterResponse: { res in #expect(res.status == .notFound) })
        }
    }
}
