#!/usr/bin/env python3
"""Unit tests for tools/deploy-mac-preview.sh atomic replacement and restart."""

from __future__ import annotations

import os
from pathlib import Path
import plistlib
import shutil
import signal
import stat
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
DEPLOY_SCRIPT = ROOT / "tools/deploy-mac-preview.sh"


_COMPILED_STUB: Path | None = None


def _stub_binary(cache_dir: Path) -> Path:
    global _COMPILED_STUB
    if _COMPILED_STUB is not None and _COMPILED_STUB.is_file():
        return _COMPILED_STUB
    src_c = cache_dir / "stub.c"
    out_bin = cache_dir / "stub_bin"
    src_c.write_text("#include <unistd.h>\nint main(void) { sleep(120); return 0; }\n", encoding="utf-8")
    subprocess.run(["/usr/bin/cc", str(src_c), "-o", str(out_bin)], check=True, timeout=30)
    _COMPILED_STUB = out_bin
    return out_bin


FIXTURE_PREVIEW_ID = "com.example.plozz.preview-fixture"


def _make_fake_app(
    bundle_path: Path,
    *,
    stub: Path,
    bundle_id: str = FIXTURE_PREVIEW_ID,
    version: str = "2026.12.29",
    build: str = "9001",
    include_widget: bool = True,
) -> Path:
    macos_dir = bundle_path / "Contents/MacOS"
    macos_dir.mkdir(parents=True, exist_ok=True)
    info = {
        "CFBundleIdentifier": bundle_id,
        "CFBundleName": "PlozzFixture",
        "CFBundleDisplayName": "PlozzFixture",
        "CFBundleExecutable": "PlozzFixture",
        "CFBundleShortVersionString": version,
        "CFBundleVersion": build,
    }
    (bundle_path / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
    exec_path = macos_dir / "PlozzFixture"
    shutil.copyfile(stub, exec_path)
    exec_path.chmod(0o755)

    if include_widget:
        widget_appex = bundle_path / "Contents/PlugIns/PlozzMacWidgets.appex"
        widget_macos = widget_appex / "Contents/MacOS"
        widget_macos.mkdir(parents=True, exist_ok=True)
        w_info = {
            "CFBundleIdentifier": f"{bundle_id}.Widgets",
            "CFBundleName": "PlozzFixtureWidgets",
            "CFBundlePackageType": "XPC!",
            "CFBundleExecutable": "PlozzFixtureWidgets",
            "CFBundleShortVersionString": version,
            "CFBundleVersion": build,
        }
        (widget_macos.parent / "Info.plist").write_bytes(plistlib.dumps(w_info))
        w_exec = widget_macos / "PlozzFixtureWidgets"
        shutil.copyfile(stub, w_exec)
        w_exec.chmod(0o755)
        subprocess.run(["codesign", "-s", "-", "--force", str(widget_appex)], check=True, capture_output=True)
    subprocess.run(["codesign", "-s", "-", "--force", str(bundle_path)], check=True, capture_output=True)
    return bundle_path


class DeployMacPreviewTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="plozz-mac-preview-test-")
        self.addCleanup(self._tmp.cleanup)
        self.base = Path(self._tmp.name).resolve()
        self.stub = _stub_binary(self.base)
        self.apps_dir = self.base / "Applications"
        self.apps_dir.mkdir()
        self.locks_dir = self.base / "locks"
        self.locks_dir.mkdir()
        self._spawned: list[subprocess.Popen[bytes]] = []
        self.addCleanup(self._cleanup_procs)

        self.open_args_file = self.base / "open-args.txt"
        self.fake_open = self.base / "fake-open.py"
        self.fake_open.write_text(
            "#!/usr/bin/env python3\n"
            "from pathlib import Path\n"
            "import subprocess, sys\n"
            f"Path({str(self.open_args_file)!r}).write_text('\\n'.join(sys.argv[1:]) + '\\n', encoding='utf-8')\n"
            "app = Path(sys.argv[-1])\n"
            "subprocess.Popen(\n"
            "    [str(app / 'Contents/MacOS/PlozzFixture'), '120'],\n"
            "    stdin=subprocess.DEVNULL,\n"
            "    stdout=subprocess.DEVNULL,\n"
            "    stderr=subprocess.DEVNULL,\n"
            "    start_new_session=True,\n"
            ")\n",
            encoding="utf-8",
        )
        self.fake_open.chmod(stat.S_IRWXU)

    def _cleanup_procs(self) -> None:
        for proc in self._spawned:
            if proc.poll() is None:
                proc.kill()
                proc.wait(timeout=5)
        # Also sweep any backgrounded Plozz sleep child spawned by fake-open.sh under self.apps_dir
        out = subprocess.check_output(["ps", "-axww", "-o", "pid=,comm="], text=True)
        prefix = f"{self.apps_dir.resolve()}/"
        alt_prefix = f"{self.apps_dir}/"
        for line in out.splitlines():
            parts = line.strip().split(None, 1)
            if len(parts) == 2 and (parts[1].startswith(prefix) or parts[1].startswith(alt_prefix)):
                try:
                    os.kill(int(parts[0]), signal.SIGKILL)
                except OSError:
                    pass

    def _env(self, **extra: str) -> dict[str, str]:
        env = os.environ.copy()
        env.update(
            {
                "PLOZZ_DEVICE_LOCKS_DIR": str(self.locks_dir),
                "PLOZZ_SKIP_DEVICE_ALIAS_LOOKUP": "1",
                "PLOZZ_MAC_PREVIEW_EXPECTED_ID": FIXTURE_PREVIEW_ID,
                "PLOZZ_MAC_PREVIEW_SKIP_LSREGISTER": "1",
                "PLOZZ_MAC_PREVIEW_ASSUME_FRONTMOST": "0",
                "PLOZZ_MAC_PREVIEW_OPEN_BIN": str(self.fake_open),
            }
        )
        env.update(extra)
        return env

    def _start_bundle_proc(self, exec_path: Path) -> subprocess.Popen[bytes]:
        proc = subprocess.Popen([str(exec_path), "120"])
        self._spawned.append(proc)
        return proc

    def test_replaces_and_restarts_only_mac_preview_preserving_sibling_apps(self) -> None:
        dest = self.apps_dir / "PlozzFixture Preview.app"
        _make_fake_app(dest, stub=self.stub, build="9000")
        sibling = self.apps_dir / "PlozzFixture Direct.app"
        _make_fake_app(sibling, stub=self.stub, bundle_id="com.example.plozz.direct-fixture", build="8000")

        old_main = self._start_bundle_proc(dest / "Contents/MacOS/PlozzFixture")
        old_widget = self._start_bundle_proc(
            dest / "Contents/PlugIns/PlozzMacWidgets.appex/Contents/MacOS/PlozzFixtureWidgets"
        )
        sibling_proc = self._start_bundle_proc(sibling / "Contents/MacOS/PlozzFixture")

        new_src = self.base / "built/PlozzFixture.app"
        _make_fake_app(new_src, stub=self.stub, build="9001")

        res = subprocess.run(
            ["/bin/bash", str(DEPLOY_SCRIPT), "--no-build", "--app", str(new_src), "--dest", str(dest)],
            capture_output=True,
            text=True,
            env=self._env(),
            timeout=25,
            check=False,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("Deployed and restarted Plozz Mac Preview 2026.12.29 (9001)", res.stdout)
        self.assertIn("background-ready", res.stdout)

        # Old Preview main + widget processes were terminated.
        self.assertIsNotNone(old_main.wait(timeout=3))
        self.assertIsNotNone(old_widget.wait(timeout=3))
        # Sibling Direct app was NOT touched!
        self.assertIsNone(sibling_proc.poll())

        # Bundle plist updated to 9001 and zero staging dirs left behind.
        installed_info = plistlib.loads((dest / "Contents/Info.plist").read_bytes())
        self.assertEqual(installed_info["CFBundleVersion"], "9001")
        leftovers = [p.name for p in self.apps_dir.iterdir() if p.name.startswith(".plozz-mac-preview-stage")]
        self.assertEqual(leftovers, [])

        # Launched in background (-g) because Preview was not frontmost.
        open_args = self.open_args_file.read_text(encoding="utf-8").splitlines()
        self.assertEqual(open_args[0], "-g")

    def test_activate_flag_relaunches_in_foreground(self) -> None:
        dest = self.apps_dir / "PlozzFixture Preview.app"
        new_src = self.base / "built/PlozzFixture.app"
        _make_fake_app(new_src, stub=self.stub, build="9002")

        res = subprocess.run(
            [
                "/bin/bash",
                str(DEPLOY_SCRIPT),
                "--no-build",
                "--activate",
                "--app",
                str(new_src),
                "--dest",
                str(dest),
            ],
            capture_output=True,
            text=True,
            env=self._env(),
            timeout=25,
            check=False,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("activated", res.stdout)
        open_args = self.open_args_file.read_text(encoding="utf-8").splitlines()
        self.assertNotIn("-g", open_args)

    def test_no_launch_stops_old_process_and_skips_open(self) -> None:
        dest = self.apps_dir / "PlozzFixture Preview.app"
        _make_fake_app(dest, stub=self.stub, build="9000")
        old_main = self._start_bundle_proc(dest / "Contents/MacOS/PlozzFixture")

        new_src = self.base / "built/PlozzFixture.app"
        _make_fake_app(new_src, stub=self.stub, build="9003")

        res = subprocess.run(
            [
                "/bin/bash",
                str(DEPLOY_SCRIPT),
                "--no-build",
                "--no-launch",
                "--app",
                str(new_src),
                "--dest",
                str(dest),
            ],
            capture_output=True,
            text=True,
            env=self._env(),
            timeout=25,
            check=False,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIsNotNone(old_main.wait(timeout=3))
        self.assertFalse(self.open_args_file.exists())
        self.assertIn("launch skipped", res.stdout)

    def test_refuses_non_preview_destination_or_symlink(self) -> None:
        store_like = self.apps_dir / "PlozzFixtureStore.app"
        _make_fake_app(store_like, stub=self.stub, bundle_id="com.example.plozz.store-fixture", build="80")
        new_src = self.base / "built/PlozzFixture.app"
        _make_fake_app(new_src, stub=self.stub, build="9004")

        res = subprocess.run(
            ["/bin/bash", str(DEPLOY_SCRIPT), "--no-build", "--app", str(new_src), "--dest", str(store_like)],
            capture_output=True,
            text=True,
            env=self._env(),
            timeout=15,
            check=False,
        )
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("refusing to overwrite", res.stderr)

        symlink_dest = self.apps_dir / "Symlink Preview.app"
        symlink_dest.symlink_to(store_like)
        res_sym = subprocess.run(
            ["/bin/bash", str(DEPLOY_SCRIPT), "--no-build", "--app", str(new_src), "--dest", str(symlink_dest)],
            capture_output=True,
            text=True,
            env=self._env(),
            timeout=15,
            check=False,
        )
        self.assertNotEqual(res_sym.returncode, 0)
        self.assertIn("symlinked destination", res_sym.stderr)


if __name__ == "__main__":
    unittest.main()
