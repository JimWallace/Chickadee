// Tests/APITests/GitHub/GitHubSubmissionRoutesTests.swift
//
// Submitting a commit from GitHub (docs/github-submissions.md slice 3): the
// routes stay 404 until an App is registered and the assignment opts in; the
// page walks an unlinked or uninstalled student to the next step, lists only
// the repositories the linked account owns, and shows the head commit; the
// POST refuses a classmate's repository, refuses a late submission exactly as
// the upload form does and before any GitHub call, refuses an oversized
// commit, and saves a stripped zip attributed to the caller. GitHub is faked
// throughout; the tarball is a real one.

import ChickadeeTestSupport
import Core
import Fluent
import Foundation
import NIOConcurrencyHelpers
import Testing
import VaporTesting

@testable import APIServer

@Suite(.serialized, .timeLimit(.minutes(5))) final class GitHubSubmissionRoutesTests {
    static let githubUserID: Int64 = 9_001
    static let sha = "0123abc" + String(repeating: "d", count: 33)
    static let owned = GitHubRepository(
        id: 100, fullName: "octo-student/lab1", ownerID: githubUserID, defaultBranch: "main", isPrivate: true)
    static let classmates = GitHubRepository(
        id: 200, fullName: "classmate/lab1", ownerID: 555, defaultBranch: "main")
    static let manifest = """
        {"schemaVersion":1,"githubSubmission":true,"submissionMode":"uploadOnly","testSuites":[{"tier":"public","script":"test.sh"}],"timeLimitSeconds":10}
        """

    let app: Application
    let directory: URL
    /// What the fake GitHub saw.
    let tokenRequests = NIOLockedValueBox(0)
    let tarballRequests = NIOLockedValueBox<[String]>([])

    init() async throws {
        app = try await makeTestApp(prefix: "chickadee-github-submit")
        directory = try GitHubTestApp.useSecretsDirectory(on: app, prefix: "chickadee-github-submit")
        useGitHub()
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Points the app at a fake GitHub. `installation` nil means the App is not
    /// installed; `branches` is the branch list, in GitHub's order; `tarball`
    /// is what a download returns.
    private func useGitHub(
        installation: GitHubInstallation? = GitHubInstallation(id: 5, accountID: githubUserID),
        branches: [String] = ["main", "dev"],
        tarball: @escaping @Sendable () async throws -> Data = {
            try await GitHubTarballFixture.make(
                files: ["main.py": "print(1)\n", "src/util.py": "x = 2\n"], symlinks: ["link": "/etc/passwd"])
        }
    ) {
        let tokenRequests = tokenRequests
        let tarballRequests = tarballRequests
        let all = [Self.owned, Self.classmates]
        app.githubRepoClient = GitHubRepoClient(
            findInstallation: { _, login in login == "octo-student" ? installation : nil },
            createInstallationToken: { _, _ in
                tokenRequests.withLockedValue { $0 += 1 }
                return GitHubInstallationToken(token: "installation-token", expiresAt: Date().addingTimeInterval(3_600))
            },
            repositories: { _ in all },
            repository: { _, id in all.first { $0.id == id } },
            branches: { _, _ in branches },
            commit: { _, _, ref in
                ref == "main" || ref == "dev" ? GitHubCommit(sha: Self.sha, message: "Finish lab 1\n\nDetails") : nil
            },
            tarball: { _, fullName, sha, _ in
                tarballRequests.withLockedValue { $0.append("\(fullName)@\(sha)") }
                return try await tarball()
            })
    }

    private func registerApp() async throws {
        try await GitHubTestApp.register(on: app)
    }

    /// An enrolled student with an open, opted-in assignment. Returns the cookie.
    private func student(
        manifest: String = manifest, dueAt: Date? = nil, linked: Bool = true
    ) async throws -> String {
        let cookie = try await loginUser(username: "gh_student", password: "testpassword", role: "user", on: app)
        let user = try #require(try await APIUser.query(on: app.db).filter(\.$username == "gh_student").first())
        try await wrEnrollUser(user, on: app)
        try await wrInsertSetup(id: "gh_setup", manifest: manifest, on: app)
        try await wrInsertAssignment(testSetupID: "gh_setup", title: "Lab 1", isOpen: true, dueAt: dueAt, on: app)
        if linked {
            try await APIGitHubAccountLink(
                userID: try user.requireID(), githubUserID: Self.githubUserID, githubLogin: "octo-student"
            ).save(on: app.db)
        }
        return cookie
    }

    private func get(
        _ path: String, cookie: String, _ check: @escaping (TestResponse) throws -> Void
    )
        async throws
    {
        try check(try await getResponse(path, cookie: cookie, on: app))
    }

    private func submit(
        repositoryID: Int64 = owned.id, sha: String = sha, branch: String = "main", cookie: String,
        _ check: @escaping (TestResponse) throws -> Void
    ) async throws {
        try await post(
            "/testsetups/gh_setup/github",
            form: ["repositoryID": String(repositoryID), "sha": sha, "branch": branch],
            cookie: cookie, check)
    }

    private func post(
        _ path: String, form: [String: String], cookie: String,
        _ check: @escaping (TestResponse) throws -> Void
    ) async throws {
        let (token, bound) = try await csrfFields(for: "/account", cookie: cookie, on: app)
        try await app.asyncTest(
            .POST, path,
            beforeRequest: { req in
                req.headers.add(name: .cookie, value: bound)
                try req.content.encode(form.merging(["_csrf": token]) { $1 }, as: .urlEncodedForm)
            },
            afterResponse: check)
    }

    private func submissions() async throws -> [APISubmission] {
        try await APISubmission.query(on: app.db).all()
    }

    // MARK: - No App, no change

    @Test func withNoAppTheRouteIs404AndTheSubmitPageHasNoLink() async throws {
        try await withApp(app) { _ in
            let cookie = try await student()
            try await get("/testsetups/gh_setup/github", cookie: cookie) { res in
                #expect(res.status == .notFound)
            }
            try await get("/testsetups/gh_setup/submit", cookie: cookie) { res in
                #expect(res.status == .ok)
                #expect(!res.body.string.contains("/testsetups/gh_setup/github"))
            }
        }
    }

    @Test func anAssignmentThatHasNotOptedInIs404() async throws {
        try await withApp(app) { _ in
            try await registerApp()
            let cookie = try await student(manifest: #"{"schemaVersion":1,"submissionMode":"uploadOnly"}"#)
            try await get("/testsetups/gh_setup/github", cookie: cookie) { res in
                #expect(res.status == .notFound)
            }
            try await submit(cookie: cookie) { res in #expect(res.status == .notFound) }
            #expect(try await submissions().isEmpty)
        }
    }

    @Test func theSubmitPageLinksToGitHubWhenOffered() async throws {
        try await withApp(app) { _ in
            try await registerApp()
            let cookie = try await student()
            try await get("/testsetups/gh_setup/submit", cookie: cookie) { res in
                #expect(res.body.string.contains("href=\"/testsetups/gh_setup/github\""))
            }
        }
    }

    // MARK: - The page

    @Test func anUnlinkedStudentIsSentToTheAccountPage() async throws {
        try await withApp(app) { _ in
            try await registerApp()
            let cookie = try await student(linked: false)
            try await get("/testsetups/gh_setup/github", cookie: cookie) { res in
                #expect(res.status == .ok)
                #expect(res.body.string.contains("href=\"/account\""))
                #expect(!res.body.string.contains("octo-student/lab1"))
                #expect(res.body.string.contains("Attempt 1"))
            }
            // After a failed POST the page says it once, not in a banner too.
            try await get("/testsetups/gh_setup/github?error=notLinked", cookie: cookie) { res in
                #expect(!res.body.string.contains("role=\"alert\""))
            }
        }
    }

    @Test func aStudentWithoutTheAppIsSentToInstallItAndBroughtBack() async throws {
        useGitHub(installation: nil)
        try await withApp(app) { _ in
            try await registerApp()
            let cookie = try await student()
            try await get("/testsetups/gh_setup/github", cookie: cookie) { res in
                #expect(res.body.string.contains("https://github.com/apps/chickadee-courses/installations/new"))
            }
            try await get("/github/installed?installation_id=5&setup_action=install", cookie: cookie) { res in
                #expect(res.headers.first(name: .location) == "/testsetups/gh_setup/github")
            }
            try await get("/github/installed", cookie: cookie) { res in
                #expect(res.headers.first(name: .location) == "/account", "the return path is used once")
            }
        }
    }

    @Test func anInstallationOnAnotherAccountIsNotUsed() async throws {
        useGitHub(installation: GitHubInstallation(id: 6, accountID: 1))
        try await withApp(app) { _ in
            try await registerApp()
            let cookie = try await student()
            try await get("/testsetups/gh_setup/github", cookie: cookie) { res in
                #expect(res.body.string.contains("/installations/new"))
                #expect(!res.body.string.contains("octo-student/lab1"))
            }
            #expect(tokenRequests.withLockedValue { $0 } == 0)
        }
    }

    /// A student who renamed their GitHub account: the lookup by the stored
    /// login misses, the installation is found by the account's numeric ID,
    /// and the stored login is brought up to date (#2206).
    @Test func aRenamedAccountFindsItsInstallationByID() async throws {
        useGitHub()
        let listed = NIOLockedValueBox<[Int64]>([])
        app.githubRepoClient.installationByAccountID = { _, accountID in
            listed.withLockedValue { $0.append(accountID) }
            return accountID == Self.githubUserID
                ? GitHubUserInstallation(
                    installationID: 5, accountID: Self.githubUserID, accountLogin: "octo-student", accountType: "User")
                : nil
        }
        try await withApp(app) { app in
            try await registerApp()
            let cookie = try await student()
            let link = try #require(try await APIGitHubAccountLink.query(on: app.db).first())
            link.githubLogin = "octo-old-name"
            try await link.save(on: app.db)

            try await get("/testsetups/gh_setup/github", cookie: cookie) { res in
                #expect(res.status == .ok)
                #expect(res.body.string.contains("octo-student/lab1"))
            }
            #expect(listed.withLockedValue { $0 } == [Self.githubUserID])
            #expect(try await APIGitHubAccountLink.query(on: app.db).first()?.githubLogin == "octo-student")
        }
    }

    @Test func thePageListsOnlyOwnedRepositoriesAndShowsTheHeadCommit() async throws {
        try await withApp(app) { _ in
            try await registerApp()
            let cookie = try await student()
            try await get("/testsetups/gh_setup/github?repo=100&branch=dev", cookie: cookie) { res in
                let body = res.body.string
                #expect(res.status == .ok)
                #expect(body.contains("octo-student/lab1"))
                #expect(!body.contains("classmate/lab1"))
                #expect(body.contains(#"<option value="dev" selected>"#))
                #expect(body.contains("Submit commit 0123abc"))
                #expect(body.contains("value=\"\(Self.sha)\""))
                #expect(body.contains("Finish lab 1"))
                #expect(!body.contains("Details"))
            }
        }
    }

    /// With one owned repository and no query, the page chooses it and its
    /// default branch, even when GitHub does not list that branch first. A
    /// branch that the repository does not have falls back to the default.
    @Test func theOnlyRepositoryAndItsDefaultBranchAreChosenWithoutAQuery() async throws {
        useGitHub(branches: ["dev", "main"])
        try await withApp(app) { _ in
            try await registerApp()
            let cookie = try await student()
            try await get("/testsetups/gh_setup/github", cookie: cookie) { res in
                let body = res.body.string
                #expect(body.contains(#"<option value="100" selected>octo-student/lab1</option>"#))
                #expect(body.contains(#"<option value="main" selected>"#))
                #expect(!body.contains(#"<option value="dev" selected>"#))
                #expect(body.contains("<code>0123abc</code>"))
                #expect(body.contains(#"href="https://github.com/octo-student/lab1/commit/\#(Self.sha)""#))
                #expect(body.contains(#"href="https://github.com/apps/chickadee-courses/installations/new""#))
            }
            try await get("/testsetups/gh_setup/github?repo=100&branch=gone", cookie: cookie) { res in
                #expect(res.body.string.contains(#"<option value="main" selected>"#))
            }
        }
    }

    @Test func theInstallationTokenIsReusedAcrossRequests() async throws {
        try await withApp(app) { _ in
            try await registerApp()
            let cookie = try await student()
            try await get("/testsetups/gh_setup/github", cookie: cookie) { _ in }
            try await get("/testsetups/gh_setup/github?repo=100", cookie: cookie) { _ in }
            #expect(tokenRequests.withLockedValue { $0 } == 1)
        }
    }

    // MARK: - The chips

    private func callingStudent() async throws -> APIUser {
        try #require(try await APIUser.query(on: app.db).filter(\.$username == "gh_student").first())
    }

    /// The attempt chip counts the caller's own submissions to this
    /// assignment: not a classmate's, and not the caller's to another one.
    @Test func theAttemptChipCountsOnlyTheCallersSubmissionsToThisAssignment() async throws {
        try await withApp(app) { app in
            _ = try await student()
            let user = try await callingStudent()
            let userID = try user.requireID()
            let classmate = try await makeTestStudent(on: app, username: "gh_classmate")
            try await wrInsertSetup(id: "gh_other_setup", on: app)
            try await wrInsertSubmission(id: "gh_own_1", testSetupID: "gh_setup", userID: userID, on: app)
            try await wrInsertSubmission(
                id: "gh_own_2", testSetupID: "gh_setup", userID: userID, attemptNumber: 2, on: app)
            try await wrInsertSubmission(
                id: "gh_classmate_1", testSetupID: "gh_setup", userID: try classmate.requireID(), on: app)
            try await wrInsertSubmission(id: "gh_elsewhere_1", testSetupID: "gh_other_setup", userID: userID, on: app)

            let chips = try await SubmitChips.make(setupID: "gh_setup", assignment: nil, user: user, on: app.db)

            #expect(chips.attemptNumber == 3)
            #expect(chips.deadlineText == nil)
            #expect(chips.deadlineISO == nil)
        }
    }

    /// A personal extension later than the class due date is the deadline
    /// in force, so the deadline chip shows the extension.
    @Test func theDeadlineChipShowsAPersonalExtension() async throws {
        try await withApp(app) { app in
            let now = Date().timeIntervalSince1970.rounded()
            let due = Date(timeIntervalSince1970: now + 86_400)
            let extended = Date(timeIntervalSince1970: now + 3 * 86_400)
            _ = try await student(dueAt: due)
            let user = try await callingStudent()
            let assignment = try #require(
                try await APIAssignment.query(on: app.db).filter(\.$testSetupID == "gh_setup").first())

            let classDate = try await SubmitChips.make(
                setupID: "gh_setup", assignment: assignment, user: user, on: app.db)
            #expect(classDate.deadlineISO == iso8601String(due))
            #expect(classDate.deadlineText == waterlooDateTimeText(due))

            try await APIAssignmentExtension(
                assignmentID: try assignment.requireID(), userID: try user.requireID(), extendedDueAt: extended
            ).save(on: app.db)
            let personal = try await SubmitChips.make(
                setupID: "gh_setup", assignment: assignment, user: user, on: app.db)
            #expect(personal.deadlineISO == iso8601String(extended))
            #expect(personal.deadlineText == waterlooDateTimeText(extended))
        }
    }

    // MARK: - Submitting

    @Test func submittingSavesAStrippedZipForTheCaller() async throws {
        try await withApp(app) { app in
            try await registerApp()
            let cookie = try await student()
            var location = ""
            try await submit(cookie: cookie) { res in
                #expect(res.status == .seeOther)
                location = res.headers.first(name: .location) ?? ""
            }
            let saved = try #require(try await submissions().first)
            let user = try #require(try await APIUser.query(on: app.db).filter(\.$username == "gh_student").first())
            #expect(location == "/submissions/\(try saved.requireID())")
            #expect(saved.userID == user.id)
            #expect(saved.kind == APISubmission.Kind.student)
            #expect(saved.attemptNumber == 1)
            #expect(saved.sourceKind == SubmissionSource.github.rawValue)
            #expect(saved.sourceRepoID == Self.owned.id)
            #expect(saved.sourceRepoName == "octo-student/lab1")
            #expect(saved.sourceCommit == Self.sha)
            #expect(tarballRequests.withLockedValue { $0 } == ["octo-student/lab1@\(Self.sha)"])
            #expect(Set(await listZipEntries(zipPath: saved.zipPath)) == ["main.py", "src/util.py"])

            try await get(location, cookie: cookie) { res in
                let body = res.body.string
                #expect(body.contains("From GitHub: octo-student/lab1"))
                #expect(body.contains("https://github.com/octo-student/lab1/commit/\(Self.sha)"))
                #expect(body.contains("<code>0123abc</code>"))
            }
        }
    }

    @Test func aClassmatesRepositoryIsRefused() async throws {
        try await withApp(app) { _ in
            try await registerApp()
            let cookie = try await student()
            try await submit(repositoryID: Self.classmates.id, cookie: cookie) { res in
                #expect(res.headers.first(name: .location)?.hasSuffix("error=notOwner") == true)
            }
            #expect(try await submissions().isEmpty)
            #expect(tarballRequests.withLockedValue { $0 }.isEmpty)
        }
    }

    @Test func aLateSubmissionIsRefusedLikeAnUploadAndReadsNothing() async throws {
        try await withApp(app) { _ in
            try await registerApp()
            let cookie = try await student(dueAt: Date().addingTimeInterval(-60))
            try await submit(cookie: cookie) { res in
                #expect(res.status == .forbidden)
                #expect(res.body.string.contains("closed"))
            }
            #expect(try await submissions().isEmpty)
            #expect(tarballRequests.withLockedValue { $0 }.isEmpty)
        }
    }

    @Test func anOversizedCommitIsRefusedAndThePageKeepsTheBranch() async throws {
        useGitHub(tarball: { throw GitHubSubmitError.tooLarge })
        try await withApp(app) { _ in
            try await registerApp()
            let cookie = try await student()
            try await submit(branch: "dev", cookie: cookie) { res in
                #expect(
                    res.headers.first(name: .location)
                        == "/testsetups/gh_setup/github?repo=100&branch=dev&error=tooLarge")
            }
            #expect(try await submissions().isEmpty)
            try await get("/testsetups/gh_setup/github?repo=100&error=tooLarge", cookie: cookie) { res in
                #expect(res.body.string.contains(GitHubSubmitError.tooLarge.message))
                #expect(res.body.string.contains("role=\"alert\""))
            }
        }
    }

    @Test func aMalformedSHAIsRefusedBeforeAnyDownload() async throws {
        try await withApp(app) { _ in
            try await registerApp()
            let cookie = try await student()
            try await submit(sha: "0123abc", cookie: cookie) { res in
                #expect(res.headers.first(name: .location)?.hasSuffix("error=commitNotFound") == true)
            }
            #expect(tarballRequests.withLockedValue { $0 }.isEmpty)
        }
    }

    @Test func aTarballThatIsNotGzipIsRefusedAndLeavesNoFile() async throws {
        useGitHub(tarball: { Data("not a tarball".utf8) })
        try await withApp(app) { app in
            try await registerApp()
            let cookie = try await student()
            try await submit(cookie: cookie) { res in
                #expect(res.headers.first(name: .location)?.hasSuffix("error=unreadable") == true)
            }
            #expect(try await submissions().isEmpty)
            let left = try FileManager.default.contentsOfDirectory(atPath: app.submissionsDirectory)
            #expect(left.isEmpty)
        }
    }

    // MARK: - The access layer

    /// The linked student, resolved directly. The classmate is linked first,
    /// so a lookup that loses the user filter finds the wrong link.
    private func resolvedAccess() async throws -> (GitHubSubmissionAccess, Request) {
        try await registerApp()
        let classmate = try await makeTestStudent(on: app, username: "gh_classmate")
        try await APIGitHubAccountLink(
            userID: try classmate.requireID(), githubUserID: Self.classmates.ownerID, githubLogin: "classmate"
        ).save(on: app.db)
        _ = try await student()
        let user = try #require(try await APIUser.query(on: app.db).filter(\.$username == "gh_student").first())
        let req = makeTestRequest(on: app)
        return (try await GitHubSubmissionAccess.resolve(userID: try user.requireID(), req: req), req)
    }

    @Test func theAccessIsResolvedForTheCallersOwnLink() async throws {
        try await withApp(app) { _ in
            let (access, _) = try await resolvedAccess()
            #expect(access.githubUserID == Self.githubUserID)
            #expect(access.link.githubLogin == "octo-student")
            #expect(access.tokenAccountID == Self.githubUserID)
        }
    }

    /// When the lookup by login misses, the token is made for the
    /// installation that the lookup by account ID found (#2206).
    @Test func theTokenIsMadeForTheInstallationFoundByAccountID() async throws {
        useGitHub(installation: nil)
        let tokenFor = NIOLockedValueBox<[Int64]>([])
        app.githubRepoClient.createInstallationToken = { _, installationID in
            tokenFor.withLockedValue { $0.append(installationID) }
            return GitHubInstallationToken(token: "installation-token", expiresAt: Date().addingTimeInterval(3_600))
        }
        app.githubRepoClient.installationByAccountID = { _, accountID in
            GitHubUserInstallation(
                installationID: 77, accountID: accountID, accountLogin: "octo-student", accountType: "User")
        }
        try await withApp(app) { _ in
            _ = try await resolvedAccess()
            #expect(tokenFor.withLockedValue { $0 } == [77])
        }
    }

    @Test func repositoriesAreListedByNameIgnoringCase() async throws {
        let names = ["octo-student/zeta", "octo-student/Beta", "octo-student/alpha"]
        app.githubRepoClient.repositories = { _ in
            names.enumerated().map { index, name in
                GitHubRepository(
                    id: Int64(index), fullName: name, ownerID: Self.githubUserID, defaultBranch: "main")
            }
        }
        try await withApp(app) { _ in
            let (access, req) = try await resolvedAccess()
            let listed = try await access.ownedRepositories(req: req).map(\.fullName)
            #expect(listed == ["octo-student/alpha", "octo-student/Beta", "octo-student/zeta"])
        }
    }

    @Test func branchesAreListedInOrder() async throws {
        try await withApp(app) { _ in
            let (access, req) = try await resolvedAccess()
            #expect(try await access.branches(of: Self.owned, req: req) == ["dev", "main"])
        }
    }

    @Test func aRefThatNamesNoCommitIsCommitNotFound() async throws {
        try await withApp(app) { _ in
            let (access, req) = try await resolvedAccess()
            await #expect(throws: GitHubSubmitError.commitNotFound) {
                try await access.commit("no-such-branch", in: Self.owned, req: req)
            }
        }
    }

    @Test func theTarballIsAskedForWithTheTarCap() async throws {
        let caps = NIOLockedValueBox<[Int]>([])
        app.githubRepoClient.tarball = { _, _, _, cap in
            caps.withLockedValue { $0.append(cap) }
            return Data()
        }
        try await withApp(app) { _ in
            let (access, req) = try await resolvedAccess()
            _ = try await access.tarball(of: Self.owned, sha: Self.sha, req: req)
            #expect(caps.withLockedValue { $0 } == [GitHubTarball.maxTarBytes])
        }
    }

    /// A transport error is `githubFailed`: the student sees one sentence,
    /// not the detail of the error.
    @Test func aTransportErrorIsGitHubFailed() async throws {
        app.githubRepoClient.repositories = { _ in throw URLError(.timedOut) }
        try await withApp(app) { _ in
            let (access, req) = try await resolvedAccess()
            await #expect(throws: GitHubSubmitError.githubFailed) {
                try await access.ownedRepositories(req: req)
            }
        }
    }

    @Test func theInstallLinkEscapesTheSlug() async throws {
        try await withApp(app) { _ in
            let gitHubApp = APIGitHubApp()
            gitHubApp.slug = "course app"
            #expect(
                GitHubSubmissionAccess.installURL(for: gitHubApp)
                    == "https://github.com/apps/course%20app/installations/new")
        }
    }

    // MARK: - The instructor setting

    @Test func editPageOffersTheSettingOnlyWithAnApp() async throws {
        try await withApp(app) { app in
            let cookie = try await wrLoginAsInstructor(on: app)
            let instructor = try #require(
                try await APIUser.query(on: app.db).filter(\.$username == "instructor1").first())
            try await wrEnrollUser(instructor, on: app)
            try await wrInsertSetup(id: "gh_edit", manifest: Self.manifest, on: app)
            let assignment = try await wrInsertAssignment(
                testSetupID: "gh_edit", title: "Lab", isOpen: false, on: app)
            let action = "action=\"/instructor/\(assignment.publicID)/github-submission\""
            try await get("/instructor/\(assignment.publicID)/edit", cookie: cookie) { res in
                #expect(!res.body.string.contains(action))
            }
            try await registerApp()
            try await get("/instructor/\(assignment.publicID)/edit", cookie: cookie) { res in
                #expect(res.body.string.contains(action))
            }
        }
    }

    @Test func theSettingIsSavedByItsOwnEndpointAndAudited() async throws {
        try await withApp(app) { app in
            let cookie = try await wrLoginAsInstructor(on: app)
            let instructor = try #require(
                try await APIUser.query(on: app.db).filter(\.$username == "instructor1").first())
            try await wrEnrollUser(instructor, on: app)
            try await wrInsertSetup(id: "gh_toggle", manifest: #"{"schemaVersion":1}"#, on: app)
            let assignment = try await wrInsertAssignment(
                testSetupID: "gh_toggle", title: "Lab", isOpen: true, on: app)
            let path = "/instructor/\(assignment.publicID)/github-submission"

            try await post(path, form: ["enabled": "on"], cookie: cookie) { res in
                #expect(res.status == .seeOther)
            }
            #expect(try await APITestSetup.find("gh_toggle", on: app.db)?.decodedManifest()?.githubSubmission == true)
            let reopened = try #require(try await APIAssignment.find(assignment.id, on: app.db))
            #expect(reopened.isOpen, "the setting must not close the assignment")

            // An unchecked box is absent from the body.
            try await post(path, form: [:], cookie: cookie) { res in #expect(res.status == .seeOther) }
            #expect(try await APITestSetup.find("gh_toggle", on: app.db)?.decodedManifest()?.githubSubmission == false)

            let audits = try await APIAuditLogEntry.query(on: app.db)
                .filter(\.$action == AuditAction.githubSubmissionToggled.rawValue).count()
            #expect(audits == 2)
        }
    }

    @Test func browserGradedAssignmentsDoNotOfferTheSetting() async throws {
        try await withApp(app) { app in
            try await registerApp()
            let cookie = try await wrLoginAsInstructor(on: app)
            let instructor = try #require(
                try await APIUser.query(on: app.db).filter(\.$username == "instructor1").first())
            try await wrEnrollUser(instructor, on: app)
            try await wrInsertSetup(
                id: "gh_browser", manifest: #"{"schemaVersion":1,"gradingMode":"browser"}"#, on: app)
            let assignment = try await wrInsertAssignment(
                testSetupID: "gh_browser", title: "Lab", isOpen: false, on: app)
            try await get("/instructor/\(assignment.publicID)/edit", cookie: cookie) { res in
                #expect(res.status == .ok)
                #expect(!res.body.string.contains("/github-submission"))
            }
        }
    }

    @Test func settingTheFlagSavesOnlyAChange() async throws {
        try await withApp(app) { app in
            let setup = try await wrInsertSetup(id: "gh_flag", manifest: #"{"schemaVersion":1}"#, on: app)
            try await setManifestGitHubSubmission(setup: setup, enabled: true, on: app.db)
            let on = try #require(try await APITestSetup.find("gh_flag", on: app.db))
            #expect(on.decodedManifest()?.githubSubmission == true)
            try await setManifestGitHubSubmission(setup: on, enabled: false, on: app.db)
            let off = try #require(try await APITestSetup.find("gh_flag", on: app.db))
            #expect(off.decodedManifest()?.githubSubmission == false)
            #expect(!off.manifest.contains("githubSubmission"))
        }
    }
}
