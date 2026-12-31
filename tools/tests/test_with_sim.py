#!/usr/bin/env python3
"""Unit tests for tools/with-sim.py warm simulator pool and xcbuild.sh test-without-building."""

from __future__ import annotations

import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import time
import unittest


ROOT = Path(__file__).resolve().parents[2]
WITH_SIM = ROOT / "tools/with-sim.py"
XCBUILD = ROOT / "tools/xcbuild.sh"


class WithSimAndFastTestTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="plozz-with-sim-test-")
        self.addCleanup(self._tmp.cleanup)
        self.base = Path(self._tmp.name)
        self.pool_dir = self.base / "pool"
        self.pool_dir.mkdir()

    def _env(self, **extra: str) -> dict[str, str]:
        env = os.environ.copy()
        env["PLOZZ_SIM_POOL_DIR"] = str(self.pool_dir)
        env["PLOZZ_WITH_SIM_TEST_UDID"] = "11111111-2222-3333-4444-555555555555"
        env.update(extra)
        return env

    def test_exports_sim_ids_and_normalizes_aliases(self) -> None:
        for alias, expect_ios, expect_pool in [
            ("tvos", False, "Plozz-Pool-tv-0"),
            ("ios", True, "Plozz-Pool-iphone-0"),
            ("ipad", True, "Plozz-Pool-ipad-0"),
        ]:
            with self.subTest(alias=alias):
                res = subprocess.run(
                    [
                        sys.executable,
                        str(WITH_SIM),
                        alias,
                        "--",
                        sys.executable,
                        "-c",
                        "import json, os; print(json.dumps({'sim': os.environ.get('PLOZZ_SIM_ID'), 'ios': os.environ.get('PLOZZ_IOS_SIM_ID'), 'pool': os.environ.get('PLOZZ_SIM_POOL_NAME')}))",
                    ],
                    capture_output=True,
                    text=True,
                    env=self._env(),
                    timeout=10,
                    check=False,
                )
                self.assertEqual(res.returncode, 0, res.stderr)
                out = json.loads(res.stdout.strip())
                self.assertEqual(out["sim"], "11111111-2222-3333-4444-555555555555")
                self.assertEqual(out["pool"], expect_pool)
                if expect_ios:
                    self.assertEqual(out["ios"], "11111111-2222-3333-4444-555555555555")

    def test_serializes_concurrent_callers_on_same_pool_slot(self) -> None:
        marker = self.base / "ran.txt"
        holder = subprocess.Popen(
            [
                sys.executable,
                str(WITH_SIM),
                "tvos",
                "--",
                sys.executable,
                "-c",
                "import sys; print('HELD', flush=True); sys.stdin.readline()",
            ],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            env=self._env(),
        )
        try:
            assert holder.stdout is not None
            self.assertEqual(holder.stdout.readline().strip(), "HELD")
            waiter = subprocess.Popen(
                [
                    sys.executable,
                    str(WITH_SIM),
                    "tv",
                    "--",
                    sys.executable,
                    "-c",
                    f"from pathlib import Path; Path({str(marker)!r}).write_text('ok')",
                ],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                env=self._env(),
            )
            try:
                assert waiter.stderr is not None
                line = waiter.stderr.readline()
                self.assertIn("Waiting for warm tv simulator pool lock", line)
                self.assertFalse(marker.exists())
                assert holder.stdin is not None
                holder.stdin.write("\n")
                holder.stdin.flush()
                self.assertEqual(waiter.wait(timeout=10), 0)
                self.assertEqual(marker.read_text(), "ok")
            finally:
                if waiter.poll() is None:
                    waiter.kill()
                    waiter.wait(timeout=5)
                for p in (waiter.stdout, waiter.stderr):
                    if p:
                        p.close()
        finally:
            if holder.poll() is None:
                holder.kill()
                holder.wait(timeout=5)
            for p in (holder.stdin, holder.stdout, holder.stderr):
                if p:
                    p.close()

    def test_refuses_symlinked_pool_dir(self) -> None:
        target = self.base / "real"
        target.mkdir()
        sym = self.base / "sym-pool"
        sym.symlink_to(target)
        res = subprocess.run(
            [sys.executable, str(WITH_SIM), "tvos", "--", "/usr/bin/true"],
            capture_output=True,
            text=True,
            env=self._env(PLOZZ_SIM_POOL_DIR=str(sym)),
            check=False,
        )
        self.assertEqual(res.returncode, 75)
        self.assertIn("refusing redirected", res.stderr)

    def test_xcbuild_test_without_building_skips_build_for_testing(self) -> None:
        bin_dir = self.base / "bin"
        bin_dir.mkdir()
        calls_file = self.base / "xcodebuild-calls.jsonl"
        fake_xb = bin_dir / "xcodebuild"
        fake_xb.write_text(
            "#!/usr/bin/env python3\n"
            "import json, sys\n"
            f"with open({str(calls_file)!r}, 'a', encoding='utf-8') as fh:\n"
            "    fh.write(json.dumps(sys.argv[1:]) + '\\n')\n",
            encoding="utf-8",
        )
        fake_xb.chmod(stat.S_IRWXU)

        # Create a fake built .xctestrun manifest inside .build/xcbuild/macos-debug/Build/Products
        manifest_dir = ROOT / ".build/xcbuild/macos-debug/Build/Products"
        manifest_dir.mkdir(parents=True, exist_ok=True)
        manifest = manifest_dir / "PlozzMac_macosx27.0-arm64.xctestrun"
        created_manifest = not manifest.exists()
        if created_manifest:
            manifest.write_text("<plist/>", encoding="utf-8")
            self.addCleanup(lambda: manifest.unlink(missing_ok=True))

        env = os.environ.copy()
        env["PATH"] = f"{bin_dir}:{env.get('PATH', '')}"
        res = subprocess.run(
            [
                "/bin/bash",
                str(XCBUILD),
                "macos",
                "-scheme",
                "PlozzMac",
                "test-without-building",
                "-only-testing:PlozzMacTests/MacSeriesTests",
            ],
            capture_output=True,
            text=True,
            env=env,
            timeout=20,
            check=False,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        calls = [json.loads(line) for line in calls_file.read_text(encoding="utf-8").splitlines()]
        self.assertEqual(len(calls), 1)
        self.assertEqual(calls[0][0], "test-without-building")
        self.assertIn("-only-testing:PlozzMacTests/MacSeriesTests", calls[0])


if __name__ == "__main__":
    unittest.main()
