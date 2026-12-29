// Tests/APITests/Grading/WorkerRoutesTests.swift
//
// Integration tests for WorkerJobRoutes and WorkerArtifactRoutes:
//   POST /api/v1/worker/request                           — claim next pending job
//   GET  /api/v1/worker/submissions/:id/download          — stream submission zip
//   GET  /api/v1/worker/testsetups/:id/download           — stream test-setup zip
//
// `RunnerFacingRouteTests` covers the runner-facing paths that the other
// worker suites leave out:
//
// - POST /api/v1/worker/request: a workerID that another host holds is
//   refused with 409; the language gate refuses a runner that lacks the
//   declared language, end to end; the job's download URLs come from the
//   configured base URL, the forwarded headers, the Host header or the bind
//   address, in that order. A forwarded host that is no URL authority fails
//   the payload with 500.
// - POST /api/v1/worker/heartbeat and /results: an unsigned request is
//   refused and records nothing.
// - POST /api/v1/worker/results: the class corpus kind completes its coverage
//   run; the best-effort kinds land their result with no backing row.
//
// `WorkerJobPayloadStoreFailureTests` covers a per-student store (assignment
// seed, course seed, deal number) whose read fails while the job payload is
// built.

import ChickadeeTestSupport
import Core
import Fluent
import Foundation
import NIOCore
import NIOFoundationCompat
import Testing
import VaporTesting

@testable import APIServer

@Suite(.serialized) final class WorkerRoutesTests {

    let app: Application

    init() async throws {
        self.app = try await makeTestApp(prefix: "chickadee-worker")
        // Set the shared secret so WorkerHMACAuthMiddleware validates signed requests
        await app.workerSecretStore.setRuntimeOverride(workerSecret)
    }

    private let workerSecret = "test-worker-secret-abc123"

    // Minimal worker-mode manifest JSON (gradingMode defaults to .worker)
    private let workerManifestJSON = """
        {"schemaVersion":1,"testSuites":[{"tier":"public","script":"test.sh"}],"timeLimitSeconds":10}
        """

    // Browser-mode manifest JSON
    private let browserManifestJSON = """
        {"schemaVersion":1,"gradingMode":"browser","testSuites":[{"tier":"public","script":"test.sh"}],"timeLimitSeconds":10}
        """

    // MARK: - Helpers

    private func workerHeaders(method: HTTPMethod = .POST, path: String, body: ByteBuffer? = nil) -> HTTPHeaders {
        workerHMACHeaders(method: method, path: path, body: body, workerSecret: workerSecret)
    }

    private func workerRequestBody(
        workerID: String,
        hostname: String? = nil,
        runnerVersion: String = "runner-tests/1.0",
        maxConcurrentJobs: Int = 1,
        activeJobs: Int = 0,
        profile: RunnerCapabilityProfile? = nil
    ) throws -> ByteBuffer {
        let payload = WorkerActivityPayload(
            workerID: workerID,
            hostname: hostname ?? "\(workerID).local",
            runnerVersion: runnerVersion,
            maxConcurrentJobs: maxConcurrentJobs,
            activeJobs: activeJobs,
            profile: profile
        )
        return ByteBuffer(data: try JSONEncoder().encode(payload))
    }

    private func makeDummyZip(named filename: String, in dir: URL) throws -> String {
        let data = Data("PK\0\0".utf8)  // minimal fake zip content
        let path = dir.appendingPathComponent(filename).path
        try data.write(to: URL(fileURLWithPath: path))
        return path
    }

    private func makeWorkerSetup(id: String, manifest: String) async throws -> APITestSetup {
        let zipPath = try makeDummyZip(
            named: "\(id).zip",
            in: URL(fileURLWithPath: app.testSetupsDirectory))
        // Each test setup needs a course (FK constraint); create a throw-away one.
        let course = APICourse(code: "WK_\(id)", name: "Worker Test Course", enrollmentMode: .closed)
        try await course.save(on: app.db)
        let setup = APITestSetup(
            id: id, manifest: manifest, zipPath: zipPath,
            courseID: try course.requireID())
        try await setup.save(on: app.db)
        return setup
    }

    private func makeSubmission(
        id: String, setupID: String, status: String = "pending",
        kind: String = APISubmission.Kind.student
    ) async throws -> APISubmission {
        let zipPath = try makeDummyZip(
            named: "\(id).zip",
            in: URL(fileURLWithPath: app.submissionsDirectory))
        let sub = APISubmission(
            id: id, testSetupID: setupID, zipPath: zipPath,
            attemptNumber: 1, status: status,
            filename: "submission.zip", userID: nil, kind: kind)
        try await sub.save(on: app.db)
        return sub
    }

    private func makeAssignment(setupID: String, title: String = "Assignment") async throws -> APIAssignment {
        guard let courseID = try await APITestSetup.find(setupID, on: app.db)?.courseID else {
            throw IssueRecorded("setup missing course")
        }
        let assignment = APIAssignment(testSetupID: setupID, title: title, visibility: .open, courseID: courseID)
        try await assignment.save(on: app.db)
        return assignment
    }

    // MARK: - Auth tests

    @Test func requestJob_missingSecret_returns401() async throws {
        try await withApp(app) { _ in
            try await app.asyncTest(
                .POST, "/api/v1/worker/request",
                beforeRequest: { req in
                    req.headers.contentType = .json
                    req.body = try self.workerRequestBody(workerID: "w1")
                },
                afterResponse: { res in
                    #expect(res.status == .unauthorized)
                })

        }
    }

    @Test func requestJob_wrongSecret_returns401() async throws {
        try await withApp(app) { _ in
            // Sending a bad/absent signature should still yield 401
            let path = "/api/v1/worker/request"
            let body = try workerRequestBody(workerID: "w1")
            var badHeaders = workerHMACHeaders(
                method: .POST, path: path, body: body,
                workerSecret: "wrong-secret")
            badHeaders.contentType = .json
            try await app.asyncTest(
                .POST, path,
                beforeRequest: { req in
                    req.headers = badHeaders
                    req.body = body
                },
                afterResponse: { res in
                    #expect(res.status == .unauthorized)
                })

        }
    }

    @Test func downloadSubmission_missingSecret_returns401() async throws {
        try await withApp(app) { _ in
            try await app.asyncTest(.GET, "/api/v1/worker/submissions/sub1/download") { res in
                #expect(res.status == .unauthorized)
            }

        }
    }

    @Test func downloadTestSetup_missingSecret_returns401() async throws {
        try await withApp(app) { _ in
            try await app.asyncTest(.GET, "/api/v1/worker/testsetups/setup1/download") { res in
                #expect(res.status == .unauthorized)
            }

        }
    }

    // MARK: - POST /api/v1/worker/request

    @Test func requestJob_noPendingJobs_returns204() async throws {
        try await withApp(app) { _ in
            let path = "/api/v1/worker/request"
            let body = try workerRequestBody(workerID: "w1")
            try await app.asyncTest(
                .POST, path,
                beforeRequest: { req in
                    req.headers = workerHeaders(method: .POST, path: path, body: body)
                    req.body = body
                },
                afterResponse: { res in
                    #expect(res.status == .noContent)
                })

        }
    }

    @Test func requestJob_pendingWorkerModeStudent_returnsJob() async throws {
        try await withApp(app) { _ in
            let setup = try await makeWorkerSetup(id: "wsetup_01", manifest: workerManifestJSON)
            let sub = try await makeSubmission(id: "wsub_01", setupID: (try setup.requireID()))

            let path = "/api/v1/worker/request"
            let body = try workerRequestBody(workerID: "w1")
            try await app.asyncTest(
                .POST, path,
                beforeRequest: { req in
                    req.headers = workerHeaders(method: .POST, path: path, body: body)
                    req.body = body
                },
                afterResponse: { res in
                    #expect(res.status == .ok)
                    let job = try res.content.decode(Job.self)
                    #expect(job.submissionID == sub.id)
                    #expect(job.testSetupID == setup.id)
                    #expect(job.attemptNumber == 1)
                    #expect(job.testSetupURL.path == "/api/v1/worker/testsetups/\((try setup.requireID()))/download")
                    #expect(
                        URLComponents(url: job.testSetupURL, resolvingAgainstBaseURL: false)?
                            .queryItems?
                            .first(where: { $0.name == "v" })?
                            .value != nil)
                })

            // Submission should now be "assigned"
            let updated = try await APISubmission.find(sub.id, on: app.db)
            #expect(updated?.status == "assigned")
            #expect(updated?.workerID == "w1")

        }
    }

    @Test func requestJobTestSetupVersionChangesWhenZipContentsChangeWithoutSizeChanging() async throws {
        try await withApp(app) { _ in
            let setup = try await makeWorkerSetup(id: "wsetup_version", manifest: workerManifestJSON)
            try Data("print('A')\n".utf8).write(to: URL(fileURLWithPath: setup.zipPath))
            let firstSub = try await makeSubmission(id: "wsub_version_1", setupID: (try setup.requireID()))

            let path = "/api/v1/worker/request"
            let firstBody = try workerRequestBody(workerID: "w-version-1")
            var firstVersion: String?
            try await app.asyncTest(
                .POST, path,
                beforeRequest: { req in
                    req.headers = workerHeaders(method: .POST, path: path, body: firstBody)
                    req.body = firstBody
                },
                afterResponse: { res in
                    #expect(res.status == .ok)
                    let job = try res.content.decode(Job.self)
                    #expect(job.submissionID == firstSub.id)
                    firstVersion =
                        URLComponents(url: job.testSetupURL, resolvingAgainstBaseURL: false)?
                        .queryItems?
                        .first(where: { $0.name == "v" })?
                        .value
                })

            try Data("print('B')\n".utf8).write(to: URL(fileURLWithPath: setup.zipPath))
            let secondSub = try await makeSubmission(id: "wsub_version_2", setupID: (try setup.requireID()))

            let secondBody = try workerRequestBody(workerID: "w-version-2")
            try await app.asyncTest(
                .POST, path,
                beforeRequest: { req in
                    req.headers = workerHeaders(method: .POST, path: path, body: secondBody)
                    req.body = secondBody
                },
                afterResponse: { res in
                    #expect(res.status == .ok)
                    let job = try res.content.decode(Job.self)
                    #expect(job.submissionID == secondSub.id)
                    let secondVersion = URLComponents(url: job.testSetupURL, resolvingAgainstBaseURL: false)?
                        .queryItems?
                        .first(where: { $0.name == "v" })?
                        .value
                    #expect(firstVersion != nil)
                    #expect(secondVersion != nil)
                    #expect(firstVersion != secondVersion)
                })

        }
    }

    @Test func requestJob_browserModePendingStudent_claimedAsBackstop() async throws {
        try await withApp(app) { _ in
            // Browser-mode pending submissions ARE claimed by the worker as a backstop
            // (e.g., browser runner failed, timed out, or these are pre-fix stuck submissions).
            let setup = try await makeWorkerSetup(id: "bsetup_01", manifest: browserManifestJSON)
            let sub = try await makeSubmission(
                id: "bsub_01", setupID: (try setup.requireID()), kind: APISubmission.Kind.student)

            let path = "/api/v1/worker/request"
            let body = try workerRequestBody(workerID: "w1")
            try await app.asyncTest(
                .POST, path,
                beforeRequest: { req in
                    req.headers = workerHeaders(method: .POST, path: path, body: body)
                    req.body = body
                },
                afterResponse: { res in
                    #expect(res.status == .ok, "Worker must claim browser-mode pending submissions as backstop")
                    let job = try res.content.decode(Job.self)
                    #expect(job.submissionID == sub.id)
                })

            // Submission should now be "assigned" to the worker
            let updated = try await APISubmission.find(sub.id, on: app.db)
            #expect(updated?.status == "assigned")
            #expect(updated?.workerID == "w1")

        }
    }

    @Test func requestJob_browserModeAlreadyComplete_notReclaimed() async throws {
        try await withApp(app) { _ in
            // A submission already completed by the browser runner must never be reclaimed.
            // The worker should only see "pending" submissions; "complete" ones are invisible.
            let setup = try await makeWorkerSetup(id: "bsetup_02", manifest: browserManifestJSON)
            _ = try await makeSubmission(
                id: "bsub_complete", setupID: (try setup.requireID()),
                status: "complete", kind: APISubmission.Kind.student)

            let path = "/api/v1/worker/request"
            let body = try workerRequestBody(workerID: "w1")
            try await app.asyncTest(
                .POST, path,
                beforeRequest: { req in
                    req.headers = workerHeaders(method: .POST, path: path, body: body)
                    req.body = body
                },
                afterResponse: { res in
                    #expect(
                        res.status == .noContent, "Already-complete browser submission must not be reclaimed by worker")
                })

        }
    }

    @Test func requestJob_browserAndWorkerMixed_bothClaimable_noContention() async throws {
        try await withApp(app) { _ in
            // Both browser-mode and worker-mode pending submissions are claimable.
            // Two sequential worker polls should each claim one; no double-claiming.
            let workerSetup = try await makeWorkerSetup(id: "mixed_wsetup", manifest: workerManifestJSON)
            let browserSetup = try await makeWorkerSetup(id: "mixed_bsetup", manifest: browserManifestJSON)
            let workerSub = try await makeSubmission(id: "mixed_wsub", setupID: (try workerSetup.requireID()))
            let browserSub = try await makeSubmission(id: "mixed_bsub", setupID: (try browserSetup.requireID()))

            let path = "/api/v1/worker/request"

            // First poll — claims the student submission (submitted first by sort order).
            let body1 = try workerRequestBody(workerID: "w1")
            var firstJobID: String?
            try await app.asyncTest(
                .POST, path,
                beforeRequest: { req in
                    req.headers = workerHeaders(method: .POST, path: path, body: body1)
                    req.body = body1
                },
                afterResponse: { res in
                    #expect(res.status == .ok)
                    firstJobID = try res.content.decode(Job.self).submissionID
                })

            // Second poll — claims the remaining submission.
            let body2 = try workerRequestBody(workerID: "w2")
            var secondJobID: String?
            try await app.asyncTest(
                .POST, path,
                beforeRequest: { req in
                    req.headers = workerHeaders(method: .POST, path: path, body: body2)
                    req.body = body2
                },
                afterResponse: { res in
                    #expect(res.status == .ok)
                    secondJobID = try res.content.decode(Job.self).submissionID
                })

            // Both submissions should be claimed, each by a different worker.
            let allIDs = Set([firstJobID, secondJobID].compactMap(\.self))
            #expect(allIDs.count == 2, "Both submissions must be claimed exactly once")
            #expect(allIDs.contains((try workerSub.requireID())))
            #expect(allIDs.contains((try browserSub.requireID())))

            // Third poll — nothing left.
            let body3 = try workerRequestBody(workerID: "w3")
            try await app.asyncTest(
                .POST, path,
                beforeRequest: { req in
                    req.headers = workerHeaders(method: .POST, path: path, body: body3)
                    req.body = body3
                },
                afterResponse: { res in
                    #expect(res.status == .noContent, "Queue must be empty after both submissions are claimed")
                })

        }
    }

    @Test func requestJob_pendingValidation_returnsJob() async throws {
        try await withApp(app) { _ in
            // Validation submissions are always worker-mode regardless of manifest gradingMode
            let setup = try await makeWorkerSetup(id: "vsetup_01", manifest: workerManifestJSON)
            let sub = try await makeSubmission(
                id: "vsub_01", setupID: (try setup.requireID()),
                kind: APISubmission.Kind.validation)

            let path = "/api/v1/worker/request"
            let body = try workerRequestBody(workerID: "w2")
            try await app.asyncTest(
                .POST, path,
                beforeRequest: { req in
                    req.headers = workerHeaders(method: .POST, path: path, body: body)
                    req.body = body
                },
                afterResponse: { res in
                    #expect(res.status == .ok)
                    let job = try res.content.decode(Job.self)
                    #expect(job.submissionID == sub.id)
                })

        }
    }

    @Test func requestJob_studentPreferredOverValidation() async throws {
        try await withApp(app) { _ in
            // Worker-mode student submission should be returned before a validation submission
            let setup = try await makeWorkerSetup(id: "psetup_01", manifest: workerManifestJSON)
            let student = try await makeSubmission(
                id: "psub_student", setupID: (try setup.requireID()),
                kind: APISubmission.Kind.student)
            _ = try await makeSubmission(
                id: "psub_val", setupID: (try setup.requireID()),
                kind: APISubmission.Kind.validation)

            let path = "/api/v1/worker/request"
            let body = try workerRequestBody(workerID: "w3")
            try await app.asyncTest(
                .POST, path,
                beforeRequest: { req in
                    req.headers = workerHeaders(method: .POST, path: path, body: body)
                    req.body = body
                },
                afterResponse: { res in
                    #expect(res.status == .ok)
                    let job = try res.content.decode(Job.self)
                    #expect(job.submissionID == student.id, "Student submission should be preferred over validation")
                })

        }
    }

    @Test func requestJob_concurrentClaims_onlyOneSucceeds() async throws {
        try await withApp(app) { _ in
            // One pending submission; two workers race to claim it.
            // The transaction in requestJob must ensure only one succeeds.
            let setup = try await makeWorkerSetup(id: "cc_setup", manifest: workerManifestJSON)
            _ = try await makeSubmission(id: "cc_sub", setupID: (try setup.requireID()))

            let path = "/api/v1/worker/request"
            let secret = workerSecret  // String — Sendable
            let testApp = app  // Application — Sendable

            var responses: [TestResponse] = []
            try await withThrowingTaskGroup(of: TestResponse.self) { group in
                for workerID in ["w1", "w2"] {
                    // Compute per-worker values outside the task so the closure
                    // captures only Sendable types and avoids capturing `self`.
                    let body = try self.workerRequestBody(workerID: workerID)
                    let headers = workerHMACHeaders(
                        method: .POST, path: path,
                        body: body, workerSecret: secret)
                    group.addTask {
                        try await testApp.asyncSendRequest(.POST, path) { req in
                            req.headers = headers
                            req.body = body
                        }
                    }
                }
                for try await response in group {
                    responses.append(response)
                }
            }

            #expect(responses.count == 2)
            let statuses = responses.map(\.status)
            #expect(statuses.contains(.ok), "One worker must claim the job")
            #expect(statuses.contains(.noContent), "The other worker must find nothing")

            // The submission must be owned by exactly one worker.
            let updated = try await APISubmission.find("cc_sub", on: app.db)
            #expect(updated?.status == "assigned")
            #expect(updated?.workerID != nil)

        }
    }

    @Test func requestJob_freshSubmissionClaimedAheadOfOlderRetest() async throws {
        try await withApp(app) { _ in
            // Even when a retest has an older submittedAt, a fresh student
            // submission must be claimed first so manifest-revision sweeps
            // can't starve active students (#427).
            let setup = try await makeWorkerSetup(id: "prio_setup", manifest: workerManifestJSON)

            let now = Date()
            let earlier = now.addingTimeInterval(-3600)
            let later = now.addingTimeInterval(-60)

            // Retest with the OLDER submittedAt (would win under pure FIFO).
            let retest = try await makeSubmission(id: "prio_retest", setupID: (try setup.requireID()))
            retest.submittedAt = earlier
            retest.retestedAt = now
            try await retest.save(on: app.db)

            // Fresh submission with a NEWER submittedAt — should still be claimed first.
            let fresh = try await makeSubmission(id: "prio_fresh", setupID: (try setup.requireID()))
            fresh.submittedAt = later
            try await fresh.save(on: app.db)

            let path = "/api/v1/worker/request"
            let body1 = try workerRequestBody(workerID: "w1")
            try await app.asyncTest(
                .POST, path,
                beforeRequest: { req in
                    req.headers = workerHeaders(method: .POST, path: path, body: body1)
                    req.body = body1
                },
                afterResponse: { res in
                    #expect(res.status == .ok)
                    let job = try res.content.decode(Job.self)
                    #expect(
                        job.submissionID == fresh.id,
                        "Fresh submission must be claimed before retest, regardless of submittedAt order")
                })

            // Second poll should now drain the retest.
            let body2 = try workerRequestBody(workerID: "w2")
            try await app.asyncTest(
                .POST, path,
                beforeRequest: { req in
                    req.headers = workerHeaders(method: .POST, path: path, body: body2)
                    req.body = body2
                },
                afterResponse: { res in
                    #expect(res.status == .ok)
                    let job = try res.content.decode(Job.self)
                    #expect(job.submissionID == retest.id, "Retest must be claimed once fresh work has drained")
                })

        }
    }

    @Test func requestJob_amongRetests_oldestSubmittedAtFirst() async throws {
        try await withApp(app) { _ in
            // With no fresh work, retests drain in submittedAt order (oldest first).
            let setup = try await makeWorkerSetup(id: "rprio_setup", manifest: workerManifestJSON)

            let now = Date()
            let earlier = now.addingTimeInterval(-3600)
            let later = now.addingTimeInterval(-60)

            let olderRetest = try await makeSubmission(id: "rprio_r1", setupID: (try setup.requireID()))
            olderRetest.submittedAt = earlier
            olderRetest.retestedAt = now
            try await olderRetest.save(on: app.db)

            let newerRetest = try await makeSubmission(id: "rprio_r2", setupID: (try setup.requireID()))
            newerRetest.submittedAt = later
            newerRetest.retestedAt = now
            try await newerRetest.save(on: app.db)

            let path = "/api/v1/worker/request"
            let body = try workerRequestBody(workerID: "w1")
            try await app.asyncTest(
                .POST, path,
                beforeRequest: { req in
                    req.headers = workerHeaders(method: .POST, path: path, body: body)
                    req.body = body
                },
                afterResponse: { res in
                    #expect(res.status == .ok)
                    let job = try res.content.decode(Job.self)
                    #expect(
                        job.submissionID == olderRetest.id,
                        "Among retests with no fresh work, oldest submittedAt is claimed first")
                })

        }
    }

    // MARK: - GET /api/v1/worker/submissions/:id/download

    @Test func downloadSubmission_existingFile_returns200() async throws {
        try await withApp(app) { _ in
            let setup = try await makeWorkerSetup(id: "dlsetup_01", manifest: workerManifestJSON)
            let sub = try await makeSubmission(id: "dlsub_01", setupID: (try setup.requireID()))

            let path = "/api/v1/worker/submissions/\((try sub.requireID()))/download"
            try await app.asyncTest(
                .GET, path,
                beforeRequest: { req in
                    req.headers = workerHeaders(method: .GET, path: path)
                },
                afterResponse: { res in
                    #expect(res.status == .ok)
                })

        }
    }

    @Test func downloadSubmission_notFound_returns404() async throws {
        try await withApp(app) { _ in
            let path = "/api/v1/worker/submissions/nonexistent/download"
            try await app.asyncTest(
                .GET, path,
                beforeRequest: { req in
                    req.headers = workerHeaders(method: .GET, path: path)
                },
                afterResponse: { res in
                    #expect(res.status == .notFound)
                })

        }
    }

    // A reference-solution (validation) notebook carrying `{{name}}`
    // personalization placeholders is substituted ONCE at enqueue
    // (`materializeValidationGrading`) into a `<zipPath>.grading` sidecar; the
    // download route then streams that sidecar verbatim (no eval on the hot
    // path). These tests drive `materializeValidationGrading` directly and
    // assert the download route is pure I/O.
    private let substManifestJSON = """
        {"schemaVersion":1,"testSuites":[{"tier":"public","script":"test.sh"}],"timeLimitSeconds":10,\
        "globalVariables":[{"name":"answer","value":"ck_subst_marker"}]}
        """

    private func makeNotebookSubmission(
        id: String, setupID: String, kind: String, source: String, userID: UUID? = nil
    ) async throws -> APISubmission {
        let nbURL = URL(fileURLWithPath: app.submissionsDirectory)
            .appendingPathComponent("\(id).ipynb")
        let notebook = """
            {"nbformat":4,"nbformat_minor":5,"metadata":{},"cells":[\
            {"cell_type":"code","metadata":{},"execution_count":null,"outputs":[],"source":\(
                String(data: try JSONEncoder().encode(source), encoding: .utf8) ?? "\"\"")}]}
            """
        try Data(notebook.utf8).write(to: nbURL)
        let sub = APISubmission(
            id: id, testSetupID: setupID, zipPath: nbURL.path,
            attemptNumber: 1, status: "pending",
            filename: "solution.ipynb", userID: userID, kind: kind)
        try await sub.save(on: app.db)
        return sub
    }

    @Test func materializeValidation_writesSidecar_andDownloadStreamsIt() async throws {
        try await withApp(app) { _ in
            let setup = try await makeWorkerSetup(id: "subst_setup_01", manifest: substManifestJSON)
            let setupID = try setup.requireID()
            let sub = try await self.makeNotebookSubmission(
                id: "subst_val_01", setupID: setupID,
                kind: APISubmission.Kind.validation, source: "x = {{answer}}")

            // Substitution happens at enqueue, NOT on the download hot path.
            let template = try Data(contentsOf: URL(fileURLWithPath: sub.zipPath))
            _ = await materializeValidationGrading(
                submission: sub, setupID: setupID, templateNotebookData: template,
                testSetupsDirectory: self.app.testSetupsDirectory, on: self.app.db)

            // The cache record is stamped on the row.
            #expect(sub.materializationJSON != nil)

            let path = "/api/v1/worker/submissions/subst_val_01/download"
            try await self.app.asyncTest(
                .GET, path,
                beforeRequest: { req in req.headers = self.workerHeaders(method: .GET, path: path) },
                afterResponse: { res in
                    #expect(res.status == .ok)
                    #expect(res.body.string.contains("ck_subst_marker"))
                    #expect(!res.body.string.contains("{{answer}}"))
                })
        }
    }

    @Test func downloadValidation_noSidecar_streamsTemplateVerbatim() async throws {
        // Without materialization there is no sidecar, so the download route
        // streams the stored template verbatim — pure I/O, never substituting
        // on this path (so it can't trip the runner's download timeout).
        try await withApp(app) { _ in
            let setup = try await makeWorkerSetup(id: "subst_setup_03", manifest: substManifestJSON)
            _ = try await self.makeNotebookSubmission(
                id: "subst_val_03", setupID: (try setup.requireID()),
                kind: APISubmission.Kind.validation, source: "x = {{answer}}")

            let path = "/api/v1/worker/submissions/subst_val_03/download"
            try await self.app.asyncTest(
                .GET, path,
                beforeRequest: { req in req.headers = self.workerHeaders(method: .GET, path: path) },
                afterResponse: { res in
                    #expect(res.status == .ok)
                    #expect(res.body.string.contains("{{answer}}"))
                })
        }
    }

    @Test func downloadSubmission_studentNotebook_leavesPlaceholdersVerbatim() async throws {
        // Student submissions are already-substituted working copies, so the
        // download path must NOT re-process them.
        try await withApp(app) { _ in
            let setup = try await makeWorkerSetup(id: "subst_setup_02", manifest: substManifestJSON)
            _ = try await self.makeNotebookSubmission(
                id: "subst_stu_01", setupID: (try setup.requireID()),
                kind: APISubmission.Kind.student, source: "x = {{answer}}")

            let path = "/api/v1/worker/submissions/subst_stu_01/download"
            try await self.app.asyncTest(
                .GET, path,
                beforeRequest: { req in req.headers = self.workerHeaders(method: .GET, path: path) },
                afterResponse: { res in
                    #expect(res.status == .ok)
                    #expect(res.body.string.contains("{{answer}}"))
                })
        }
    }

    // The gap #869 missed: a per-student `=` EXPRESSION in the solution (not a
    // literal) must resolve at enqueue and land in the grading sidecar — with
    // the same seed feeding `_ck_inputs.py`. Requires a real seed (→ user +
    // assignment) and `python3`.
    @Test(.requiresPython3) func materializeValidation_resolvesExpressionForSeed() async throws {
        try await withApp(app) { _ in
            let manifest = """
                {"schemaVersion":1,"testSuites":[{"tier":"public","script":"test.sh"}],\
                "timeLimitSeconds":10,\
                "globalExpressions":[{"name":"shift","expression":"1 + seed % 25"}]}
                """
            let setup = try await makeWorkerSetup(id: "subst_setup_expr", manifest: manifest)
            let setupID = try setup.requireID()
            _ = try await self.makeAssignment(setupID: setupID)
            let user = APIUser(username: "ck_val_user", passwordHash: "x", role: "student")
            try await user.save(on: self.app.db)

            let sub = try await self.makeNotebookSubmission(
                id: "subst_val_expr", setupID: setupID,
                kind: APISubmission.Kind.validation, source: "shift = {{shift}}",
                userID: try user.requireID())

            let template = try Data(contentsOf: URL(fileURLWithPath: sub.zipPath))
            _ = await materializeValidationGrading(
                submission: sub, setupID: setupID, templateNotebookData: template,
                testSetupsDirectory: self.app.testSetupsDirectory, on: self.app.db)

            // Sidecar carries the resolved int, not the raw placeholder.
            let sidecar = sub.zipPath + ".grading"
            let body = try String(contentsOf: URL(fileURLWithPath: sidecar), encoding: .utf8)
            #expect(!body.contains("{{shift}}"))
            #expect(body.range(of: #"shift = \d+"#, options: .regularExpression) != nil)

            // The same value is cached for _ck_inputs.py, keyed to one seed.
            let materialization = try #require(sub.decodedMaterialization())
            #expect(materialization.seedHex != nil)
            #expect(materialization.inputs["shift"] != nil)
        }
    }

    // MARK: - GET /api/v1/worker/testsetups/:id/download

    @Test func downloadTestSetup_existingFile_returns200() async throws {
        try await withApp(app) { _ in
            let setup = try await makeWorkerSetup(id: "dlts_01", manifest: workerManifestJSON)

            let path = "/api/v1/worker/testsetups/\((try setup.requireID()))/download"
            try await app.asyncTest(
                .GET, path,
                beforeRequest: { req in
                    req.headers = workerHeaders(method: .GET, path: path)
                },
                afterResponse: { res in
                    #expect(res.status == .ok)
                })

        }
    }

    @Test func downloadTestSetup_notFound_returns404() async throws {
        try await withApp(app) { _ in
            let path = "/api/v1/worker/testsetups/nonexistent/download"
            try await app.asyncTest(
                .GET, path,
                beforeRequest: { req in
                    req.headers = workerHeaders(method: .GET, path: path)
                },
                afterResponse: { res in
                    #expect(res.status == .notFound)
                })

        }
    }

    // MARK: - Class-activity match jobs (docs/class-activities.md)

    private let opponentManifestJSON = """
        {"schemaVersion":1,"testSuites":[{"tier":"public","script":"match.sh"}],"timeLimitSeconds":10,"activity":{"kind":"beatTheInstructor","opponentFile":"bot.py"}}
        """

    private func profile(capabilities: [String]) -> RunnerCapabilityProfile {
        RunnerCapabilityProfile(
            platform: "linux", architecture: "x86_64",
            languageVersions: [], capabilities: capabilities.map { RunnerCapability(name: $0) })
    }

    /// The served job carries the opponent — file and a seed derived from the
    /// submission — while the sanitized manifest carries no activity block.
    @Test func requestJob_matchActivity_carriesTheOpponentOnTheJob() async throws {
        try await withApp(app) { _ in
            let setup = try await makeWorkerSetup(id: "wsetup_match", manifest: opponentManifestJSON)
            let sub = try await makeSubmission(id: "wsub_match", setupID: (try setup.requireID()))

            let path = "/api/v1/worker/request"
            let body = try workerRequestBody(
                workerID: "w-match", profile: profile(capabilities: [RunnerCapability.activityMatch.name]))
            try await app.asyncTest(
                .POST, path,
                beforeRequest: { req in
                    req.headers = workerHeaders(method: .POST, path: path, body: body)
                    req.body = body
                },
                afterResponse: { res in
                    #expect(res.status == .ok)
                    let job = try res.content.decode(Job.self)
                    #expect(job.submissionID == sub.id)
                    let opponent = try #require(job.opponent)
                    #expect(opponent.supportFile == "bot.py")
                    #expect(
                        opponent.matchSeed
                            == JobOpponent.matchSeed(
                                submissionID: try #require(sub.id),
                                opponentIdentity: JobOpponent.supportFileIdentity("bot.py")))
                    // `RunnerManifest` has no `activity` field, so check the wire.
                    let wire = try #require(
                        try JSONSerialization.jsonObject(with: Data(res.body.string.utf8)) as? [String: Any])
                    let wireManifest = try #require(wire["manifest"] as? [String: Any])
                    #expect(wireManifest["activity"] == nil)
                })
        }
    }

    /// Neither an ordinary assignment nor a bot kind with no file chosen
    /// carries an opponent: the second is the slice-1 path, unchanged.
    @Test(arguments: [
        #"{"schemaVersion":1,"testSuites":[{"tier":"public","script":"test.sh"}],"timeLimitSeconds":10}"#,
        #"{"schemaVersion":1,"testSuites":[{"tier":"public","script":"match.sh"}],"timeLimitSeconds":10,"activity":{"kind":"beatTheInstructor"}}"#,
    ])
    func requestJob_withoutAChosenOpponent_carriesNoOpponent(manifestJSON: String) async throws {
        try await withApp(app) { _ in
            let setup = try await makeWorkerSetup(id: "wsetup_plain", manifest: manifestJSON)
            _ = try await makeSubmission(id: "wsub_plain", setupID: (try setup.requireID()))

            let path = "/api/v1/worker/request"
            let body = try workerRequestBody(workerID: "w-plain")
            try await app.asyncTest(
                .POST, path,
                beforeRequest: { req in
                    req.headers = workerHeaders(method: .POST, path: path, body: body)
                    req.body = body
                },
                afterResponse: { res in
                    #expect(res.status == .ok)
                    let job = try res.content.decode(Job.self)
                    #expect(job.opponent == nil)
                })
        }
    }

    /// A runner whose profile lacks `activity-match` never claims a match job
    /// (it would grade the bot match with no bot); the job waits for one that
    /// advertises it.
    @Test func requestJob_matchActivity_waitsForARunnerThatCanStageTheOpponent() async throws {
        try await withApp(app) { _ in
            let setup = try await makeWorkerSetup(id: "wsetup_gate", manifest: opponentManifestJSON)
            let sub = try await makeSubmission(id: "wsub_gate", setupID: (try setup.requireID()))

            let path = "/api/v1/worker/request"
            let oldBody = try workerRequestBody(
                workerID: "w-old", profile: profile(capabilities: ["shell-bash"]))
            try await app.asyncTest(
                .POST, path,
                beforeRequest: { req in
                    req.headers = workerHeaders(method: .POST, path: path, body: oldBody)
                    req.body = oldBody
                },
                afterResponse: { res in
                    #expect(res.status == .noContent, "an old build must not claim a match job")
                })
            let stillPending = try await APISubmission.find(sub.id, on: app.db)
            #expect(stillPending?.status == "pending")

            let newBody = try workerRequestBody(
                workerID: "w-new", profile: profile(capabilities: [RunnerCapability.activityMatch.name]))
            try await app.asyncTest(
                .POST, path,
                beforeRequest: { req in
                    req.headers = workerHeaders(method: .POST, path: path, body: newBody)
                    req.body = newBody
                },
                afterResponse: { res in
                    #expect(res.status == .ok)
                    let job = try res.content.decode(Job.self)
                    #expect(job.submissionID == sub.id)
                })
            let claimed = try await APISubmission.find(sub.id, on: app.db)
            #expect(claimed?.workerID == "w-new")
        }
    }

    // MARK: - King of the hill (docs/class-activities.md, slice 3)

    private let hillManifestJSON = """
        {"schemaVersion":1,"testSuites":[{"tier":"public","script":"match.sh"}],"timeLimitSeconds":10,"activity":{"kind":"kingOfTheHill","opponentFile":"bot.py"}}
        """

    private func hillProfile() -> RunnerCapabilityProfile {
        profile(capabilities: [RunnerCapability.activityMatch.name, RunnerCapability.activityOpponentSubmission.name])
    }

    private func requestJob(workerID: String, profile: RunnerCapabilityProfile?) async throws -> Job? {
        let path = "/api/v1/worker/request"
        let body = try workerRequestBody(workerID: workerID, profile: profile)
        var job: Job?
        try await app.asyncTest(
            .POST, path,
            beforeRequest: { req in
                req.headers = workerHeaders(method: .POST, path: path, body: body)
                req.body = body
            },
            afterResponse: { res in
                if res.status == .ok { job = try res.content.decode(Job.self) }
            })
        return job
    }

    /// With nobody on the hill the challenger plays the bot, and the claim
    /// opens the match row the result path will complete.
    @Test func requestJob_hill_playsTheBotUntilAStudentHoldsIt() async throws {
        try await withApp(app) { _ in
            let setup = try await makeWorkerSetup(id: "wsetup_hill1", manifest: hillManifestJSON)
            let sub = try await makeSubmission(id: "wsub_hill1", setupID: (try setup.requireID()))
            let job = try #require(try await requestJob(workerID: "w-hill", profile: hillProfile()))
            #expect(job.submissionID == sub.id)
            let opponent = try #require(job.opponent)
            #expect(opponent.supportFile == "bot.py")
            #expect(!opponent.stagesASubmission)
            let row = try #require(
                try await APIMatchResult.query(on: app.db).filter(\.$submissionID == "wsub_hill1").first())
            #expect(row.opponentIdentity == JobOpponent.supportFileIdentity("bot.py"))
            #expect(row.completedAt == nil)
            #expect(row.seed == opponent.matchSeed)
        }
    }

    /// With a champion, the challenger's job carries the champion's
    /// submission — its download URL and filename — and never the bot.
    @Test func requestJob_hill_carriesTheChampionsSubmission() async throws {
        try await withApp(app) { _ in
            let setup = try await makeWorkerSetup(id: "wsetup_hill2", manifest: hillManifestJSON)
            let champ = try await makeSubmission(id: "wsub_champ", setupID: (try setup.requireID()), status: "complete")
            champ.filename = "strategy.py"
            try await champ.save(on: app.db)
            let holder = try await makeTestUser(on: app, username: "hill_holder", role: "student")
            try await APIActivityChampion(
                testSetupID: try setup.requireID(), userID: try holder.requireID(),
                submissionID: "wsub_champ", crownedAt: Date()
            ).save(on: app.db)
            let sub = try await makeSubmission(id: "wsub_hill2", setupID: (try setup.requireID()))

            let job = try #require(try await requestJob(workerID: "w-hill2", profile: hillProfile()))
            #expect(job.submissionID == sub.id)
            let opponent = try #require(job.opponent)
            #expect(opponent.supportFile == nil)
            #expect(opponent.submissionID == "wsub_champ")
            #expect(opponent.submissionFilename == "strategy.py")
            #expect(opponent.submissionURL?.path == "/api/v1/worker/submissions/wsub_champ/download")
            #expect(
                opponent.matchSeed
                    == JobOpponent.matchSeed(
                        submissionID: "wsub_hill2", opponentIdentity: JobOpponent.submissionIdentity("wsub_champ")))
            let row = try #require(
                try await APIMatchResult.query(on: app.db).filter(\.$submissionID == "wsub_hill2").first())
            #expect(row.opponentSubmissionID == "wsub_champ")
        }
    }

    /// A slice-2 build (activity-match only) never claims a hill job.
    @Test func requestJob_hill_waitsForARunnerThatStagesSubmissions() async throws {
        try await withApp(app) { _ in
            let setup = try await makeWorkerSetup(id: "wsetup_hill3", manifest: hillManifestJSON)
            _ = try await makeSubmission(id: "wsub_hill3", setupID: (try setup.requireID()))
            let old = try await requestJob(
                workerID: "w-old-hill", profile: profile(capabilities: [RunnerCapability.activityMatch.name]))
            #expect(old == nil)
            let new = try await requestJob(workerID: "w-new-hill", profile: hillProfile())
            #expect(new?.submissionID == "wsub_hill3")
        }
    }

    // MARK: - Round robin (docs/class-activities.md, slice 4)

    private let robinManifestJSON = """
        {"schemaVersion":1,"testSuites":[{"tier":"public","script":"match.sh"}],"timeLimitSeconds":10,"activity":{"kind":"roundRobin","opponentFile":"bot.py"}}
        """

    private func robinProfile() -> RunnerCapabilityProfile {
        profile(capabilities: [
            RunnerCapability.activityMatch.name, RunnerCapability.activityOpponentSubmission.name,
            RunnerCapability.activityMatrix.name,
        ])
    }

    /// Enrolls a student in the setup's course with one complete submission.
    private func enrolClassmate(
        username: String, submissionID: String, setup: APITestSetup, filename: String
    ) async throws -> APISubmission {
        let mate = try await makeTestUser(on: app, username: username, role: "student")
        _ = try await makeTestEnrollment(on: app, userID: try mate.requireID(), courseID: setup.courseID)
        let sub = try await makeSubmission(id: submissionID, setupID: try setup.requireID(), status: "complete")
        sub.userID = try mate.requireID()
        sub.filename = filename
        try await sub.save(on: app.db)
        return sub
    }

    /// The served job carries every classmate's submission as an opponent,
    /// with a row opened per opponent, and no single `opponent`.
    @Test func requestJob_roundRobin_carriesEveryClassmate() async throws {
        try await withApp(app) { _ in
            let setup = try await makeWorkerSetup(id: "wsetup_robin1", manifest: robinManifestJSON)
            _ = try await enrolClassmate(
                username: "robin_b", submissionID: "wsub_robin_b", setup: setup, filename: "b.py")
            _ = try await enrolClassmate(
                username: "robin_c", submissionID: "wsub_robin_c", setup: setup, filename: "c.py")
            let challenger = try await makeTestUser(on: app, username: "robin_a", role: "student")
            _ = try await makeTestEnrollment(on: app, userID: try challenger.requireID(), courseID: setup.courseID)
            let sub = try await makeSubmission(id: "wsub_robin_a", setupID: try setup.requireID())
            sub.userID = try challenger.requireID()
            try await sub.save(on: app.db)

            let job = try #require(try await requestJob(workerID: "w-robin", profile: robinProfile()))
            #expect(job.submissionID == "wsub_robin_a")
            #expect(job.opponent == nil)
            let opponents = try #require(job.opponents)
            #expect(opponents.map(\.submissionID) == ["wsub_robin_b", "wsub_robin_c"])
            #expect(opponents.map(\.submissionFilename) == ["b.py", "c.py"])
            #expect(opponents.first?.submissionURL?.path == "/api/v1/worker/submissions/wsub_robin_b/download")
            #expect(
                opponents.first?.matchSeed
                    == JobOpponent.matchSeed(
                        submissionID: "wsub_robin_a", opponentIdentity: JobOpponent.submissionIdentity("wsub_robin_b")))
            let rows = try await APIMatchResult.query(on: app.db)
                .filter(\.$submissionID == "wsub_robin_a").sort(\.$opponentIdentity).all()
            #expect(rows.map(\.opponentSubmissionID) == ["wsub_robin_b", "wsub_robin_c"])
            #expect(rows.allSatisfy { $0.completedAt == nil })
        }
    }

    /// With no classmate yet, the first submitter plays the bot on the
    /// single-opponent path, so the first match still has a row.
    @Test func requestJob_roundRobin_playsTheBotUntilAClassmateSubmits() async throws {
        try await withApp(app) { _ in
            let setup = try await makeWorkerSetup(id: "wsetup_robin2", manifest: robinManifestJSON)
            _ = try await makeSubmission(id: "wsub_robin_first", setupID: try setup.requireID())
            let job = try #require(try await requestJob(workerID: "w-robin2", profile: robinProfile()))
            #expect(job.opponents == nil)
            let opponent = try #require(job.opponent)
            #expect(opponent.supportFile == "bot.py")
            let row = try #require(
                try await APIMatchResult.query(on: app.db).filter(\.$submissionID == "wsub_robin_first").first())
            #expect(row.opponentIdentity == JobOpponent.supportFileIdentity("bot.py"))
        }
    }

    // MARK: - Tournament (docs/class-activities.md, slice 5)

    private let tournamentManifestJSON = """
        {"schemaVersion":1,"testSuites":[{"tier":"public","script":"match.sh"}],"timeLimitSeconds":10,"activity":{"kind":"elimination","opponentFile":"bot.py"}}
        """

    /// A tournament match job carries the paired entrant's snapshotted
    /// submission on the hill's single-opponent contract, with its row
    /// opened under the round — claimable by a hill-capable build.
    @Test func requestJob_tournament_carriesThePairedEntrant() async throws {
        try await withApp(app) { _ in
            let setup = try await makeWorkerSetup(id: "wsetup_cup", manifest: tournamentManifestJSON)
            _ = try await enrolClassmate(username: "cup_a", submissionID: "wsub_cup_a", setup: setup, filename: "a.py")
            _ = try await enrolClassmate(username: "cup_b", submissionID: "wsub_cup_b", setup: setup, filename: "b.py")
            let run = try await startTournament(setup: setup, schedule: .bracket, startedBy: nil, on: app.db)
            #expect(run.entrants.count == 2)

            let job = try #require(try await requestJob(workerID: "w-cup", profile: hillProfile()))
            let match = try #require(try await APISubmission.find(job.submissionID, on: app.db))
            #expect(match.kind == APISubmission.Kind.tournamentMatch)
            #expect(job.opponents == nil)
            let opponent = try #require(job.opponent)
            #expect(opponent.submissionID == "wsub_cup_b")
            #expect(opponent.submissionFilename == "b.py")
            #expect(opponent.submissionURL?.path == "/api/v1/worker/submissions/wsub_cup_b/download")
            let row = try #require(
                try await APIMatchResult.query(on: app.db).filter(\.$submissionID == job.submissionID).first())
            #expect(row.round == 1)
            #expect(row.opponentSubmissionID == "wsub_cup_b")
            #expect(row.seed == opponent.matchSeed)
            // Nothing else is pending.
            #expect(try await requestJob(workerID: "w-cup-2", profile: hillProfile()) == nil)
        }
    }

    /// A student's own submission on a tournament assignment plays the
    /// bundled bot as practice, with no row, and never a classmate.
    @Test func requestJob_tournament_aStudentSubmissionPlaysTheBot() async throws {
        try await withApp(app) { _ in
            let setup = try await makeWorkerSetup(id: "wsetup_cup2", manifest: tournamentManifestJSON)
            _ = try await makeSubmission(id: "wsub_cup_practice", setupID: try setup.requireID())
            let job = try #require(try await requestJob(workerID: "w-cup3", profile: hillProfile()))
            #expect(job.submissionID == "wsub_cup_practice")
            let opponent = try #require(job.opponent)
            #expect(opponent.supportFile == "bot.py")
            #expect(!opponent.stagesASubmission)
            #expect(
                try await APIMatchResult.query(on: app.db).filter(\.$submissionID == "wsub_cup_practice").count() == 0)
        }
    }

    /// A slice-3 build (hill-capable, no matrix) never claims a round-robin job.
    @Test func requestJob_roundRobin_waitsForARunnerThatRunsAMatrix() async throws {
        try await withApp(app) { _ in
            let setup = try await makeWorkerSetup(id: "wsetup_robin3", manifest: robinManifestJSON)
            _ = try await makeSubmission(id: "wsub_robin3", setupID: try setup.requireID())
            let old = try await requestJob(workerID: "w-old-robin", profile: hillProfile())
            #expect(old == nil)
            let new = try await requestJob(workerID: "w-new-robin", profile: robinProfile())
            #expect(new?.submissionID == "wsub_robin3")
        }
    }

    // MARK: - A validation run plays practice (#2188)

    /// A validation run on a round robin plays the bundled bot, never the
    /// class, and opens no match row.
    @Test func requestJob_roundRobin_validationPlaysTheBotNotTheClass() async throws {
        try await withApp(app) { _ in
            let setup = try await makeWorkerSetup(id: "wsetup_robin_val", manifest: robinManifestJSON)
            _ = try await enrolClassmate(
                username: "robin_val_b", submissionID: "wsub_robin_val_b", setup: setup, filename: "b.py")
            _ = try await makeSubmission(
                id: "wsub_robin_val", setupID: try setup.requireID(), kind: APISubmission.Kind.validation)

            let job = try #require(try await requestJob(workerID: "w-robin-val", profile: robinProfile()))
            #expect(job.submissionID == "wsub_robin_val")
            #expect(job.opponents == nil)
            let opponent = try #require(job.opponent)
            #expect(opponent.supportFile == "bot.py")
            #expect(!opponent.stagesASubmission)
            let rows = try await APIMatchResult.query(on: app.db).filter(\.$submissionID == "wsub_robin_val").all()
            #expect(rows.isEmpty)
        }
    }

    /// A validation run on a hill plays the bot even while a student holds
    /// the hill, and opens no match row.
    @Test func requestJob_hill_validationPlaysTheBotNotTheChampion() async throws {
        try await withApp(app) { _ in
            let setup = try await makeWorkerSetup(id: "wsetup_hill_val", manifest: hillManifestJSON)
            _ = try await makeSubmission(id: "wsub_champ_val", setupID: try setup.requireID(), status: "complete")
            let holder = try await makeTestUser(on: app, username: "hill_val_holder", role: "student")
            try await APIActivityChampion(
                testSetupID: try setup.requireID(), userID: try holder.requireID(),
                submissionID: "wsub_champ_val", crownedAt: Date()
            ).save(on: app.db)
            _ = try await makeSubmission(
                id: "wsub_hill_val", setupID: try setup.requireID(), kind: APISubmission.Kind.validation)

            let job = try #require(try await requestJob(workerID: "w-hill-val", profile: hillProfile()))
            #expect(job.submissionID == "wsub_hill_val")
            let opponent = try #require(job.opponent)
            #expect(opponent.supportFile == "bot.py")
            #expect(opponent.submissionID == nil)
            let rows = try await APIMatchResult.query(on: app.db).filter(\.$submissionID == "wsub_hill_val").all()
            #expect(rows.isEmpty)
        }
    }
}

// MARK: - Runner-facing paths the other worker suites leave out

@Suite(.serialized, .timeLimit(.minutes(3))) struct RunnerFacingRouteTests {

    // MARK: - Worker ID conflicts

    /// A second host that polls with a workerID an active runner holds gets
    /// 409, claims nothing, and does not take over the activity entry. The
    /// first host's own re-poll is a restart, not a conflict, and claims.
    @Test func aWorkerIDHeldByAnotherHostIsRefusedAndClaimsNothing() async throws {
        try await rfgWithApp { app in
            #expect(try await rfgPoll(app, workerID: "shared-id", hostname: "host-a.local").status == .noContent)

            let setup = try await rfgSetup(app, id: "rfg_conflict")
            let submission = try await rfgSubmission(app, id: "rfg_conflict_sub", setupID: try setup.requireID())

            let refused = try await rfgPoll(app, workerID: "shared-id", hostname: "host-b.local")
            #expect(refused.status == .conflict)
            let message = try refused.content.decode(RFGErrorBody.self).error
            #expect(message.contains("\"shared-id\""))
            #expect(message.contains("--worker-id"))

            let untouched = try #require(try await APISubmission.find(try submission.requireID(), on: app.db))
            #expect(untouched.status == SubmissionStatus.pending.rawValue)
            #expect(untouched.workerID == nil)
            let entry = try #require(await app.workerActivityStore.snapshot(for: "shared-id"))
            #expect(entry.hostname == "host-a.local")

            let restarted = try await rfgPoll(app, workerID: "shared-id", hostname: "host-a.local")
            #expect(restarted.status == .ok)
            let claimed = try #require(try await APISubmission.find(try submission.requireID(), on: app.db))
            #expect(claimed.status == SubmissionStatus.assigned.rawValue)
            #expect(claimed.workerID == "shared-id")
        }
    }

    // MARK: - Language gate, end to end

    /// A runner whose profile lacks the declared language leaves the job
    /// pending. A runner that advertises it claims the job.
    @Test func theLanguageGateLeavesTheJobForARunnerThatHasTheLanguage() async throws {
        try await rfgWithApp { app in
            let manifest = """
                {"schemaVersion":1,"gradingMode":"worker","language":"octave","languageDeclared":true,\
                "requiredFiles":[],"testSuites":[{"tier":"public","script":"test.sh"}],"timeLimitSeconds":10}
                """
            let setup = try await rfgSetup(app, id: "rfg_octave", manifest: manifest)
            let submission = try await rfgSubmission(app, id: "rfg_octave_sub", setupID: try setup.requireID())

            let refused = try await rfgPoll(
                app, workerID: "python-only", hostname: "python-only.local",
                profile: rfgProfile(languages: ["python"]))
            #expect(refused.status == .noContent)
            let pending = try #require(try await APISubmission.find(try submission.requireID(), on: app.db))
            #expect(pending.status == SubmissionStatus.pending.rawValue)
            #expect(pending.workerID == nil)

            let admitted = try await rfgPoll(
                app, workerID: "has-octave", hostname: "has-octave.local",
                profile: rfgProfile(languages: ["python", "octave"]))
            #expect(admitted.status == .ok)
            let job = try admitted.content.decode(Job.self)
            #expect(job.submissionID == "rfg_octave_sub")
            #expect(job.language == .octave)
            let claimed = try #require(try await APISubmission.find(try submission.requireID(), on: app.db))
            #expect(claimed.status == SubmissionStatus.assigned.rawValue)
            #expect(claimed.workerID == "has-octave")
        }
    }

    // MARK: - Download URL base

    /// The configured worker base URL wins over every request header.
    @Test func theConfiguredWorkerBaseURLWinsOverTheRequestHeaders() async throws {
        let defaults = AppConfig.testDefaults()
        let config = AppConfig(
            auth: defaults.auth, oidc: defaults.oidc, security: defaults.security, scanMode: defaults.scanMode,
            database: defaults.database, lockout: defaults.lockout,
            workers: WorkerConfig(sharedSecret: nil, publicBaseURL: "https://grading.example.edu"),
            brightspace: defaults.brightspace, brightspaceApp: defaults.brightspaceApp,
            diagnostics: defaults.diagnostics, alerts: defaults.alerts, outboundProxy: defaults.outboundProxy,
            mcp: defaults.mcp, uwDates: defaults.uwDates)
        try await rfgWithApp(appConfig: config) { app in
            let setup = try await rfgSetup(app, id: "rfg_base")
            _ = try await rfgSubmission(app, id: "rfg_base_sub", setupID: try setup.requireID())

            let response = try await rfgPoll(
                app, workerID: "base-runner", hostname: "base-runner.local",
                extraHeaders: [("X-Forwarded-Host", "proxy.example.edu"), ("Host", "ignored.example")])
            #expect(response.status == .ok)
            let job = try response.content.decode(Job.self)
            #expect(
                job.submissionURL.absoluteString
                    == "https://grading.example.edu/api/v1/worker/submissions/rfg_base_sub/download")
            #expect(job.testSetupURL.absoluteString.hasPrefix("https://grading.example.edu/api/v1/worker/testsetups/"))
        }
    }

    /// With no configured base, the first comma-separated value of the
    /// forwarded headers wins, then the Host header. A forwarded host whose
    /// first value is blank counts as absent.
    @Test(arguments: [
        RFGHeaderCase(
            headers: [("X-Forwarded-Host", "proxy.example.edu, edge.internal"), ("X-Forwarded-Proto", "https, http")],
            expectedBase: "https://proxy.example.edu"),
        RFGHeaderCase(
            headers: [("X-Forwarded-Host", " , edge.internal"), ("Host", "runner-facing.example:8080")],
            expectedBase: "http://runner-facing.example:8080"),
        RFGHeaderCase(
            headers: [("Host", "runner-facing.example:8080"), ("X-Forwarded-Proto", "https")],
            expectedBase: "https://runner-facing.example:8080"),
    ])
    func theForwardedHeadersThenTheHostHeaderNameTheBase(_ testCase: RFGHeaderCase) async throws {
        try await rfgWithApp { app in
            let setup = try await rfgSetup(app, id: "rfg_fwd")
            _ = try await rfgSubmission(app, id: "rfg_fwd_sub", setupID: try setup.requireID())

            let response = try await rfgPoll(
                app, workerID: "fwd-runner", hostname: "fwd-runner.local", extraHeaders: testCase.headers)
            #expect(response.status == .ok)
            let job = try response.content.decode(Job.self)
            #expect(
                job.submissionURL.absoluteString
                    == "\(testCase.expectedBase)/api/v1/worker/submissions/rfg_fwd_sub/download")
        }
    }

    /// With no header at all, the base is the bind address, and a wildcard
    /// or blank bind address reads as localhost.
    @Test(arguments: ["0.0.0.0", "::", "  "])
    func aWildcardBindAddressReadsAsLocalhost(_ bindHost: String) async throws {
        try await rfgWithApp { app in
            app.http.server.configuration.hostname = bindHost
            app.http.server.configuration.port = 8_099
            let setup = try await rfgSetup(app, id: "rfg_bind")
            _ = try await rfgSubmission(app, id: "rfg_bind_sub", setupID: try setup.requireID())

            let response = try await rfgPoll(app, workerID: "bind-runner", hostname: "bind-runner.local")
            #expect(response.status == .ok)
            let job = try response.content.decode(Job.self)
            #expect(
                job.submissionURL.absoluteString
                    == "http://localhost:8099/api/v1/worker/submissions/rfg_bind_sub/download")
        }
    }

    /// A forwarded host that is not a valid URL authority fails the job
    /// payload with 500. The claim stays with the runner, so the stale-claim
    /// sweep can give the job to a runner again.
    @Test func aForwardedHostThatIsNoURLAuthorityFailsThePayload() async throws {
        try await rfgWithApp { app in
            let setup = try await rfgSetup(app, id: "rfg_badhost")
            let submission = try await rfgSubmission(app, id: "rfg_badhost_sub", setupID: try setup.requireID())

            let response = try await rfgPoll(
                app, workerID: "badhost-runner", hostname: "badhost-runner.local",
                extraHeaders: [("X-Forwarded-Host", "proxy.example.edu:notaport")])
            #expect(response.status == .internalServerError)
            let row = try #require(try await APISubmission.find(try submission.requireID(), on: app.db))
            #expect(row.status == SubmissionStatus.assigned.rawValue)
            #expect(row.workerID == "badhost-runner")
        }
    }

    // MARK: - Unsigned requests

    /// An unsigned heartbeat is refused and the runner is not recorded.
    @Test func anUnsignedHeartbeatIsRefusedAndRecordsNothing() async throws {
        try await rfgWithApp { app in
            let body = try rfgActivityBody(workerID: "unsigned-runner", hostname: "unsigned.local")
            let response = try await app.asyncSendRequest(.POST, "/api/v1/worker/heartbeat") { req in
                req.headers.contentType = .json
                req.body = body
            }
            #expect(response.status == .unauthorized)
            #expect(await app.workerActivityStore.snapshot(for: "unsigned-runner") == nil)
        }
    }

    /// A report signed with the wrong secret is refused before the claim
    /// check: no result row, and the row stays with its runner.
    @Test func aReportSignedWithTheWrongSecretStoresNothing() async throws {
        try await rfgWithApp { app in
            let setup = try await rfgSetup(app, id: "rfg_wrongsig")
            let submission = try await rfgSubmission(app, id: "rfg_wrongsig_sub", setupID: try setup.requireID())
            try await markClaimedForResultReport("rfg_wrongsig_sub", on: app.db)

            let body = try workerReportBody(rfgCollection(submissionID: "rfg_wrongsig_sub", setupID: "rfg_wrongsig"))
            let path = "/api/v1/worker/results"
            let headers = workerHMACHeaders(method: .POST, path: path, body: body, workerSecret: "not-the-secret")
            let response = try await app.asyncSendRequest(.POST, path) { req in
                req.headers = headers
                req.body = body
            }
            #expect(response.status == .unauthorized)
            #expect(try await APIResult.query(on: app.db).filter(\.$submissionID == "rfg_wrongsig_sub").count() == 0)
            let row = try #require(try await APISubmission.find(try submission.requireID(), on: app.db))
            #expect(row.status == SubmissionStatus.assigned.rawValue)
            #expect(row.workerID == "test-runner")
        }
    }

    // MARK: - Result kinds

    /// A class corpus run's report completes its coverage run with the
    /// earned fraction of the points.
    @Test func aClassCorpusReportCompletesItsCoverageRun() async throws {
        try await rfgWithApp { app in
            let setup = try await rfgSetup(app, id: "rfg_corpus")
            _ = try await rfgSubmission(
                app, id: "rfg_corpus_sub", setupID: try setup.requireID(), kind: APISubmission.Kind.classAggregate)
            try await markClaimedForResultReport("rfg_corpus_sub", on: app.db)
            let run = APIClassCoverageRun(testSetupID: "rfg_corpus", submissionID: "rfg_corpus_sub", contributors: [])
            try await run.save(on: app.db)

            let outcomes = [TestStatus.pass, .pass, .pass, .fail].enumerated().map { index, status in
                rfgOutcome(name: "case_\(index)", status: status)
            }
            let response = try await postWorkerReport(
                app, rfgCollection(submissionID: "rfg_corpus_sub", setupID: "rfg_corpus", outcomes: outcomes),
                workerSecret: rfgSecret)
            #expect(response.status == .ok)

            let landed = try #require(try await APIClassCoverageRun.find(try run.requireID(), on: app.db))
            #expect(landed.coverage == 0.75)
            #expect(landed.completedAt != nil)
            let submission = try #require(try await APISubmission.find("rfg_corpus_sub", on: app.db))
            #expect(submission.status == SubmissionStatus.complete.rawValue)
            #expect(try await APIResult.query(on: app.db).filter(\.$submissionID == "rfg_corpus_sub").count() == 1)
        }
    }

    /// A tournament match, a composite reference render and a composite
    /// spare record their effects best effort. With no backing row, the
    /// report still lands: one result row, and the submission completes.
    @Test(arguments: [
        APISubmission.Kind.tournamentMatch, APISubmission.Kind.compositeReference,
        APISubmission.Kind.compositeSpare,
    ])
    func aBestEffortKindLandsItsResultWithNoBackingRow(_ kind: String) async throws {
        try await rfgWithApp { app in
            let setup = try await rfgSetup(app, id: "rfg_kind")
            _ = try await rfgSubmission(app, id: "rfg_kind_sub", setupID: try setup.requireID(), kind: kind)
            try await markClaimedForResultReport("rfg_kind_sub", on: app.db)

            let response = try await postWorkerReport(
                app,
                rfgCollection(
                    submissionID: "rfg_kind_sub", setupID: "rfg_kind",
                    outcomes: [rfgOutcome(name: "match", status: .pass)]),
                workerSecret: rfgSecret)
            #expect(response.status == .ok)
            #expect(try response.content.decode(ReportResponse.self).received)

            let submission = try #require(try await APISubmission.find("rfg_kind_sub", on: app.db))
            #expect(submission.status == SubmissionStatus.complete.rawValue)
            #expect(try await APIResult.query(on: app.db).filter(\.$submissionID == "rfg_kind_sub").count() == 1)
        }
    }
}

// MARK: - A store that fails while the job payload is built

/// The job payload reads three per-student stores after the claim: the
/// assignment seed, the course seed and the dataset deal number. Each test
/// drops one store's table to make its read fail. The suite changes its
/// schema, so it is in `SchemaMutatingSuites` and gets a schema of its own.
@Suite(.serialized, .timeLimit(.minutes(3))) struct WorkerJobPayloadStoreFailureTests {

    /// A failed assignment seed read is logged, and the job goes out without
    /// a seed: an assignment with no personalization grades the same.
    @Test func anAssignmentSeedFailureStillHandsOutTheJobWithoutASeed() async throws {
        try await rfgWithApp { app in
            let submissionID = try await studentSubmission(
                app, tag: "aseed", datasets: [], dropping: APIAssignmentPersonalizationSeed.schema)

            let response = try await rfgPoll(app, workerID: "aseed-runner", hostname: "aseed-runner.local")
            #expect(response.status == .ok)
            let job = try response.content.decode(Job.self)
            #expect(job.submissionID == submissionID)
            #expect(job.assignmentSeed == nil)
        }
    }

    /// A failed course seed read fails the payload with 500. Grading on
    /// without the seed would grade rows the student never saw. The claim
    /// stays with the runner for the stale-claim sweep.
    @Test func aCourseSeedFailureFailsThePayload() async throws {
        try await rfgWithApp { app in
            let spec = DatasetSpec(
                file: "cases.csv", sampleSize: 5, source: DatasetSource(slug: "cases", version: 1), scope: .course)
            let submissionID = try await studentSubmission(
                app, tag: "cseed", datasets: [spec], dropping: APICoursePersonalizationSeed.schema)

            let response = try await rfgPoll(app, workerID: "cseed-runner", hostname: "cseed-runner.local")
            #expect(response.status == .internalServerError)
            try await expectClaimed(app, submissionID: submissionID, by: "cseed-runner")
        }
    }

    /// A failed deal number read fails the payload with 500. Grading on
    /// without it would grade the whole file, not the student's part.
    @Test func aDealNumberFailureFailsThePayload() async throws {
        try await rfgWithApp { app in
            let spec = DatasetSpec(file: "cases.csv", kind: .partition, partCount: 3)
            let submissionID = try await studentSubmission(
                app, tag: "deal", datasets: [spec], dropping: APIDatasetDeal.schema)

            let response = try await rfgPoll(app, workerID: "deal-runner", hostname: "deal-runner.local")
            #expect(response.status == .internalServerError)
            try await expectClaimed(app, submissionID: submissionID, by: "deal-runner")
        }
    }

    /// Saves an assignment with `datasets`, a student and a pending
    /// submission of theirs, then drops the table `dropping`.
    private func studentSubmission(
        _ app: Application, tag: String, datasets: [DatasetSpec], dropping table: String
    ) async throws -> String {
        var props = TestProperties(language: nil, datasets: datasets)
        props.gradingMode = .worker
        props.testSuites = [TestSuiteEntry(tier: .pub, script: "test.sh")]
        let scenario = try await TestScenario.make(
            on: app, code: "PSF_\(tag)", setupID: "psf_\(tag)", manifest: try encodeManifest(props))
        let studentID = try await scenario.enroll("psf_student_\(tag)", on: app)
        let submissionID = "psf_\(tag)_sub"
        try await makeTestSubmission(
            on: app, id: submissionID, setupID: scenario.setupID, userID: studentID,
            status: SubmissionStatus.pending.rawValue)
        try await app.db.schema(table).delete()
        return submissionID
    }

    private func expectClaimed(_ app: Application, submissionID: String, by workerID: String) async throws {
        let row = try #require(try await APISubmission.find(submissionID, on: app.db))
        #expect(row.status == SubmissionStatus.assigned.rawValue)
        #expect(row.workerID == workerID)
    }
}

// MARK: - Fixtures

private let rfgSecret = "runner-facing-gap-secret"

private let rfgWorkerManifest = """
    {"schemaVersion":1,"gradingMode":"worker","requiredFiles":[],\
    "testSuites":[{"tier":"public","script":"test.sh"}],"timeLimitSeconds":10}
    """

/// One header case for the base URL test.
struct RFGHeaderCase: Sendable, CustomTestStringConvertible {
    let headers: [(String, String)]
    let expectedBase: String

    var testDescription: String { expectedBase + " from " + headers.map(\.0).joined(separator: ", ") }
}

private struct RFGErrorBody: Decodable {
    let error: String
}

private func rfgWithApp(
    appConfig: AppConfig? = nil, _ body: (Application) async throws -> Void
) async throws {
    try await withTestApp(prefix: "chickadee-rfg", appConfig: appConfig) { app in
        await app.workerSecretStore.setRuntimeOverride(rfgSecret)
        try await body(app)
    }
}

private func rfgSetup(
    _ app: Application, id: String, manifest: String = rfgWorkerManifest
) async throws -> APITestSetup {
    let course = APICourse(code: "RFG_\(id)", name: "Runner-facing", enrollmentMode: .closed)
    try await course.save(on: app.db)
    return try await makeTestSetup(
        on: app, id: id, courseID: try course.requireID(), manifest: manifest, withNotebook: false)
}

@discardableResult
private func rfgSubmission(
    _ app: Application, id: String, setupID: String, kind: String = APISubmission.Kind.student,
    status: String = SubmissionStatus.pending.rawValue
) async throws -> APISubmission {
    let submission = APISubmission(
        id: id, testSetupID: setupID, zipPath: app.submissionsDirectory + "\(id).zip",
        attemptNumber: 1, status: status, filename: "submission.zip", userID: nil, kind: kind)
    try await submission.save(on: app.db)
    return submission
}

private func rfgProfile(languages: [String]) -> RunnerCapabilityProfile {
    RunnerCapabilityProfile(
        platform: "linux", architecture: "x86_64",
        languageVersions: languages.map { LanguageVersion(language: $0, version: "1.0") },
        capabilities: [])
}

private func rfgActivityBody(
    workerID: String, hostname: String, profile: RunnerCapabilityProfile? = nil
) throws -> ByteBuffer {
    let payload = WorkerActivityPayload(
        workerID: workerID, hostname: hostname, runnerVersion: "runner-tests/1.0",
        maxConcurrentJobs: 1, activeJobs: 0, profile: profile)
    return ByteBuffer(data: try JSONEncoder().encode(payload))
}

private func rfgPoll(
    _ app: Application, workerID: String, hostname: String, profile: RunnerCapabilityProfile? = nil,
    extraHeaders: [(String, String)] = []
) async throws -> TestResponse {
    let path = "/api/v1/worker/request"
    let body = try rfgActivityBody(workerID: workerID, hostname: hostname, profile: profile)
    var headers = workerHMACHeaders(method: .POST, path: path, body: body, workerSecret: rfgSecret, workerID: workerID)
    for (name, value) in extraHeaders {
        headers.replaceOrAdd(name: name, value: value)
    }
    return try await app.asyncSendRequest(.POST, path) { req in
        req.headers = headers
        req.body = body
    }
}

private func rfgOutcome(name: String, status: TestStatus) -> TestOutcome {
    TestOutcome(
        testName: name, testClass: nil, tier: .pub, status: status, shortResult: status.rawValue,
        longResult: nil, score: status == .pass ? 1 : 0, executionTimeMs: 1, memoryUsageBytes: nil,
        attemptNumber: 1, isFirstPassSuccess: false)
}

private func rfgCollection(
    submissionID: String, setupID: String, outcomes: [TestOutcome] = []
) -> TestOutcomeCollection {
    let passed = outcomes.filter { $0.status == .pass }.count
    return TestOutcomeCollection(
        submissionID: submissionID, testSetupID: setupID, attemptNumber: 1, buildStatus: .passed,
        compilerOutput: nil, outcomes: outcomes, totalTests: outcomes.count, passCount: passed,
        failCount: outcomes.count - passed, errorCount: 0, timeoutCount: 0, executionTimeMs: 10,
        runnerVersion: "runner-tests/1.0", timestamp: Date(timeIntervalSince1970: 1_800_000_000))
}
