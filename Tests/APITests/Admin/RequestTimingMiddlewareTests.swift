// Tests/APITests/Admin/RequestTimingMiddlewareTests.swift
//
// RequestTimingMiddleware feeds the request_metrics table behind the admin
// dashboard and the get_request_metrics diagnostic tool. Shipped in v0.4.573
// but only registered in the chain as of the 2026-07 audit pass — these tests
// pin (a) that captured routes actually produce rows now, and (b) that idle
// runner check-ins are excluded so hot-path worker polls don't become
// per-poll INSERTs.

import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import APIServer

@Suite(.serialized) final class RequestTimingMiddlewareTests {

    let app: Application

    init() async throws {
        self.app = try await makeTestApp(prefix: "chickadee-reqtiming")
        // makeTestApp builds a minimal middleware chain (it doesn't run
        // bootstrapAppMiddleware), so attach the middleware under test the
        // way the production chain does.
        app.middleware.use(RequestTimingMiddleware())
    }

    private func metricCount(path: String) async throws -> Int {
        try await APIRequestMetric.query(on: app.db)
            .filter(\.$path == path)
            .count()
    }

    private func recordMetric(method: String = "POST", path: String, statusCode: Int) async {
        await app.diagnostics.recordRequestMetric(
            APIRequestMetric(
                method: method,
                path: path,
                requestKind: "job_dispatch",
                statusCode: statusCode,
                startedAt: Date(),
                finishedAt: Date(),
                durationMs: 5,
                submissionID: nil,
                workerID: "w1"
            ),
            on: app.db,
            logger: app.logger
        )
    }

    /// End-to-end through the responder chain: an /api/* request leaves a
    /// request_metrics row (this exact pipeline was silently empty while the
    /// middleware was unregistered in the production chain).
    @Test func capturedAPIRequestPersistsMetricRow() async throws {
        try await withApp(app) { _ in
            let cookie = try await loginUser(
                username: "timing_admin", password: "testpassword", role: "admin", on: app)
            try await app.asyncTest(
                .GET, "/api/v1/submissions",
                beforeRequest: { req in req.headers.add(name: .cookie, value: cookie) },
                afterResponse: { res in #expect(res.status == .ok) })

            let apiRows = try await metricCount(path: "/api/v1/submissions")
            #expect(apiRows >= 1)
        }
    }

    /// An idle worker poll (204, no job) must NOT persist a metric row —
    /// that would be one INSERT per runner per second.
    @Test func idleWorkerPollIsNotPersisted() async throws {
        try await withApp(app) { _ in
            await recordMetric(path: "/api/v1/worker/request", statusCode: 204)
            let idlePollRows = try await metricCount(path: "/api/v1/worker/request")
            #expect(idlePollRows == 0)
        }
    }

    /// A real job dispatch (200) and a failing check-in (>=400) still record.
    @Test func realDispatchAndErrorsArePersisted() async throws {
        try await withApp(app) { _ in
            await recordMetric(path: "/api/v1/worker/request", statusCode: 200)
            let dispatchRows = try await metricCount(path: "/api/v1/worker/request")
            #expect(dispatchRows == 1)

            await recordMetric(path: "/api/v1/worker/heartbeat", statusCode: 200)
            let healthyHeartbeatRows = try await metricCount(path: "/api/v1/worker/heartbeat")
            #expect(healthyHeartbeatRows == 0)

            await recordMetric(path: "/api/v1/worker/heartbeat", statusCode: 500)
            let failedHeartbeatRows = try await metricCount(path: "/api/v1/worker/heartbeat")
            #expect(failedHeartbeatRows == 1)
        }
    }

    /// The student result view polls the bare submission-status route every two
    /// seconds while a submission is pending, so during a deadline it is the
    /// highest-frequency request the server takes. Recording each one turns a
    /// read into a write exactly when the database is busiest — the idle-runner
    /// exclusion above, arriving from the client side.
    @Test func submissionStatusPollIsNotPersisted() async throws {
        try await withApp(app) { _ in
            await recordMetric(method: "GET", path: "/api/v1/submissions/sub_abc123", statusCode: 200)
            let pollRows = try await metricCount(path: "/api/v1/submissions/sub_abc123")
            #expect(pollRows == 0)
        }
    }

    /// A poll that starts failing has to stay visible — the exclusion is for
    /// volume, not for hiding a broken route.
    @Test func failingSubmissionStatusPollIsPersisted() async throws {
        try await withApp(app) { _ in
            await recordMetric(method: "GET", path: "/api/v1/submissions/sub_err", statusCode: 500)
            let errorRows = try await metricCount(path: "/api/v1/submissions/sub_err")
            #expect(errorRows == 1)
        }
    }

    /// The exclusion is scoped to the bare status route. Its sub-routes are
    /// real work — `/results` reads and decodes the outcome blob — and a
    /// non-GET against the same path is not a poll at all.
    @Test func submissionSubroutesAndWritesStillPersist() async throws {
        try await withApp(app) { _ in
            await recordMetric(
                method: "GET", path: "/api/v1/submissions/sub_abc123/results", statusCode: 200)
            let resultRows = try await metricCount(path: "/api/v1/submissions/sub_abc123/results")
            #expect(resultRows == 1)

            await recordMetric(
                method: "GET", path: "/api/v1/submissions/sub_abc123/download", statusCode: 200)
            let downloadRows = try await metricCount(path: "/api/v1/submissions/sub_abc123/download")
            #expect(downloadRows == 1)

            await recordMetric(method: "DELETE", path: "/api/v1/submissions/sub_abc123", statusCode: 200)
            let deleteRows = try await metricCount(path: "/api/v1/submissions/sub_abc123")
            #expect(deleteRows == 1)
        }
    }

    /// Reads the one `request_metrics` row for `path`.
    private func onlyMetric(path: String) async throws -> APIRequestMetric {
        let rows = try await APIRequestMetric.query(on: app.db)
            .filter(\.$path == path)
            .all()
        #expect(rows.count == 1)
        return try #require(rows.first)
    }

    /// The row names the request: its method, its status, the
    /// `submissionID` route parameter and the `X-Worker-Id` header.
    @Test func theRowCarriesTheMethodStatusSubmissionAndWorker() async throws {
        try await withApp(app) { app in
            // `submission_id` references `submissions`, so the row needs a real one.
            let scenario = try await TestScenario.make(on: app, setupID: "timing_setup")
            let userID = try await scenario.enroll("timing_student", on: app)
            try await makeTestSubmission(on: app, id: "sub_probe", setupID: scenario.setupID, userID: userID)
            app.put("api", "v1", "timing-probe", ":submissionID") { _ in HTTPStatus.accepted }
            try await app.asyncTest(
                .PUT, "/api/v1/timing-probe/sub_probe",
                beforeRequest: { req in req.headers.add(name: "X-Worker-Id", value: "runner-probe") },
                afterResponse: { res in #expect(res.status == .accepted) })

            let row = try await onlyMetric(path: "/api/v1/timing-probe/sub_probe")
            #expect(row.method == "PUT")
            #expect(row.statusCode == 202)
            #expect(row.requestKind == "api")
            #expect(row.submissionID == "sub_probe")
            #expect(row.workerID == "runner-probe")
        }
    }

    /// The runner's dispatch and writeback paths have their own kinds, any
    /// other `/api/` path is `api`, and a page path is `web`. A GET to these
    /// paths fails, and a failed request is recorded, so each gives one row.
    @Test(arguments: [
        ("/api/v1/worker/request", "job_dispatch"),
        ("/api/v1/worker/results", "result_writeback"),
        ("/api/v1/timing-kind-probe", "api"),
        ("/testsetups/timing-kind-probe", "web"),
    ])
    func eachPathGetsItsRequestKind(path: String, kind: String) async throws {
        try await withApp(app) { _ in
            try await app.asyncTest(.GET, path) { res in #expect(res.status != .ok) }
            let row = try await onlyMetric(path: path)
            #expect(row.requestKind == kind)
        }
    }

    /// A handler that throws is still recorded. An `AbortError` keeps its
    /// own status, and any other error is recorded as a 500.
    @Test func aThrownErrorIsRecordedWithItsStatus() async throws {
        try await withApp(app) { app in
            app.get("api", "v1", "timing-forbidden") { _ -> HTTPStatus in
                throw AppError.forbidden(action: "probe the timing middleware")
            }
            app.get("api", "v1", "timing-failure") { _ -> HTTPStatus in
                throw TimingProbeFailure.failed
            }
            try await app.asyncTest(.GET, "/api/v1/timing-forbidden") { res in
                #expect(res.status == .forbidden)
            }
            try await app.asyncTest(.GET, "/api/v1/timing-failure") { res in
                #expect(res.status == .internalServerError)
            }

            #expect(try await onlyMetric(path: "/api/v1/timing-forbidden").statusCode == 403)
            #expect(try await onlyMetric(path: "/api/v1/timing-failure").statusCode == 500)
        }
    }

    /// A request of more than one second is timed in milliseconds, the
    /// whole seconds and the fraction both. The start time is taken before
    /// the handler runs.
    @Test func aSlowRequestIsTimedInMilliseconds() async throws {
        try await withApp(app) { app in
            app.get("api", "v1", "timing-slow") { _ -> HTTPStatus in
                try await Task.sleep(for: .milliseconds(1_100))
                return .ok
            }
            try await app.asyncTest(.GET, "/api/v1/timing-slow") { res in #expect(res.status == .ok) }

            let row = try await onlyMetric(path: "/api/v1/timing-slow")
            #expect(row.durationMs >= 1_100)
            #expect(row.durationMs < 10_000)
            #expect(row.finishedAt.timeIntervalSince(row.startedAt) >= 1.1)
        }
    }

    /// The time a request spent in a held poll is taken out of its duration,
    /// when the handler returns and when it throws.
    @Test func theHeldPollWaitIsTakenOutOfTheDuration() async throws {
        try await withApp(app) { app in
            app.get("api", "v1", "timing-held") { req -> HTTPStatus in
                req.addHeldPollWait(.milliseconds(1_000))
                try await Task.sleep(for: .milliseconds(1_100))
                return .ok
            }
            app.get("api", "v1", "timing-held-failure") { req -> HTTPStatus in
                req.addHeldPollWait(.milliseconds(1_000))
                try await Task.sleep(for: .milliseconds(1_100))
                throw TimingProbeFailure.failed
            }
            try await app.asyncTest(.GET, "/api/v1/timing-held") { res in #expect(res.status == .ok) }
            try await app.asyncTest(.GET, "/api/v1/timing-held-failure") { res in
                #expect(res.status == .internalServerError)
            }

            for path in ["/api/v1/timing-held", "/api/v1/timing-held-failure"] {
                let row = try await onlyMetric(path: path)
                #expect(row.durationMs >= 100, "\(path)")
                #expect(row.durationMs < 1_000, "\(path)")
            }
        }
    }
}

/// An error that is not an `AbortError`.
private enum TimingProbeFailure: Error {
    case failed
}
