// Tests for ValidateAssignmentTool + the shared watchValidation logic that backs
// both it and the SSE progress stream. Backed by a real test database.

import Core
import Fluent
import Foundation
import Testing
import Vapor

@testable import APIServer

@Suite(.timeLimit(.minutes(2))) struct ValidateAssignmentToolTests {
    /// Course + enrolled instructor "tester" + setup + assignment. Returns the
    /// assignment so the test can set its validation state.
    private func fixture(on app: Application) async throws -> APIAssignment {
        try await seedMCPAssignment(
            on: app, setupID: "setup_val")
    }

    /// Collects emitted progress messages across the watch's child task.
    private actor MessageLog {
        private(set) var messages: [String] = []
        func add(_ m: String) { messages.append(m) }
    }

    // MARK: - watchValidation

    @Test func watchReturnsImmediatelyWhenAlreadyTerminal() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            assignment.validationStatus = "passed"
            try await assignment.save(on: app.db)

            let log = MessageLog()
            let outcome = try await watchValidation(
                on: app.db, assignmentPublicID: assignment.publicID,
                pollInterval: .milliseconds(50),
                deadline: ContinuousClock().now.advanced(by: .seconds(5)),
                emit: { _, m in await log.add(m) })

            #expect(outcome.validationStatus == "passed")
            #expect(outcome.timedOut == false)
            let messages = await log.messages
            #expect(messages.contains { $0.contains("passed") })
        }
    }

    @Test func watchTimesOutWhileStillPending() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            assignment.validationStatus = "pending"
            try await assignment.save(on: app.db)

            let outcome = try await watchValidation(
                on: app.db, assignmentPublicID: assignment.publicID,
                pollInterval: .milliseconds(50),
                deadline: ContinuousClock().now.advanced(by: .milliseconds(150)),
                emit: { _, _ in })

            #expect(outcome.timedOut)
            #expect(outcome.validationStatus == "pending")
        }
    }

    @Test func watchObservesRunningThenPassedTransition() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            let tester = try #require(
                try await APIUser.query(on: app.db).filter(\.$username == "tester").first())
            // A pending validation submission the watch will observe transitioning.
            try await makeTestSubmission(
                on: app, id: "sub_val", setupID: "setup_val", userID: tester.requireID(),
                kind: APISubmission.Kind.validation, status: "pending")
            assignment.validationStatus = "pending"
            assignment.validationSubmissionID = "sub_val"
            try await assignment.save(on: app.db)

            let log = MessageLog()
            async let watched = watchValidation(
                on: app.db, assignmentPublicID: assignment.publicID,
                pollInterval: .milliseconds(40),
                deadline: ContinuousClock().now.advanced(by: .seconds(10)),
                emit: { _, m in await log.add(m) })

            // Drive the transitions the runner would normally cause.
            try await Task.sleep(for: .milliseconds(120))
            let sub = try #require(try await APISubmission.find("sub_val", on: app.db))
            sub.status = "assigned"
            try await sub.save(on: app.db)
            try await Task.sleep(for: .milliseconds(120))
            assignment.validationStatus = "passed"
            try await assignment.save(on: app.db)

            let outcome = try await watched
            #expect(outcome.validationStatus == "passed")
            #expect(outcome.timedOut == false)
            let messages = await log.messages
            #expect(messages.contains { $0.contains("Running") })
            #expect(messages.contains { $0.contains("passed") })
        }
    }

    /// One progress event: the fraction and the message the watch emitted.
    struct ProgressEvent: Equatable, Sendable {
        let fraction: Double
        let message: String
    }

    private actor ProgressLog {
        private(set) var events: [ProgressEvent] = []
        func add(_ fraction: Double, _ message: String) {
            events.append(ProgressEvent(fraction: fraction, message: message))
        }
    }

    /// Watches until a short deadline and returns the outcome and every event.
    private func watchBriefly(
        _ app: Application, publicID: String
    ) async throws -> (ValidationWatchOutcome, [ProgressEvent]) {
        let log = ProgressLog()
        let outcome = try await watchValidation(
            on: app.db, assignmentPublicID: publicID,
            pollInterval: .milliseconds(40),
            deadline: ContinuousClock().now.advanced(by: .milliseconds(300)),
            emit: { fraction, message in await log.add(fraction, message) })
        return (outcome, await log.events)
    }

    /// The phase that a pending validation is in comes from its submission
    /// row: no row or a pending row is queued, an assigned or running row is
    /// running. The watch emits each phase once, however many polls see it.
    @Test(
        arguments: [
            (nil, ProgressEvent(fraction: 0.25, message: "Queued for validation")),
            ("pending", ProgressEvent(fraction: 0.25, message: "Queued for validation")),
            ("assigned", ProgressEvent(fraction: 0.66, message: "Running on a worker")),
            ("running", ProgressEvent(fraction: 0.66, message: "Running on a worker")),
        ] as [(String?, ProgressEvent)])
    func aPendingValidationEmitsItsPhaseOnce(
        submissionStatus: String?, expected: ProgressEvent
    ) async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            if let submissionStatus {
                let tester = try #require(
                    try await APIUser.query(on: app.db).filter(\.$username == "tester").first())
                try await makeTestSubmission(
                    on: app, id: "sub_phase", setupID: "setup_val", userID: tester.requireID(),
                    kind: APISubmission.Kind.validation, status: submissionStatus)
                assignment.validationSubmissionID = "sub_phase"
            }
            assignment.validationStatus = "pending"
            try await assignment.save(on: app.db)

            let (outcome, events) = try await watchBriefly(app, publicID: assignment.publicID)
            #expect(outcome.timedOut)
            #expect(outcome.validationStatus == "pending")
            #expect(events == [expected])
        }
    }

    /// `no-runner` is terminal: the watch stops at once and reports it.
    @Test func noRunnerIsATerminalStatus() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            assignment.validationStatus = "no-runner"
            try await assignment.save(on: app.db)

            let (outcome, events) = try await watchBriefly(app, publicID: assignment.publicID)
            #expect(outcome.timedOut == false)
            #expect(outcome.validationStatus == "no-runner")
            #expect(events == [ProgressEvent(fraction: 1.0, message: "Validation no-runner")])
        }
    }

    /// An assignment that the watch cannot read counts as queued, so the watch
    /// waits to its deadline and reports "pending".
    @Test func anAssignmentThatCannotBeReadStaysQueuedUntilTheDeadline() async throws {
        try await withTestApp { app in
            _ = try await fixture(on: app)

            let (outcome, events) = try await watchBriefly(app, publicID: "zzzzzz")
            #expect(outcome.timedOut)
            #expect(outcome.validationStatus == "pending")
            #expect(events == [ProgressEvent(fraction: 0.25, message: "Queued for validation")])
        }
    }

    // MARK: - ValidateAssignmentTool

    @Test func toolReturnsTerminalStatus() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            assignment.validationStatus = "failed"
            try await assignment.save(on: app.db)

            let output = try await ValidateAssignmentTool().execute(
                ValidateAssignmentTool.Input(
                    assignmentPublicID: assignment.publicID, timeoutSeconds: 5),
                mcpContext(app))
            #expect(output.validationStatus == "failed")
            #expect(output.timedOut == false)
        }
    }

    @Test func toolTimesOutWhilePending() async throws {
        try await withTestApp { app in
            let assignment = try await fixture(on: app)
            assignment.validationStatus = "pending"
            try await assignment.save(on: app.db)

            let output = try await ValidateAssignmentTool().execute(
                ValidateAssignmentTool.Input(
                    assignmentPublicID: assignment.publicID, timeoutSeconds: 1),
                mcpContext(app))
            #expect(output.timedOut)
        }
    }

    @Test func toolUnknownAssignmentThrows() async throws {
        try await withTestApp { app in
            _ = try await fixture(on: app)
            await #expect(throws: MCPToolError.self) {
                _ = try await ValidateAssignmentTool().execute(
                    ValidateAssignmentTool.Input(assignmentPublicID: "zzzzzz", timeoutSeconds: 1),
                    mcpContext(app))
            }
        }
    }
}
