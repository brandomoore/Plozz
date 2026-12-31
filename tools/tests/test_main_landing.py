import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

PATH = Path(__file__).resolve().parents[1] / "main-landing.py"
sys.path.insert(0, str(PATH.parent))
SPEC = importlib.util.spec_from_file_location("main_landing", PATH)
MAIN = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MAIN)
SPEC = importlib.util.spec_from_file_location("verify_change", PATH.with_name("verify-change.py"))
VERIFY = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(VERIFY)


class MainLandingTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name) / "repo"
        subprocess.run(["git", "init", "-q", self.root], check=True)
        subprocess.run(["git", "-C", self.root, "-c", "user.name=Fixture",
                        "-c", "user.email=fixture@example.invalid", "-c", "commit.gpgSign=false",
                        "commit", "--allow-empty", "-qm", "fixture"], check=True)
        self.worktree = Path(self.temporary.name) / "linked"
        subprocess.run(["git", "-C", self.root, "worktree", "add", "-qb", "feature", self.worktree], check=True)

    def child(self, *, pass_fds=(), keep_environment=False):
        env = dict(os.environ)
        if not keep_environment:
            env.pop("PLOZZ_MAIN_LANDING_FD", None)
        code = (
            "import importlib.util,pathlib;"
            f"s=importlib.util.spec_from_file_location('m',{str(PATH)!r});"
            "m=importlib.util.module_from_spec(s);s.loader.exec_module(m);"
            f"\nwith m.landing(pathlib.Path({str(self.worktree)!r}),timeout=0): print('acquired')"
        )
        return subprocess.run([sys.executable, "-c", code], env=env, pass_fds=pass_fds,
                              capture_output=True, text=True, timeout=10)

    def test_linked_worktrees_share_lock_and_release_after_failure(self):
        with self.assertRaisesRegex(RuntimeError, "owned failure"):
            with MAIN.landing(self.root):
                blocked = self.child()
                self.assertNotEqual(blocked.returncode, 0)
                self.assertIn("deadline", blocked.stderr)
                raise RuntimeError("owned failure")
        self.assertEqual(self.child().returncode, 0)

    def test_nested_hook_reenters_without_releasing_parent_lock(self):
        with MAIN.landing(self.root) as fd:
            nested = self.child(pass_fds=(fd,), keep_environment=True)
            self.assertEqual(nested.returncode, 0, nested.stderr)
            self.assertNotEqual(self.child().returncode, 0)
        self.assertEqual(self.child().returncode, 0)

    def test_real_git_push_preserves_parent_lock_into_hook(self):
        remote = Path(self.temporary.name) / "remote.git"
        subprocess.run(["git", "init", "--bare", "-q", remote], check=True)
        hooks = self.root / "hooks"
        hooks.mkdir()
        hook = hooks / "pre-push"
        hook.write_text(
            f"#!{sys.executable}\n"
            "import importlib.util,pathlib\n"
            f"s=importlib.util.spec_from_file_location('landing',{str(PATH)!r})\n"
            "m=importlib.util.module_from_spec(s);s.loader.exec_module(m)\n"
            f"with m.landing(pathlib.Path({str(self.root)!r}),timeout=0): print('hook reentered')\n"
        )
        hook.chmod(0o755)
        with MAIN.landing(self.root) as fd:
            result = subprocess.run(
                ["git", "-c", f"core.hooksPath={hooks}", "push", str(remote), "HEAD:main"],
                cwd=self.root, pass_fds=(fd,), capture_output=True, text=True, timeout=10,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("hook reentered", result.stdout)
            self.assertNotEqual(self.child().returncode, 0)

    def test_forged_or_closed_inherited_descriptor_fails(self):
        with patch.dict(os.environ, {"PLOZZ_MAIN_LANDING_FD": "99999"}):
            with self.assertRaises(OSError):
                with MAIN.landing(self.root):
                    self.fail("invalid ownership accepted")

    def test_feature_push_never_waits_for_main_or_runs_gates(self):
        with patch.object(MAIN, "landing") as lock, patch.object(MAIN.subprocess, "run") as run:
            MAIN.pre_push(self.root, "refs/heads/feature a refs/heads/feature b\n")
        lock.assert_not_called()
        run.assert_not_called()

    def test_main_push_keeps_all_localization_gates_and_inherited_lock(self):
        with patch.object(MAIN.subprocess, "check_output", return_value=".git\n"), \
                patch.object(MAIN.subprocess, "run") as run:
            MAIN.pre_push(self.root, "refs/heads/feature a refs/heads/main b\n")
        commands = [call.args[0] for call in run.call_args_list]
        self.assertEqual(len(commands), 5)
        self.assertEqual(commands[0], [sys.executable, "tools/testflight-resolutions.py", "--lint", "b", "a"])
        self.assertEqual(commands[1], [sys.executable, "tools/verify-change.py", "--require", "b", "a"])
        self.assertEqual(commands[2], ["tools/l10n-guard.sh"])
        self.assertIn("--validate-only", commands[3])
        self.assertNotIn("--reuse-if-unchanged", commands[3])
        self.assertIn("--check-snapshot", commands[4])
        self.assertTrue(all(call.kwargs["pass_fds"] for call in run.call_args_list))

    def test_main_requires_both_mobile_surfaces_for_the_exact_change(self):
        def commit(text):
            path = self.root / "Sources/Mobile/Player.swift"
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
            subprocess.run(["git", "add", "."], cwd=self.root, check=True)
            subprocess.run(["git", "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                            "-c", "commit.gpgSign=false", "commit", "-qm", "play"], cwd=self.root, check=True)
            return VERIFY.git("rev-parse", "HEAD")

        def run(*args):
            with patch.object(sys, "argv", ["verify-change.py", *args]):
                VERIFY.main()

        def roots(scope):
            return set(), {"Sources/Mobile"} if scope == "ios-build" else set()

        with patch.object(VERIFY, "ROOT", self.root), patch.object(VERIFY, "phase_graph", return_value=roots):
            base = VERIFY.git("rev-parse", "HEAD")
            page = self.root / "docs/features/video.md"
            page.parent.mkdir(parents=True)
            page.write_text("- `play-item` Play an item.\n")
            (self.root / ".gitignore").write_text(".build/\n")
            head = commit("func play() {}")
            with self.assertRaisesRegex(ValueError, "before landing"):
                run("--require", base, head)
            with self.assertRaisesRegex(ValueError, "feature map"):
                run("--base", base, "--internal", "not visible")
            evidence = self.root / ".build/phone.log"
            evidence.parent.mkdir()
            evidence.write_text("Tapped Play; frames advanced")
            check = ["--base", base, "--journey", "play-item", "--manual", "iphone", str(evidence), "Play started"]
            with self.assertRaisesRegex(ValueError, "ipad"):
                run(*check)
            run(*check, "--unaffected", "ipad", "Only the phone orientation control changed")
            run("--require", base, head)
            evidence.write_text("different run")
            with self.assertRaisesRegex(ValueError, "manual evidence"):
                run("--require", base, head)
            with self.assertRaisesRegex(ValueError, "before landing"):
                run("--require", base, commit("func play() { start() }"))

    def test_hosted_evidence_needs_a_current_full_pass_and_uses_device_model_not_name(self):
        bundle = self.root / "Test.xcresult"
        bundle.mkdir()
        (self.root / "source.sha256").write_text("original")
        summary = dict(result="Passed", passedTests=1, totalTestCount=1, testFailures=[],
                       failedTests=0, skippedTests=0, expectedFailures=0,
                       devicesAndConfigurations=[dict(passedTests=1, device=dict(
                           deviceName="iPhone", platform="iOS Simulator", modelName="iPad Pro"))])
        with patch.object(VERIFY.subprocess, "check_output", return_value=json.dumps(summary)):
            self.assertEqual(VERIFY.hosted(bundle, "original"), "ipad")
            with self.assertRaisesRegex(ValueError, "Stale"):
                VERIFY.hosted(bundle, "edited")
        for change in (dict(result="Failed"), dict(skippedTests=1, totalTestCount=2),
                       dict(passedTests=0, totalTestCount=0), dict(devicesAndConfigurations=[])):
            with self.subTest(change=change), patch.object(
                VERIFY.subprocess, "check_output", return_value=json.dumps(summary | change)
            ), self.assertRaisesRegex(ValueError, "only passing"):
                VERIFY.hosted(bundle, "original")
