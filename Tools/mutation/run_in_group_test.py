"""Tests for run-in-group.py: a stopped or finished test command leaves no process behind.

Each test starts a real process tree and checks, by a marker in the command
line, that none of it outlives the wrapper. The marker is a sleep length no
other process on the machine uses. It also matches the shell's own command
line, so a started tree shows at least two matches.
"""

from __future__ import annotations

import os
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
        for marker in ("4011", "4012", "4013"):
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
