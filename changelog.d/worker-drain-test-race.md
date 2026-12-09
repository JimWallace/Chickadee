### Fixed

- **A flaky runner drain test.** `aStartedRunnerLogsItsConfigurationAndDrainsOnSigterm` sometimes exited with code 30 ("the runner did not drain") after the runner had drained. The task that sends SIGTERM ignored its own cancellation, so it ran out its loop at once and exited before the test finished its checks. It now stops when it is cancelled. Only the test changed.
