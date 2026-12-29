"""Tests for run-in-group.py: a stopped or finished test command leaves no process behind.

Each test starts a real process tree and checks, by a marker in the command
line, that none of it outlives the wrapper. The marker is a sleep length no
other process on the machine uses. It also matches the shell's own command
line, so a started tree shows at least two matches.
"""

from __future__ import annotations

import os
import shlex
import signal
import subprocess
import sys
import time
import unittest

WRAPPER = os.path.join(os.path.dirname(os.path.abspath(__file__)), "run-in-group.py")


def marker_pids(marker: str) -> list[int]:
    out = subprocess.run(["pgrep", "-f", f"sleep {marker}"], capture_output=True, text=True).stdout
    return [int(pid) for pid in out.split()]


def wait_for(predicate, timeout: float = 10.0) -> bool:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if predicate():
            return True
        time.sleep(0.05)
    return predicate()


class RunInGroupTests(unittest.TestCase):
    def tearDown(self) -> None:
        for marker in ("4011", "4012", "4013", "4014", "4015", "4016"):
            for pid in marker_pids(marker):
                try:
                    os.kill(pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass

    def start(self, script: str) -> subprocess.Popen[bytes]:
        return subprocess.Popen([sys.executable, WRAPPER, "/bin/sh", "-c", script])

    def test_interrupt_stops_the_grandchild(self) -> None:
        # The shape of the leak: Muter interrupts the command it started, and
        # the process that command started must not survive it.
        wrapper = self.start("sleep 4011 & sleep 4011; wait")
        self.assertTrue(wait_for(lambda: len(marker_pids("4011")) >= 2), "tree did not start")
        wrapper.send_signal(signal.SIGINT)
        self.assertEqual(wrapper.wait(timeout=15), 128 + signal.SIGINT)
        self.assertTrue(wait_for(lambda: not marker_pids("4011")), marker_pids("4011"))

    def test_interrupt_stops_the_tree_when_started_with_the_signals_blocked(self) -> None:
        # Muter starts the wrapper from a libdispatch thread, and Foundation's
        # Process does not reset the signal mask, so the wrapper inherits
        # SIGINT, SIGTERM and SIGHUP blocked. Its interrupt must still work.
        stop_signals = {signal.SIGINT, signal.SIGTERM, signal.SIGHUP}

        def block_stop_signals() -> None:
            signal.pthread_sigmask(signal.SIG_BLOCK, stop_signals)

        wrapper = subprocess.Popen(
            [sys.executable, WRAPPER, "/bin/sh", "-c", "sleep 4014 & sleep 4014; wait"],
            preexec_fn=block_stop_signals,
        )
        self.assertTrue(wait_for(lambda: len(marker_pids("4014")) >= 2), "tree did not start")
        wrapper.send_signal(signal.SIGINT)
        try:
            status = wrapper.wait(timeout=15)
        except subprocess.TimeoutExpired:
            wrapper.kill()
            self.fail("the wrapper ignored SIGINT while started with the signal blocked")
        self.assertEqual(status, 128 + signal.SIGINT)
        self.assertTrue(wait_for(lambda: not marker_pids("4014")), marker_pids("4014"))

    def escaping_sleep(self, marker: str) -> str:
        """A shell command that starts `sleep <marker>` in a new session, so in a
        process group that is not the wrapper's. SwiftPM does the same: the
        `swift` driver starts `swift-test` in a new process group, and
        `swift-test` starts `swiftpm-testing-helper` in another one."""
        leave = f"import os; os.setsid(); os.execvp('sleep', ['sleep', '{marker}'])"
        return f"{shlex.quote(sys.executable)} -c {shlex.quote(leave)}"

    def test_interrupt_stops_a_descendant_in_another_process_group(self) -> None:
        # The 2026-12-06 leak: the group signal reached only the driver, so
        # `swift-test` was reparented to PID 1 and its helper ran on.
        wrapper = self.start(f"{self.escaping_sleep('4015')} & wait")
        self.assertTrue(wait_for(lambda: bool(marker_pids("4015"))), "tree did not start")
        time.sleep(0.5)  # let the wrapper see the sleep at least once
        wrapper.send_signal(signal.SIGINT)
        self.assertEqual(wrapper.wait(timeout=15), 128 + signal.SIGINT)
        self.assertTrue(wait_for(lambda: not marker_pids("4015")), marker_pids("4015"))

    def test_normal_exit_stops_a_descendant_in_another_process_group(self) -> None:
        # The leader exits first, so the descendant is already reparented when
        # the wrapper cleans up. Only what the wrapper recorded can find it.
        wrapper = self.start(f"{self.escaping_sleep('4016')} & sleep 2; exit 4")
        self.assertEqual(wrapper.wait(timeout=15), 4)
        self.assertTrue(wait_for(lambda: not marker_pids("4016")), marker_pids("4016"))

    def test_a_child_that_ignores_sigterm_is_killed(self) -> None:
        wrapper = self.start("trap '' TERM; sleep 4012 & wait")
        self.assertTrue(wait_for(lambda: bool(marker_pids("4012"))), "tree did not start")
        time.sleep(0.2)  # let the shell install its trap
        wrapper.send_signal(signal.SIGTERM)
        self.assertEqual(wrapper.wait(timeout=20), 128 + signal.SIGTERM)
        self.assertTrue(wait_for(lambda: not marker_pids("4012")), marker_pids("4012"))

    def test_normal_exit_keeps_the_status_and_stops_a_background_child(self) -> None:
        wrapper = self.start("sleep 4013 & exit 3")
        self.assertEqual(wrapper.wait(timeout=15), 3)
        self.assertTrue(wait_for(lambda: not marker_pids("4013")), marker_pids("4013"))

    def test_no_command_is_a_usage_error(self) -> None:
        result = subprocess.run([sys.executable, WRAPPER], capture_output=True, text=True)
        self.assertEqual(result.returncode, 2)
        self.assertIn("usage", result.stderr)


if __name__ == "__main__":
    unittest.main()
