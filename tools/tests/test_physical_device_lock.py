#!/usr/bin/env python3
"""Unit tests for cross-worktree physical-device serialization."""

from __future__ import annotations

import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest


ROOT = Path(__file__).resolve().parents[2]
LOCK_SCRIPT = ROOT / "tools/lib/physical-device-lock.py"

SPEC = importlib.util.spec_from_file_location("physical_device_lock", LOCK_SCRIPT)
assert SPEC and SPEC.loader
lock_mod = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(lock_mod)

TRACE_SPEC = importlib.util.spec_from_file_location("trace_device", ROOT / "tools/trace-device.py")
assert TRACE_SPEC and TRACE_SPEC.loader
trace_mod = importlib.util.module_from_spec(TRACE_SPEC)
TRACE_SPEC.loader.exec_module(trace_mod)

CORE_ID = "11111111-2222-3333-4444-555555555555"
HW_UDID = "aaaa1111bbbb2222cccc3333dddd4444eeee5555"
DEVICE_NAME = "Dedicated Test TV"


class PhysicalDeviceLockTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="plozz-devlock-test-")
        self.addCleanup(self._tmp.cleanup)
        self.base = Path(self._tmp.name)
        self.locks_dir = self.base / "locks"
        self.locks_dir.mkdir()
        self.alias_file = self.base / "aliases.json"
        self.alias_file.write_text(
            json.dumps(
                {
                    "result": {
                        "devices": [
                            {
                                "identifier": CORE_ID,
                                "deviceProperties": {"name": DEVICE_NAME},
                                "hardwareProperties": {
                                    "reality": "physical",
                                    "udid": HW_UDID,
                                },
                            }
                        ]
                    }
                }
            ),
            encoding="utf-8",
        )
        self._saved_env = {
            k: os.environ.get(k)
            for k in (
                "PLOZZ_DEVICE_LOCKS_DIR",
                "PLOZZ_DEVICE_ALIAS_JSON",
                "PLOZZ_HELD_DEVICE_LOCKS",
                "PLOZZ_SKIP_DEVICE_ALIAS_LOOKUP",
            )
        }
        os.environ["PLOZZ_DEVICE_LOCKS_DIR"] = str(self.locks_dir)
        os.environ["PLOZZ_DEVICE_ALIAS_JSON"] = str(self.alias_file)
        os.environ.pop("PLOZZ_HELD_DEVICE_LOCKS", None)
        os.environ.pop("PLOZZ_SKIP_DEVICE_ALIAS_LOOKUP", None)
        self.addCleanup(self._restore_env)

    def _restore_env(self) -> None:
        for k, v in self._saved_env.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v

    def _spawn_holder(self, device_arg: str) -> subprocess.Popen[str]:
        holder_code = (
            "import runpy, sys\n"
            f"mod = runpy.run_path({str(LOCK_SCRIPT)!r})\n"
            "with mod['physical_device_lock'](sys.argv[1], owner='test-holder'):\n"
            "    print('LOCKED', flush=True)\n"
            "    sys.stdin.readline()\n"
        )
        proc = subprocess.Popen(
            [sys.executable, "-c", holder_code, device_arg],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            env=os.environ.copy(),
        )
        assert proc.stdout is not None
        line = proc.stdout.readline().strip()
        self.assertEqual(line, "LOCKED")
        return proc

    def _release_holder(self, proc: subprocess.Popen[str]) -> None:
        if proc.poll() is None:
            assert proc.stdin is not None
            try:
                proc.stdin.write("\n")
                proc.stdin.flush()
            except OSError:
                pass
            proc.wait(timeout=5)
        for pipe in (proc.stdin, proc.stdout, proc.stderr):
            if pipe is not None:
                pipe.close()

    def test_aliases_resolve_coredevice_udid_and_name_to_same_canonical_key(self) -> None:
        for candidate in (CORE_ID, CORE_ID.lower(), HW_UDID, HW_UDID.upper(), DEVICE_NAME):
            self.assertEqual(
                lock_mod.resolve_canonical_device_key(candidate, self.locks_dir),
                HW_UDID,
                candidate,
            )

    def test_no_wait_detects_cross_alias_contention_and_trace_device_maps_error(self) -> None:
        holder = self._spawn_holder(CORE_ID)
        self.addCleanup(self._release_holder, holder)

        with self.assertRaisesRegex(lock_mod.DeviceBusyError, "test-holder"):
            with lock_mod.physical_device_lock(HW_UDID, wait=False, owner="contender"):
                pass

        with self.assertRaisesRegex(RuntimeError, "Another capture owns this device"):
            with trace_mod.device_lock(HW_UDID):
                pass

        cli = subprocess.run(
            [sys.executable, str(LOCK_SCRIPT), "--no-wait", HW_UDID, "--", "/usr/bin/true"],
            capture_output=True,
            text=True,
            env=os.environ.copy(),
            check=False,
        )
        self.assertEqual(cli.returncode, 75)
        self.assertIn("currently in use", cli.stderr)

    def test_waiting_mode_queues_until_holder_releases_lock(self) -> None:
        holder = self._spawn_holder(CORE_ID)
        self.addCleanup(self._release_holder, holder)

        marker = self.base / "ran.txt"
        waiter = subprocess.Popen(
            [
                sys.executable,
                str(LOCK_SCRIPT),
                "--owner",
                "queued-waiter",
                HW_UDID,
                "--",
                sys.executable,
                "-c",
                f"from pathlib import Path; Path({str(marker)!r}).write_text('done')",
            ],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            env=os.environ.copy(),
        )
        try:
            deadline = time.monotonic() + 5.0
            stderr_seen = ""
            assert waiter.stderr is not None
            while time.monotonic() < deadline:
                line = waiter.stderr.readline()
                if line:
                    stderr_seen += line
                    if "Waiting for physical device" in stderr_seen:
                        break
            self.assertIn("Waiting for physical device", stderr_seen)
            self.assertFalse(marker.exists())

            self._release_holder(holder)
            rc = waiter.wait(timeout=10)
            self.assertEqual(rc, 0)
            self.assertEqual(marker.read_text(), "done")
        finally:
            if waiter.poll() is None:
                waiter.kill()
                waiter.wait(timeout=5)
            for pipe in (waiter.stdout, waiter.stderr):
                if pipe is not None:
                    pipe.close()

    def test_nested_cli_reentry_across_aliases_succeeds_without_deadlock(self) -> None:
        nested = subprocess.run(
            [
                sys.executable,
                str(LOCK_SCRIPT),
                "--owner",
                "outer-deploy",
                CORE_ID,
                "--",
                sys.executable,
                str(LOCK_SCRIPT),
                "--no-wait",
                "--owner",
                "inner-install",
                HW_UDID,
                "--",
                "/usr/bin/true",
            ],
            capture_output=True,
            text=True,
            env=os.environ.copy(),
            timeout=10,
            check=False,
        )
        self.assertEqual(nested.returncode, 0, nested.stderr)

    def test_refuses_symlinked_lock_directory_or_lock_file(self) -> None:
        real_target = self.base / "redirect-target"
        real_target.mkdir()
        symlink_dir = self.base / "symlink-locks"
        symlink_dir.symlink_to(real_target)

        os.environ["PLOZZ_DEVICE_LOCKS_DIR"] = str(symlink_dir)
        with self.assertRaises(lock_mod.DeviceLockSecurityError):
            with lock_mod.physical_device_lock(HW_UDID, wait=False):
                pass

        os.environ["PLOZZ_DEVICE_LOCKS_DIR"] = str(self.locks_dir)
        victim = self.base / "victim"
        victim.write_text("do-not-touch")
        (self.locks_dir / f"{HW_UDID}.lock").symlink_to(victim)
        cli = subprocess.run(
            [sys.executable, str(LOCK_SCRIPT), "--no-wait", CORE_ID, "--", "/usr/bin/true"],
            capture_output=True,
            text=True,
            env=os.environ.copy(),
            check=False,
        )
        self.assertEqual(cli.returncode, 75)
        self.assertIn("Refusing redirected", cli.stderr)


if __name__ == "__main__":
    unittest.main()
