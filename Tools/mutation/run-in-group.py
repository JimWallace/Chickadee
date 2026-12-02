#!/usr/bin/env python3
"""Run one command in its own process group, and leave nothing of it behind.

Muter runs the test command once per mutant and, when a mutant passes
`mutationTestTimeout`, stops it with SIGINT (`process.interrupt()` in
Muter's MutationTestingIODelegate). The command is the `swift` driver, and
`swift test` starts `swift-test`, which starts the test binary. A SIGINT to
the driver alone left `swift-test` running with no parent: one stray process
per timed-out mutant. A local sweep in 2026-11 left 42 of them, 15 minutes
apart, holding connections to the local test Postgres for nine days. A CI
runner is thrown away after the job, so only local runs leaked.

So scripts/mutation-run.sh gives Muter this wrapper as the executable:

    run-in-group.py <command> [argument ...]

The wrapper starts the command as the leader of a new process group. On
SIGINT, SIGTERM or SIGHUP it sends SIGTERM to the whole group, waits up to
GRACE_SECONDS for the group to empty, then sends SIGKILL. After a normal exit
it sends SIGKILL to the group too, in case the command left a background
child. The exit status is the command's, or 128 + the signal number.
"""

from __future__ import annotations

import os
import signal
import subprocess
import sys
import time

GRACE_SECONDS = 5.0
POLL_SECONDS = 0.1


def group_alive(pgid: int) -> bool:
    try:
        os.killpg(pgid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        # A member exists but is not ours to signal. It cannot be one of
        # ours, so the group we started is effectively gone.
        return False
    return True


def signal_group(pgid: int, signum: int) -> None:
    try:
        os.killpg(pgid, signum)
    except (ProcessLookupError, PermissionError):
        pass


def stop_group(pgid: int, child: subprocess.Popen[bytes]) -> None:
    """SIGTERM the group, then SIGKILL whatever is left after the grace period."""
    signal_group(pgid, signal.SIGTERM)
    deadline = time.monotonic() + GRACE_SECONDS
    while time.monotonic() < deadline:
        child.poll()  # reap the leader so it does not count as alive
        if not group_alive(pgid):
            return
        time.sleep(POLL_SECONDS)
    signal_group(pgid, signal.SIGKILL)
    child.poll()


def main(argv: list[str]) -> int:
    if not argv:
        print("usage: run-in-group.py <command> [argument ...]", file=sys.stderr)
        return 2

    stop_signals = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
    started: list[subprocess.Popen[bytes]] = []
    pending: list[int] = []

    def stop(signum: int) -> None:
        # A second signal must not start a second stop cycle.
        for each in stop_signals:
            signal.signal(each, signal.SIG_IGN)
        # start_new_session makes the child its group's leader.
        stop_group(started[0].pid, started[0])
        sys.exit(128 + signum)

    def on_signal(signum: int, _frame: object) -> None:
        if started:
            stop(signum)
        else:
            pending.append(signum)  # the child is still starting: stop it after

    # The handlers go in BEFORE the child starts, so a signal during the start
    # is not lost with the group it was meant to stop. The signals are not
    # blocked instead: a child inherits a blocked mask, and `swift` would then
    # ignore the SIGTERM below.
    for signum in stop_signals:
        signal.signal(signum, on_signal)
    # Muter starts this wrapper with the stop signals BLOCKED. Foundation's
    # Process spawns without POSIX_SPAWN_SETSIGMASK, so the child inherits the
    # mask of the spawning thread, and libdispatch blocks these signals on its
    # worker threads. A blocked SIGINT never reaches the handler above, so a
    # timed-out mutant ran on and the shard hit the job limit (shards 5, 8 and
    # 9 of the 2026-12-02 sweep). `swift` itself was not affected: SwiftPM
    # reads its signals through a dispatch source, which works while they are
    # blocked. Unblock them after the handlers are in, so that a signal that
    # is already pending runs the handler and not the default action. The
    # child inherits the unblocked mask, so the SIGTERM to the group arrives.
    signal.pthread_sigmask(signal.SIG_UNBLOCK, stop_signals)
    try:
        child = subprocess.Popen(argv, start_new_session=True)
    except OSError as error:
        print(f"run-in-group.py: cannot start {argv[0]}: {error}", file=sys.stderr)
        return 127
    started.append(child)
    if pending:
        stop(pending[0])
    pgid = child.pid

    status = child.wait()
    # The leader is gone; a background child it left may not be.
    signal_group(pgid, signal.SIGKILL)
    return status if status >= 0 else 128 - status


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
