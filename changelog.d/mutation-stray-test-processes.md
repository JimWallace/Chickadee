### Fixed

- **A local mutation run no longer leaves test processes behind.** Muter stopped a timed-out mutant by interrupting the `swift` driver, and the `swift-test` it had started kept running with no parent. `scripts/mutation-run.sh` now runs each mutant through `Tools/mutation/run-in-group.py`, which stops the whole process group, and stops anything left in the mutated copy when it exits. The nightly steward also stops stray test processes from mutation copies and subagent worktrees, and reports the others.
