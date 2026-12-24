// Tests/APITests/Gamification/ClassRecordRecomputeQueueTests.swift
//
// `ClassRecordRecomputeQueue` runs class-record recomputes one at a time per
// assignment (#2468). The test database serializes writes, so an integration
// test cannot show the race it prevents; these tests pin the queue itself.

import Foundation
import Testing

@testable import APIServer

@Suite(.timeLimit(.minutes(1)))
struct ClassRecordRecomputeQueueTests {

    /// Counts the runs in progress and the most seen at once.
    private actor Probe {
        private(set) var active = 0
        private(set) var mostActive = 0
        private(set) var runs = 0

        func enter() {
            active += 1
            runs += 1
            mostActive = max(mostActive, active)
        }

        func leave() { active -= 1 }
    }

    /// Holds a run until the test releases it.
    private actor Gate {
        private var isOpen = false

        func open() { isOpen = true }

        /// Throws when the test is cancelled, so a stall ends at the time limit.
        func wait() async throws {
            while !isOpen { try await Task.sleep(for: .milliseconds(1)) }
        }
    }

    /// Records, in order, the names that runs and callers append when they end.
    private actor Log {
        private(set) var names: [String] = []

        func append(_ name: String) { names.append(name) }
    }

    /// Waits until `probe` has seen `count` runs start.
    /// Throws when the test is cancelled, so a stall ends at the time limit.
    private func waitForRuns(_ probe: Probe, _ count: Int) async throws {
        while await probe.runs < count { try await Task.sleep(for: .milliseconds(1)) }
    }

    @Test func runsForOneAssignmentNeverOverlap() async {
        let queue = ClassRecordRecomputeQueue()
        let probe = Probe()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    await queue.run("setup") {
                        await probe.enter()
                        try? await Task.sleep(for: .milliseconds(5))
                        await probe.leave()
                    }
                }
            }
        }
        #expect(await probe.mostActive == 1)
        // Calls that arrive while a run is queued share it, so there are at
        // most as many runs as calls, and at least one.
        let runs = await probe.runs
        #expect(runs >= 1 && runs <= 8)
    }

    /// The run for "a" waits until the run for "b" has started. If the queue
    /// made different assignments wait for each other, this would never end,
    /// and the suite's time limit would fail it.
    @Test func runsForDifferentAssignmentsDoNotWaitForEachOther() async {
        let queue = ClassRecordRecomputeQueue()
        let probe = Probe()
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await queue.run("a") {
                    await probe.enter()
                    while await probe.runs < 2 { try? await Task.sleep(for: .milliseconds(1)) }
                    await probe.leave()
                }
            }
            group.addTask {
                await queue.run("b") {
                    await probe.enter()
                    await probe.leave()
                }
            }
        }
        #expect(await probe.runs == 2)
    }

    /// Each call that arrives when no run is queued gets its own run, and
    /// `run` returns only after that run has finished.
    @Test func sequentialCallsEachRunTheirWorkBeforeReturning() async {
        let queue = ClassRecordRecomputeQueue()
        let log = Log()
        await queue.run("setup") {
            try? await Task.sleep(for: .milliseconds(20))
            await log.append("first")
        }
        #expect(await log.names == ["first"])
        await queue.run("setup") {
            try? await Task.sleep(for: .milliseconds(20))
            await log.append("second")
        }
        #expect(await log.names == ["first", "second"])
    }

    /// While run A is in progress, call B queues a run. Call C arrives while
    /// B's run is queued and has not started, so C joins it: C's own work
    /// never runs, and C returns only after B's work has finished.
    @Test func aCallThatArrivesWhileARunIsQueuedJoinsIt() async throws {
        let queue = ClassRecordRecomputeQueue()
        let probe = Probe()
        let gate = Gate()
        let log = Log()
        let first = Task {
            await queue.run("setup") {
                await probe.enter()
                try? await gate.wait()
                await probe.leave()
                await log.append("a")
            }
        }
        try await waitForRuns(probe, 1)
        let second = Task {
            await queue.run("setup") { await log.append("b") }
        }
        // The queue gives no signal that B is queued, so the test waits for it.
        try? await Task.sleep(for: .milliseconds(200))
        let third = Task {
            await queue.run("setup") { await log.append("c") }
            await log.append("c returned")
        }
        try? await Task.sleep(for: .milliseconds(200))
        #expect(await log.names.isEmpty)
        await gate.open()
        await first.value
        await second.value
        await third.value
        #expect(await log.names == ["a", "b", "c returned"])
    }

    /// Run A ends while run B waits for it. A call that arrives after B has
    /// started must still wait for B, so A's caller must not forget B.
    @Test func aCallAfterTheQueuedRunStartsWaitsForIt() async throws {
        let queue = ClassRecordRecomputeQueue()
        let probe = Probe()
        let firstGate = Gate()
        let secondGate = Gate()
        let first = Task {
            await queue.run("setup") {
                await probe.enter()
                try? await firstGate.wait()
                await probe.leave()
            }
        }
        try await waitForRuns(probe, 1)
        let second = Task {
            await queue.run("setup") {
                await probe.enter()
                try? await secondGate.wait()
                await probe.leave()
            }
        }
        // The queue gives no signal that B is queued, so the test waits for it.
        try? await Task.sleep(for: .milliseconds(200))
        await firstGate.open()
        await first.value
        try await waitForRuns(probe, 2)
        let third = Task {
            await queue.run("setup") {
                await probe.enter()
                await probe.leave()
            }
        }
        try? await Task.sleep(for: .milliseconds(200))
        #expect(await probe.runs == 2, "The third run must wait for the second")
        await secondGate.open()
        await second.value
        await third.value
        #expect(await probe.mostActive == 1)
        #expect(await probe.runs == 3)
    }

    /// A run for one assignment that is held does not hold a call for another
    /// assignment: that call runs its work and returns while the first run
    /// still waits.
    @Test func aCallForAnotherAssignmentRunsWhileOneIsHeld() async throws {
        let queue = ClassRecordRecomputeQueue()
        let probe = Probe()
        let gate = Gate()
        let held = Task {
            await queue.run("a") {
                await probe.enter()
                try? await gate.wait()
                await probe.leave()
            }
        }
        try await waitForRuns(probe, 1)
        let other = Task {
            await queue.run("b") {
                await probe.enter()
                await probe.leave()
            }
        }
        var waited = 0
        while await probe.runs < 2, waited < 2_000 {
            try await Task.sleep(for: .milliseconds(1))
            waited += 1
        }
        #expect(await probe.runs == 2, "The run for b must not wait for the held run for a")
        await gate.open()
        await held.value
        await other.value
    }
}
