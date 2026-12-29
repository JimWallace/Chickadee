// Tests/WorkerTests/Scripts/ScriptCaptureStreamTests.swift
//
// `ScriptCapture` counts its two open streams. The mutation sweep of
// 2026-10-13 (#2535) inverted `streamsClosed` (`:393`) and nothing failed: it
// read true while both pipes were open, which makes the timeout path treat a
// running child as finished.
//
// The sibling at `noteStreamClosed()`, which signals completion only when the
// LAST stream reaches EOF, read as killed when #2535 was verified, but the
// shard 9 re-run of the 2026-12-01 sweep (#3327) showed it survives: with
// `remaining != 0` the first EOF wakes `awaitStreamsClosed`, and `finish()`
// then returns whatever the later stream had drained so far. No test had one
// stream close long before the other, so nothing could see the cut.
// `theLaterStreamIsReadToItsEndAfterTheEarlierOneCloses` does that.
//
// Protocol: docs/mutation-triage.md -- SURVIVED confirmed before, KILLED after.

import Foundation
import RunnerCore
import Testing

@testable import chickadee_runner

#if canImport(Glibc)
import Glibc
#endif

@Suite(.timeLimit(.minutes(2))) struct ScriptCaptureStreamTests {

    @Test func aFreshCaptureHasBothStreamsOpen() {
        let capture = ScriptCapture()
        defer {
            for descriptor in capture.descriptorsForTesting.writeEnds { close(descriptor) }
            capture.discard()
        }
        #expect(!capture.streamsClosed)
    }

    /// The script closes stdout and exits at once, but a background child
    /// holds stderr open and writes its line two seconds later. So stdout
    /// reaches EOF and the main process exits long before stderr closes, by
    /// construction rather than by a short race. The captured stderr must
    /// still hold the late line: the run is over only when BOTH streams are
    /// at EOF. A capture that stopped at the first EOF returns it empty.
    @Test func theLaterStreamIsReadToItsEndAfterTheEarlierOneCloses() async throws {
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("script-capture-late-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let script = "( exec 1>&-; sleep 2; echo late-line >&2 ) & exec 1>&-; exit 0"
        let output = await executeScriptLaunch(
            ScriptLaunch(executablePath: "/bin/sh", arguments: ["-c", script], env: ["PATH": "/usr/bin:/bin"]),
            workDir: workDir, timeLimitSeconds: 30, launchErrorPrefix: "Failed to launch test script")

        #expect(output.exitCode == 0)
        #expect(!output.timedOut)
        #expect(output.stdout.isEmpty)
        #expect(output.stderr == "late-line\n", "stderr was \(output.stderr)")
    }
}
