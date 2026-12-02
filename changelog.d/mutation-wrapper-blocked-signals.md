### Fixed

- **A timed-out mutant no longer stops a mutation shard.** Muter starts `Tools/mutation/run-in-group.py` with SIGINT blocked, so the wrapper did not see Muter's timeout and the mutant ran on until the job limit. The 2026-12-02 sweep lost shards 5, 8 and 9 this way. The wrapper now unblocks its stop signals before it starts the test command.
