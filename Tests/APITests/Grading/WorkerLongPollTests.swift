// Tests/APITests/Grading/WorkerLongPollTests.swift
//
// The held runner poll (`WorkerLongPoll`, `PendingWorkSignal`): a runner slot
// with no job asks the server to hold its poll, and the server answers as soon
// as a submission is pending instead of leaving it for the runner's next poll.

import ChickadeeTestSupport
import Fluent
import Foundation
import NIOFoundationCompat
import Testing
import VaporTesting

@testable import APIServer
@testable import Core

@Suite struct WorkerLongPollTermsTests {

    @Test(arguments: [nil, 0, -5])
    func noRequestedHoldGrantsNone(requested: Int?) {
        #expect(WorkerLongPoll.grantedHoldSeconds(requested: requested) == nil)
    }

    @Test func aRequestedHoldIsCappedAtTheServerMaximum() {
        #expect(WorkerLongPoll.grantedHoldSeconds(requested: 3) == 3)
        #expect(WorkerLongPoll.grantedHoldSeconds(requested: 3600) == WorkerLongPoll.maxHoldSeconds)
    }

    /// The runner's own request timeout is 30 s, so a hold that long would
    /// time the poll out on the runner's side.
    @Test func theHoldEndsBeforeTheRunnersRequestTimeout() {
        #expect(WorkerLongPoll.requestedHoldSeconds < 30)
        #expect(WorkerLongPoll.maxHoldSeconds < 30)
    }
}

/// A wait whose deadline is an hour away can end within the suite's time
/// limit only by the cause under test, so these tests assert on that, not on
/// a wall-clock bound a loaded machine can miss.
@Suite(.timeLimit(.minutes(1))) struct PendingWorkSignalTests {

    private static func farDeadline() -> ContinuousClock.Instant {
        ContinuousClock.now + .seconds(3600)
    }

    /// A pending count that a test sets.
    private actor CountSource {
        var count = 0
        func set(_ value: Int) { count = value }
    }

    private func waitUntilHeld(_ signal: PendingWorkSignal, count: Int = 1) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while await signal.heldCount < count {
            guard ContinuousClock.now < deadline else {
                throw IssueRecorded("the wait never registered")
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func aWaitEndsAtItsDeadline() async {
        let signal = PendingWorkSignal { 0 }
        let started = ContinuousClock.now
        await signal.wait(after: await signal.currentGeneration, until: started + .milliseconds(200))
        #expect(ContinuousClock.now - started >= .milliseconds(200))
        #expect(await signal.heldCount == 0)
    }

    @Test func notifyEndsAWaitEarly() async throws {
        let signal = PendingWorkSignal { 0 }
        let generation = await signal.currentGeneration
        let waiter = Task { await signal.wait(after: generation, until: Self.farDeadline()) }
        try await waitUntilHeld(signal)
        await signal.notify()
        await waiter.value
        #expect(await signal.currentGeneration != generation)
        #expect(await signal.heldCount == 0)
    }

    /// Work that arrives between the generation read and the wait is not
    /// missed: the wait returns at once.
    @Test func aWaitOnAStaleGenerationReturnsAtOnce() async {
        let signal = PendingWorkSignal { 0 }
        let generation = await signal.currentGeneration
        await signal.notify()
        await signal.wait(after: generation, until: Self.farDeadline())
        #expect(await signal.heldCount == 0)
    }

    @Test func closeReleasesEveryWaitAndHoldsNoNewOne() async throws {
        let signal = PendingWorkSignal { 0 }
        let generation = await signal.currentGeneration
        let first = Task { await signal.wait(after: generation, until: Self.farDeadline()) }
        let second = Task { await signal.wait(after: generation, until: Self.farDeadline()) }
        try await waitUntilHeld(signal, count: 2)
        await signal.close()
        await first.value
        await second.value
        await signal.wait(after: await signal.currentGeneration, until: Self.farDeadline())
        #expect(await signal.isClosed)
        #expect(await signal.heldCount == 0)
    }

    /// A row made pending by a path that does not call `notify()` still ends
    /// the wait: the watcher sees the pending count rise.
    @Test func theWatcherWakesAWaitWhenThePendingCountRises() async throws {
        let source = CountSource()
        await source.set(2)
        let signal = PendingWorkSignal(watchInterval: .milliseconds(20)) { await source.count }
        let generation = await signal.currentGeneration
        let waiter = Task { await signal.wait(after: generation, until: Self.farDeadline()) }
        try await waitUntilHeld(signal)
        // Let the watcher take its first count before the rise.
        try await Task.sleep(for: .milliseconds(100))
        await source.set(3)
        await waiter.value
        #expect(await signal.currentGeneration != generation)
        await signal.close()
    }

    /// A pending row that was already there when the poll began to wait did
    /// not satisfy that poll's claim, so it does not wake the poll again.
    @Test func theWatcherDoesNotWakeAWaitForAnUnchangedCount() async throws {
        let signal = PendingWorkSignal(watchInterval: .milliseconds(20)) { 2 }
        let generation = await signal.currentGeneration
        let started = ContinuousClock.now
        await signal.wait(after: generation, until: started + .milliseconds(400))
        #expect(ContinuousClock.now - started >= .milliseconds(400))
        #expect(await signal.currentGeneration == generation)
        await signal.close()
    }

    /// Counts the reads of a pending count, and how many of them finished.
    private actor ReadLog {
        var started = 0
        var finished = 0
        func start() { started += 1 }
        func finish() { finished += 1 }
    }

    private func waitUntil(
        _ what: String, _ condition: @Sendable () async -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !(await condition()) {
            guard ContinuousClock.now < deadline else { throw IssueRecorded(what) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Returns once the watcher has taken a whole count that began after
    /// this call: a count that begins proves that the one before it ended.
    private func waitForAFreshCount(_ reads: ReadLog) async throws {
        let seen = await reads.started
        try await waitUntil("the watcher stopped counting") { await reads.started >= seen + 2 }
    }

    /// Only a rise is news. Mutation batch 37: with `count > lastCount`
    /// changed to `!=`, a fall in the count (a runner claimed a job) woke
    /// every held poll for a claim that could not succeed.
    @Test func theWatcherDoesNotWakeAWaitForAFallingCount() async throws {
        let source = CountSource()
        await source.set(3)
        let reads = ReadLog()
        let signal = PendingWorkSignal(watchInterval: .milliseconds(20)) {
            await reads.start()
            return await source.count
        }
        let generation = await signal.currentGeneration
        let waiter = Task { await signal.wait(after: generation, until: ContinuousClock.now + .seconds(5)) }
        try await waitUntilHeld(signal)
        try await waitForAFreshCount(reads)
        await source.set(2)
        try await waitForAFreshCount(reads)
        #expect(await signal.currentGeneration == generation)
        #expect(await signal.heldCount == 1)
        await signal.notify()
        await waiter.value
        await signal.close()
    }

    /// The watcher compares each count with the one before it, not with the
    /// first. Mutation batch 37: when `lastCount` was not updated, a fall
    /// from 3 to 2 and a rise back to 3 compared 3 with 3, and the new row
    /// woke no poll.
    @Test func aRiseAfterAFallWakesAWait() async throws {
        let source = CountSource()
        await source.set(3)
        let reads = ReadLog()
        let signal = PendingWorkSignal(watchInterval: .milliseconds(20)) {
            await reads.start()
            return await source.count
        }
        let generation = await signal.currentGeneration
        let waiter = Task { await signal.wait(after: generation, until: ContinuousClock.now + .seconds(10)) }
        try await waitUntilHeld(signal)
        try await waitForAFreshCount(reads)
        await source.set(2)
        try await waitForAFreshCount(reads)
        await source.set(3)
        await waiter.value
        #expect(await signal.currentGeneration != generation)
        await signal.close()
    }

    /// Holds each pending count until the test opens it.
    private actor CountGate {
        private var isOpen = false
        private var held: [CheckedContinuation<Void, Never>] = []
        func pass() async {
            guard !isOpen else { return }
            await withCheckedContinuation { held.append($0) }
        }
        func open() {
            isOpen = true
            for continuation in held { continuation.resume() }
            held.removeAll()
        }
    }

    /// The watcher takes its first count when the first poll begins to wait,
    /// not one interval later, and one watcher serves every held poll. The
    /// count here waits at a gate, so the number of counts begun is the
    /// number of watchers that have counted. Mutation batch 37: without the
    /// first count, a row that became pending during the first interval was
    /// read as the baseline and woke no poll; without the `watcher == nil`
    /// test, each held poll started its own watcher, each of which read the
    /// database every interval, and `close()` waited for the last one only.
    @Test func oneWatcherTakesItsFirstCountWhenTheFirstWaitBegins() async throws {
        let reads = ReadLog()
        let gate = CountGate()
        let signal = PendingWorkSignal(watchInterval: .seconds(60)) {
            await reads.start()
            await gate.pass()
            return 2
        }
        let generation = await signal.currentGeneration
        let first = Task { await signal.wait(after: generation, until: Self.farDeadline()) }
        let second = Task { await signal.wait(after: generation, until: Self.farDeadline()) }
        try await waitUntilHeld(signal, count: 2)
        try await waitUntil("the watcher did not count when the wait began") { await reads.started >= 1 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(await reads.started == 1)
        await gate.open()
        await signal.close()
        await first.value
        await second.value
    }

    /// The watcher counts only while a poll is held, and the next held poll
    /// starts it again. Mutation batch 37: with the `waiters.isEmpty` check
    /// removed, the watcher read the database every interval with no poll
    /// held; when it did not clear `watcher` as it ended, no later poll
    /// started a watcher, and a row made pending without `notify()` woke
    /// nothing.
    @Test func theWatcherStopsWithTheLastWaitAndTheNextWaitStartsItAgain() async throws {
        let source = CountSource()
        await source.set(2)
        let reads = ReadLog()
        let signal = PendingWorkSignal(watchInterval: .milliseconds(20)) {
            await reads.start()
            return await source.count
        }
        await signal.wait(after: await signal.currentGeneration, until: ContinuousClock.now + .milliseconds(100))
        try await Task.sleep(for: .milliseconds(150))
        let readsAfterTheWait = await reads.started
        try await Task.sleep(for: .milliseconds(200))
        #expect(await reads.started == readsAfterTheWait)

        let generation = await signal.currentGeneration
        let waiter = Task { await signal.wait(after: generation, until: ContinuousClock.now + .seconds(10)) }
        try await waitUntilHeld(signal)
        try await waitForAFreshCount(reads)
        await source.set(3)
        await waiter.value
        #expect(await signal.currentGeneration != generation)
        await signal.close()
    }

    /// `close()` stops the watcher's sleep, so shutdown does not wait for the
    /// next interval. Mutation batch 37: without `running?.cancel()`, close
    /// waited out the watcher's interval, here 20 seconds, before it
    /// returned.
    @Test func closeDoesNotWaitForTheWatchersInterval() async throws {
        let reads = ReadLog()
        let signal = PendingWorkSignal(watchInterval: .seconds(20)) {
            await reads.start()
            return 2
        }
        let generation = await signal.currentGeneration
        let waiter = Task { await signal.wait(after: generation, until: Self.farDeadline()) }
        try await waitUntilHeld(signal)
        try await waitUntil("the watcher never took its first count") { await reads.started >= 1 }
        let closing = ContinuousClock.now
        await signal.close()
        #expect(ContinuousClock.now - closing < .seconds(10))
        await waiter.value
    }

    /// `close()` returns after the watcher's last count, so no count reads
    /// the database after shutdown closes it. The count here ignores
    /// cancellation, as a database query in flight does. Mutation batch 37:
    /// when `close()` did not await the watcher, it returned with a count
    /// still running.
    @Test func closeReturnsAfterTheWatchersLastCount() async throws {
        let reads = ReadLog()
        let signal = PendingWorkSignal(watchInterval: .milliseconds(20)) {
            await reads.start()
            await Task.detached { try? await Task.sleep(for: .milliseconds(200)) }.value
            await reads.finish()
            return 2
        }
        let generation = await signal.currentGeneration
        let waiter = Task { await signal.wait(after: generation, until: Self.farDeadline()) }
        try await waitUntilHeld(signal)
        try await waitUntil("the watcher never began a second count") { await reads.started >= 2 }
        await signal.close()
        let finished = await reads.finished
        let started = await reads.started
        #expect(finished == started)
        await waiter.value
    }
}

@Suite(.serialized, .timeLimit(.minutes(2))) final class WorkerLongPollRouteTests {
    private let workerSecret = "long-poll-secret"

    let app: Application

    init() async throws {
        self.app = try await makeTestApp(prefix: "chickadee-longpoll")
        app.workerSecretStore = WorkerSecretStore(initialOverride: workerSecret)
        // `makeTestApp` installs neither the production middleware chain nor
        // `PendingWorkSignalLifecycleHandler`. The timing middleware feeds the
        // hot-path stats; each test that holds a poll closes the signal
        // itself before teardown, so the watcher never counts after Fluent
        // shuts down.
        app.middleware.use(RequestTimingMiddleware())
    }

    @Test func aPollWithNoHoldAnswersAtOnceWithoutTheHeader() async throws {
        try await withApp(app) { _ in
            let response = try await poll(workerID: "lp-plain", longPollSeconds: nil)
            #expect(response.status == .noContent)
            #expect(response.headers.first(name: WorkerLongPoll.heldHeader) == nil)
        }
    }

    @Test func aHeldPollWithNoWorkAnswersWhenTheHoldEnds() async throws {
        try await withApp(app) { app in
            let started = ContinuousClock.now
            let response = try await poll(workerID: "lp-idle", longPollSeconds: 1)
            #expect(response.status == .noContent)
            #expect(response.headers.first(name: WorkerLongPoll.heldHeader) == "1")
            #expect(ContinuousClock.now - started >= .seconds(1))
            await app.pendingWorkSignal.close()
        }
    }

    /// The hold is not the server's work: the poll route's timing leaves it
    /// out, so the hot-path stats still read as they did before polls were
    /// held.
    @Test func aHeldPollsTimingLeavesTheHoldOut() async throws {
        try await withApp(app) { app in
            let response = try await poll(workerID: "lp-timing", longPollSeconds: 2)
            #expect(response.status == .noContent)
            await app.pendingWorkSignal.close()

            let snapshot = await app.diagnostics.hotPathStats.snapshot(now: Date())
            let route = try #require(snapshot.routes.first { $0.route == HotPathRoute.workerPoll.rawValue })
            #expect(route.sinceStart.requestCount == 1)
            let maxMs = try #require(route.sinceStart.maxMs)
            #expect(maxMs < 2000)
        }
    }

    @Test func aHeldPollClaimsWorkThatIsAlreadyPending() async throws {
        try await withApp(app) { _ in
            let submission = try await makePendingSubmission(id: "lp_sub_ready")
            let started = ContinuousClock.now
            let response = try await poll(workerID: "lp-ready", longPollSeconds: WorkerLongPoll.maxHoldSeconds)
            #expect(response.status == .ok)
            #expect(try response.content.decode(Job.self).submissionID == submission.id)
            #expect(ContinuousClock.now - started < .seconds(10))
        }
    }

    /// The student's path: the poll is held when the submission arrives, and
    /// `SubmissionIntake`'s notify hands it to the runner at once.
    @Test func aHeldPollIsAnsweredWithASubmissionThatArrivesDuringTheHold() async throws {
        try await withApp(app) { app in
            let signal = app.pendingWorkSignal
            let started = ContinuousClock.now
            let held = Task { [workerSecret] in
                try await Self.poll(
                    app: app, workerSecret: workerSecret, workerID: "lp-wake",
                    longPollSeconds: WorkerLongPoll.maxHoldSeconds)
            }
            try await waitUntilHeld(signal)

            let submission = try await makePendingSubmission(id: "lp_sub_wake")
            await signal.notify()

            let response = try await held.value
            #expect(response.status == .ok)
            #expect(try response.content.decode(Job.self).submissionID == submission.id)
            #expect(ContinuousClock.now - started < .seconds(WorkerLongPoll.maxHoldSeconds))
            #expect(try await APISubmission.find(submission.requireID(), on: app.db)?.status == "assigned")
            await signal.close()
        }
    }

    /// A row made pending without a notify (a retest, the reaper, a second
    /// server process) still reaches the held poll, through the watcher.
    @Test func aHeldPollSeesWorkThatArrivesWithoutANotify() async throws {
        try await withApp(app) { app in
            let started = ContinuousClock.now
            let held = Task { [workerSecret] in
                try await Self.poll(
                    app: app, workerSecret: workerSecret, workerID: "lp-watch",
                    longPollSeconds: WorkerLongPoll.maxHoldSeconds)
            }
            try await waitUntilHeld(app.pendingWorkSignal)
            // Let the watcher take its first count before the row arrives.
            try await Task.sleep(for: .milliseconds(1500))

            let submission = try await makePendingSubmission(id: "lp_sub_watch")

            let response = try await held.value
            #expect(response.status == .ok)
            #expect(try response.content.decode(Job.self).submissionID == submission.id)
            #expect(ContinuousClock.now - started < .seconds(WorkerLongPoll.maxHoldSeconds))
            await app.pendingWorkSignal.close()
        }
    }

    /// Shutdown releases a held poll at once, so a deploy's drain does not
    /// wait for it.
    @Test func closingTheSignalReleasesAHeldPoll() async throws {
        try await withApp(app) { app in
            let started = ContinuousClock.now
            let held = Task { [workerSecret] in
                try await Self.poll(
                    app: app, workerSecret: workerSecret, workerID: "lp-close",
                    longPollSeconds: WorkerLongPoll.maxHoldSeconds)
            }
            try await waitUntilHeld(app.pendingWorkSignal)
            await app.pendingWorkSignal.close()

            let response = try await held.value
            #expect(response.status == .noContent)
            #expect(ContinuousClock.now - started < .seconds(WorkerLongPoll.maxHoldSeconds))
        }
    }

    // MARK: - Helpers

    private func waitUntilHeld(_ signal: PendingWorkSignal) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while await signal.heldCount < 1 {
            guard ContinuousClock.now < deadline else {
                throw IssueRecorded("the poll was never held")
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func makePendingSubmission(id: String) async throws -> APISubmission {
        let course = APICourse(code: "LP_\(id)", name: "Long poll", enrollmentMode: .closed)
        try await course.save(on: app.db)
        let courseID = try course.requireID()
        let setupID = "\(id)_setup"
        let manifest =
            #"{"schemaVersion":1,"gradingMode":"worker","requiredFiles":[],"testSuites":[{"tier":"public","script":"test.sh"}],"timeLimitSeconds":10}"#
        try await APITestSetup(id: setupID, manifest: manifest, zipPath: "/tmp/\(setupID).zip", courseID: courseID)
            .save(on: app.db)
        try await APIAssignment(testSetupID: setupID, title: "Long poll \(id)", visibility: .open, courseID: courseID)
            .save(on: app.db)
        let submission = APISubmission(
            id: id,
            testSetupID: setupID,
            zipPath: "/tmp/\(id).zip",
            attemptNumber: 1,
            status: "pending",
            filename: "submission.zip",
            userID: nil,
            kind: APISubmission.Kind.student
        )
        try await submission.save(on: app.db)
        return submission
    }

    private func poll(workerID: String, longPollSeconds: Int?) async throws -> TestResponse {
        try await Self.poll(
            app: app, workerSecret: workerSecret, workerID: workerID, longPollSeconds: longPollSeconds)
    }

    /// Static so a test can send a poll from its own task without the
    /// (non-Sendable) suite instance.
    private static func poll(
        app: Application, workerSecret: String, workerID: String, longPollSeconds: Int?
    ) async throws -> TestResponse {
        let path = "/api/v1/worker/request"
        let payload = WorkerActivityPayload(
            workerID: workerID,
            hostname: "\(workerID).local",
            runnerVersion: ChickadeeVersion.current,
            maxConcurrentJobs: 1,
            activeJobs: 0,
            longPollSeconds: longPollSeconds
        )
        let body = ByteBuffer(data: try JSONEncoder().encode(payload))
        let headers = workerHMACHeaders(method: .POST, path: path, body: body, workerSecret: workerSecret)
        return try await app.asyncSendRequest(.POST, path) { req in
            req.headers = headers
            req.body = body
        }
    }
}
