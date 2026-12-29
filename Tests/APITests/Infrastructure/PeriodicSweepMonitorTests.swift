// Tests/APITests/Infrastructure/PeriodicSweepMonitorTests.swift
//
// `PeriodicSweepMonitor.stop()` waits for the sweep it started (#1922).
// Before, it cancelled the loop and returned at once, so a sweep running at
// shutdown kept querying `application.db` while Fluent closed it: the #1700
// shape. The separate boot sweep is gone (#2054, audit A16): the loop's first
// iteration is the sweep at start, so a boot runs each sweep once.
//
// `PeriodicSweepMonitorLeaseTests` covers the leased tick (#1155) and its
// lifecycle handler: what one tick does when this instance does not hold the
// lease, when the lease check itself fails, and when the sweep throws. Each
// tick test awaits `sweepOnce`, which runs the same leased tick as the loop.
// It also pins the lease length that the interval sets, the loop's second
// tick, and a start after a stop.

import ChickadeeTestSupport
import Fluent
import Foundation
import Logging
import Testing
import Vapor

@testable import APIServer

@Suite(.timeLimit(.minutes(1))) struct PeriodicSweepMonitorTests {

    /// Counts sweeps that began and sweeps that ended.
    private actor SweepProbe {
        private(set) var started = 0
        private(set) var finished = 0
        func begin() { started += 1 }
        func end() { finished += 1 }
    }

    /// A monitor whose sweep waits 300 ms in a way that ignores cancellation,
    /// as a database query in flight does.
    private static func monitor(probe: SweepProbe) -> PeriodicSweepMonitor {
        PeriodicSweepMonitor(name: "probe", interval: 3600) { _ in
            await probe.begin()
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(300)) {
                    continuation.resume()
                }
            }
            await probe.end()
        }
    }

    private static func waitForFirstSweep(_ probe: SweepProbe) async throws {
        for _ in 0..<200 {
            if await probe.started > 0 { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw IssueRecorded("the monitor never started a sweep")
    }

    @Test func stopReturnsOnlyAfterTheRunningSweepHasEnded() async throws {
        try await withTestApp { app in
            let probe = SweepProbe()
            let monitor = Self.monitor(probe: probe)
            monitor.start(application: app)
            try await Self.waitForFirstSweep(probe)

            await monitor.stop()

            #expect(await probe.finished == probe.started)
        }
    }

    /// The lifecycle handler's shutdown hook waits for the running sweep,
    /// as `stop()` does.
    @Test func theShutdownHookReturnsOnlyAfterTheRunningSweepHasEnded() async throws {
        try await withTestApp { app in
            let probe = SweepProbe()
            let monitor = Self.monitor(probe: probe)
            let handler = PeriodicSweepLifecycleHandler { _ in monitor }
            try await handler.didBootAsync(app)
            try await Self.waitForFirstSweep(probe)

            await handler.shutdownAsync(app)

            #expect(await probe.finished == probe.started)
        }
    }

    @Test func stopBeforeStartReturnsAtOnce() async {
        let monitor = Self.monitor(probe: SweepProbe())
        await monitor.stop()
        await monitor.stop()
    }
}

// MARK: - The leased tick

/// Counts the sweeps that ran.
private actor SweepLeaseRunCounter {
    private(set) var runs = 0
    func record() { runs += 1 }
}

private struct SweepLeaseProbeError: Error, LocalizedError {
    var errorDescription: String? { "probe sweep exploded" }
}

// MARK: - Suite

@Suite(.serialized, .timeLimit(.minutes(1)))
struct PeriodicSweepMonitorLeaseTests {

    /// Polls `condition` until it holds. A wait for the monitor's own task,
    /// not a sleep that lets time pass. Most monitors here sleep an hour after
    /// their first tick, so there is one tick to wait for; the loop test uses
    /// a short interval to wait for a second.
    private static func waitUntil(
        _ what: String, _ condition: @Sendable () async -> Bool
    ) async throws {
        for _ in 0..<400 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw IssueRecorded("timed out waiting until \(what)")
    }

    /// Another instance holds the lease: the tick logs at debug that it
    /// skipped, and the sweep body never runs.
    @Test func aTickWithoutTheLeaseSkipsTheSweep() async throws {
        try await withTestApp { app in
            let capture = CapturedLog()
            app.logger = capture.logger
            let name = "lease-gap-held-elsewhere"
            let heldByOther = try await SweepLeaseCoordinator.acquireOrRenew(
                name: name, holder: "another-instance", ttlSeconds: 3600, on: app.db)
            #expect(heldByOther)

            let counter = SweepLeaseRunCounter()
            let monitor = PeriodicSweepMonitor(name: name, interval: 3600) { _ in
                await counter.record()
            }
            #expect(try await monitor.acquireLease(application: app) == false)

            await monitor.sweepOnce(application: app)

            #expect(await counter.runs == 0)
            #expect(
                capture.messages(at: .debug, containing: "\(name) sweep skipped: another instance holds the lease")
                    .count == 1)
            let row = try #require(try await SweepLease.find(name, on: app.db))
            #expect(row.holder == "another-instance")
        }
    }

    /// The lease check fails (Postgres refuses a NUL byte in the key): the
    /// tick logs a warning and does not run the sweep. The error never
    /// escapes the tick.
    @Test func aFailedLeaseCheckLogsAWarningAndSkipsTheSweep() async throws {
        try await withTestApp { app in
            let capture = CapturedLog()
            app.logger = capture.logger
            let counter = SweepLeaseRunCounter()
            let monitor = PeriodicSweepMonitor(name: "lease-gap\u{0}nul", interval: 3600) { _ in
                await counter.record()
            }

            await monitor.sweepOnce(application: app)

            #expect(await counter.runs == 0)
            #expect(capture.messages(at: .warning, containing: "sweep lease check failed").count == 1)
            #expect(capture.messages(containing: "sweep failed").isEmpty)
        }
    }

    /// A sweep that throws is logged at error with the monitor's name and
    /// the error's description; the error never escapes the tick.
    @Test func aThrowingSweepIsLoggedAsAnError() async throws {
        try await withTestApp { app in
            let capture = CapturedLog()
            app.logger = capture.logger
            let counter = SweepLeaseRunCounter()
            let monitor = PeriodicSweepMonitor(name: "lease-gap-throws", interval: 3600) { _ in
                await counter.record()
                throw SweepLeaseProbeError()
            }

            await monitor.sweepOnce(application: app)

            #expect(await counter.runs == 1)
            #expect(
                capture.messages(at: .error, containing: "lease-gap-throws sweep failed: probe sweep exploded")
                    .count == 1)
        }
    }

    /// A sweep that stops at a cancellation check is not a failure: it logs
    /// nothing at error.
    @Test func aCancelledSweepIsNotLoggedAsAFailure() async throws {
        try await withTestApp { app in
            let capture = CapturedLog()
            app.logger = capture.logger
            let counter = SweepLeaseRunCounter()
            let monitor = PeriodicSweepMonitor(name: "lease-gap-cancelled", interval: 3600) { _ in
                await counter.record()
                throw CancellationError()
            }

            await monitor.sweepOnce(application: app)

            #expect(capture.messages(containing: "sweep failed").isEmpty)
            #expect(capture.messages(at: .error, containing: "lease-gap-cancelled").isEmpty)
        }
    }

    /// The lease lasts twice the interval, never less than two minutes, and
    /// the interval is never less than the minimum interval. Each case reads
    /// the lease that one claim writes.
    @Test(arguments: [
        (interval: 3600.0, minimumInterval: 60.0, expectedTTL: 7200.0),
        (interval: 10.0, minimumInterval: 1.0, expectedTTL: 120.0),
        (interval: 30.0, minimumInterval: 100.0, expectedTTL: 200.0),
    ])
    func theLeaseLastsTwiceTheClampedInterval(
        interval: Double, minimumInterval: Double, expectedTTL: Double
    ) async throws {
        try await withTestApp { app in
            let name = "lease-gap-ttl-\(Int(interval))-\(Int(minimumInterval))"
            let monitor = PeriodicSweepMonitor(
                name: name, interval: interval, minimumInterval: minimumInterval
            ) { _ in }

            let claimedAt = Date()
            #expect(try await monitor.acquireLease(application: app))

            let row = try #require(try await SweepLease.find(name, on: app.db))
            let ttl = row.expiresAt.timeIntervalSince(claimedAt)
            #expect(abs(ttl - expectedTTL) < 30)
        }
    }

    /// The loop sleeps the interval and then ticks again.
    @Test func theLoopTicksAgainAfterTheInterval() async throws {
        try await withTestApp { app in
            let counter = SweepLeaseRunCounter()
            let monitor = PeriodicSweepMonitor(
                name: "lease-gap-loop", interval: 0.05, minimumInterval: 0.01
            ) { _ in
                await counter.record()
            }

            monitor.start(application: app)
            do {
                try await Self.waitUntil("the loop ticks twice") { await counter.runs >= 2 }
            } catch {
                await monitor.stop()
                throw error
            }
            await monitor.stop()
        }
    }

    /// `stop()` forgets the loop it stopped, so a later `start()` starts a
    /// new one, whose first tick runs the sweep at once.
    @Test func aStoppedMonitorStartsAgain() async throws {
        try await withTestApp { app in
            let counter = SweepLeaseRunCounter()
            let monitor = PeriodicSweepMonitor(name: "lease-gap-restart", interval: 3600) { _ in
                await counter.record()
            }

            monitor.start(application: app)
            do {
                try await Self.waitUntil("the first loop ticks") { await counter.runs == 1 }
            } catch {
                await monitor.stop()
                throw error
            }
            await monitor.stop()
            monitor.start(application: app)
            do {
                try await Self.waitUntil("the second loop ticks") { await counter.runs == 2 }
            } catch {
                await monitor.stop()
                throw error
            }
            await monitor.stop()
        }
    }

    /// The lifecycle handler starts the monitor at boot (its first tick runs
    /// the sweep at once) and stops it at shutdown. A second boot hook call
    /// does not start a second loop.
    @Test func theLifecycleHandlerStartsAndStopsTheMonitor() async throws {
        try await withTestApp { app in
            let counter = SweepLeaseRunCounter()
            let monitor = PeriodicSweepMonitor(name: "lease-gap-lifecycle", interval: 3600) { _ in
                await counter.record()
            }
            let handler = PeriodicSweepLifecycleHandler { _ in monitor }

            try await handler.didBootAsync(app)
            try await handler.didBootAsync(app)
            try await Self.waitUntil("the boot sweep runs") { await counter.runs >= 1 }
            await handler.shutdownAsync(app)

            #expect(await counter.runs == 1)
            let row = try #require(try await SweepLease.find("lease-gap-lifecycle", on: app.db))
            #expect(row.holder == app.sweepLeaseHolderID)
        }
    }
}
