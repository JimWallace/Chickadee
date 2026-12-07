### Fixed

- **A timed-out mutant no longer leaves test processes running.** SwiftPM starts `swift-test` and `swiftpm-testing-helper` each in a new process group, so the mutation wrapper's group signal reached only the `swift` driver. `Tools/mutation/run-in-group.py` now records every descendant of the command by process tree and stops those too. Concurrent `scripts/mutation-run.sh` runs also no longer share one warning-probe directory.
