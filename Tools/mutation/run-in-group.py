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

THE GROUP ALONE IS NOT ENOUGH. SwiftPM starts each child in a NEW process
group: the `swift` driver (swiftly's proxy, too) starts `swift-test` in one,
and `swift-test` starts `swiftpm-testing-helper` in another. A signal to the
leader's group reached only the driver. The driver stopped, `swift-test` was
reparented to PID 1, and both ran on (the 2026-12-06 steward run). So the
wrapper also records the descendants of the leader, by process tree, every
TRACK_SECONDS while the leader lives, and once more just before it signals
anything: a descendant that is reparented to PID 1 is no longer linked to the
tree, and only the record can find it. A recorded process is signalled only
while its start time still matches, so a reused PID is not signalled. Where
`ps` cannot report a start time (BusyBox), the record stays empty and the
wrapper stops the group alone, as before.
"""

from __future__ import annotations

import os
import signal
import subprocess
import sys
import threading
import time

GRACE_SECONDS = 5.0
POLL_SECONDS = 0.1
TRACK_SECONDS = 0.25

# pid -> start time, for every descendant of the leader seen so far.
recorded: dict[int, str] = {}
# leader pid -> start time, from the first table that showed it.
leader_start: dict[int, str] = {}


def process_table() -> dict[int, tuple[int, str]]:
    """pid -> (ppid, start time) for every live process. Zombies are left out:
    they are already dead and only wait for their parent. `ps -A -o` is the
    same on macOS and Linux (procps)."""
    try:
        out = subprocess.run(
            ["ps", "-A", "-o", "pid=,ppid=,stat=,lstart="],
            capture_output=True, text=True, check=False,
        ).stdout
    except OSError:
        return {}
    table: dict[int, tuple[int, str]] = {}
    for line in out.splitlines():
        fields = line.split(None, 3)
        if len(fields) < 4 or fields[2].startswith("Z"):
            continue
        try:
            table[int(fields[0])] = (int(fields[1]), fields[3].strip())
        except ValueError:
            continue
    return table


def record_descendants(leader: int) -> dict[int, tuple[int, str]]:
    """Add the leader's live descendants to `recorded`; return the table.

    The walk starts at the leader only while the leader is the process first
    seen with that PID: after it is reaped, the PID can belong to an unrelated
    process, whose tree must not be recorded."""
    table = process_table()
    if leader not in table:
        return table
    start = leader_start.setdefault(leader, table[leader][1])
    if table[leader][1] != start:
        return table
    children: dict[int, list[int]] = {}
    for pid, (ppid, _start) in table.items():
        children.setdefault(ppid, []).append(pid)
    stack = list(children.get(leader, []))
    while stack:
        pid = stack.pop()
        recorded[pid] = table[pid][1]
        stack.extend(children.get(pid, []))
    return table


def tracked_alive(leader: int) -> list[int]:
    """Recorded descendants that still run as the same process."""
    table = record_descendants(leader)
    return [pid for pid, start in list(recorded.items()) if pid in table and table[pid][1] == start]


def track(leader: int) -> None:
    while True:
        time.sleep(TRACK_SECONDS)
        record_descendants(leader)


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


def signal_tracked(pids: list[int], signum: int) -> None:
    for pid in pids:
        try:
            os.kill(pid, signum)
        except (ProcessLookupError, PermissionError):
            pass


def stop_group(pgid: int, child: subprocess.Popen[bytes]) -> None:
    """SIGTERM the group and every recorded descendant, then SIGKILL whatever
    is left after the grace period."""
    # Before any signal: the tree is still whole, so this sees all of it.
    signal_tracked(tracked_alive(pgid), signal.SIGTERM)
    signal_group(pgid, signal.SIGTERM)
    deadline = time.monotonic() + GRACE_SECONDS
    while time.monotonic() < deadline:
        child.poll()  # reap the leader so it does not count as alive
        if not group_alive(pgid) and not tracked_alive(pgid):
            return
        time.sleep(POLL_SECONDS)
    signal_group(pgid, signal.SIGKILL)
    signal_tracked(tracked_alive(pgid), signal.SIGKILL)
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
    record_descendants(pgid)  # pins the leader's start time at once
    # A daemon thread: a stop in the signal handler exits without joining it.
    threading.Thread(target=track, args=(pgid,), daemon=True).start()

    status = child.wait()
    # The leader is gone; a background child it left may not be, in the
    # group or in a group of its own.
    signal_group(pgid, signal.SIGKILL)
    signal_tracked(tracked_alive(pgid), signal.SIGKILL)
    return status if status >= 0 else 128 - status


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
