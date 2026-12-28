#!/usr/bin/env python3
"""Offline coverage for pruning branches whose work has landed on main."""

from contextlib import contextmanager, redirect_stderr, redirect_stdout
import importlib.util
import io
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("prune_merged_branches", ROOT / "tools/prune-merged-branches.py")
PRUNE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(PRUNE)


def git(cwd, *args):
    env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@example.com",
               GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@example.com")
    return subprocess.run(["git", *args], cwd=cwd, env=env, check=True,
                          capture_output=True, text=True).stdout.strip()


@contextmanager
def chdir(path):
    previous = os.getcwd()
    os.chdir(path)
    try:
        yield
    finally:
        os.chdir(previous)


def run(work, *argv):
    out, err = io.StringIO(), io.StringIO()
    with chdir(work), redirect_stdout(out), redirect_stderr(err):
        code = PRUNE.main(list(argv))
    return code, out.getvalue(), err.getvalue()


class PruneMergedBranchesTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        git(self.root, "init", "--bare", "-b", "main", "origin.git")
        git(self.root, "clone", "origin.git", "work")
        self.work = self.root / "work"
        git(self.work, "checkout", "-b", "main")
        self.commit("base")

    def commit(self, name):
        (self.work / f"{name}.txt").write_text(name)
        git(self.work, "add", ".")
        git(self.work, "commit", "-m", name)
        return git(self.work, "rev-parse", "HEAD")

    def landed(self, branch):
        """Create branch with one commit from main and merge it with a merge commit."""
        git(self.work, "checkout", "-b", branch, "main")
        self.commit(branch.replace("/", "-"))
        git(self.work, "checkout", "main")
        git(self.work, "merge", "--no-ff", "-m", f"Merge {branch}", branch)

    def push(self):
        git(self.work, "push", "origin", "--all")

    def remote_branches(self):
        lines = git(self.work, "ls-remote", "--heads", "origin").splitlines()
        return {line.split("refs/heads/")[1] for line in lines}

    def test_push_only_removes_branches_it_brought_in(self):
        self.landed("earlier")
        git(self.work, "branch", "fresh")
        before = git(self.work, "rev-parse", "main")
        for branch in ("landed", "kept-pr", "release/2"):
            self.landed(branch)
        git(self.work, "checkout", "-b", "unmerged", "main")
        self.commit("unmerged")
        git(self.work, "checkout", "main")
        self.push()

        code, out, _ = run(self.work, "--remote", "origin", "--landed-since", before,
                           "--keep", "kept-pr")
        self.assertEqual(code, 0)
        self.assertIn("would delete  origin/landed", out)
        self.assertEqual(self.remote_branches(),
                         {"main", "earlier", "fresh", "kept-pr", "release/2", "unmerged", "landed"})

        code, out, _ = run(self.work, "--remote", "origin", "--landed-since", before,
                           "--keep", "kept-pr", "--apply")
        self.assertEqual(code, 0)
        self.assertEqual(self.remote_branches(),
                         {"main", "earlier", "fresh", "kept-pr", "release/2", "unmerged"})
        self.assertIn("1 deleted", out)

    def test_sweep_removes_every_landed_branch_but_keeps_protected_and_unmerged(self):
        for branch in ("one", "two", "release/1"):
            self.landed(branch)
        git(self.work, "checkout", "-b", "unmerged", "main")
        self.commit("unmerged")
        self.push()

        code, _, _ = run(self.work, "--remote", "origin", "--apply")
        self.assertEqual(code, 0)
        self.assertEqual(self.remote_branches(), {"main", "release/1", "unmerged"})

    def test_missing_previous_commit_deletes_nothing(self):
        self.landed("one")
        self.push()
        for since in ("0" * 40, "f" * 40):
            code, out, _ = run(self.work, "--remote", "origin", "--landed-since", since, "--apply")
            self.assertEqual(code, 0)
            self.assertIn("no branch counts as landed", out)
        self.assertIn("one", self.remote_branches())

    def test_stale_tip_is_not_deleted(self):
        self.landed("one")
        self.push()
        stale = git(self.work, "rev-parse", "origin/one")
        git(self.work, "checkout", "one")
        self.commit("later")
        git(self.work, "push", "origin", "one")
        with chdir(self.work), self.assertRaises(subprocess.CalledProcessError):
            PRUNE.delete(Mock(remote="origin"), "remote", "one", stale)
        self.assertIn("one", self.remote_branches())

    def test_local_prune_keeps_checked_out_unmerged_and_prewarm_branches(self):
        for branch in ("done", "in-worktree", "copilot/prewarm/x"):
            self.landed(branch)
        git(self.work, "checkout", "-b", "unmerged", "main")
        self.commit("unmerged")
        git(self.work, "worktree", "add", str(self.root / "linked"), "in-worktree")
        self.push()

        code, out, _ = run(self.work, "--local", "--apply")
        self.assertEqual(code, 0)
        remaining = set(git(self.work, "branch", "--format=%(refname:short)").splitlines())
        self.assertEqual(remaining, {"main", "in-worktree", "copilot/prewarm/x", "unmerged"})
        self.assertIn("checked out at", out)

    def test_fetch_uses_live_main_and_never_trusts_a_stale_snapshot(self):
        self.landed("one")
        self.push()
        before = git(self.work, "rev-parse", "main")
        other = self.root / "other"
        git(self.root, "clone", "origin.git", "other")
        git(other, "checkout", "-b", "two", "origin/main")
        (other / "two.txt").write_text("two")
        git(other, "add", ".")
        git(other, "commit", "-m", "two")
        git(other, "checkout", "-B", "main", "origin/main")
        git(other, "merge", "--no-ff", "-m", "Merge two", "two")
        git(other, "push", "origin", "main", "two")

        code, out, _ = run(self.work, "--remote", "origin", "--fetch", "--landed-since", before)
        self.assertIn("would delete  origin/two", out)

        git(other, "push", "--force", "origin", f"{before}:refs/heads/main")
        code, out, _ = run(self.work, "--remote", "origin", "--fetch", "--landed-since", before, "--apply")
        self.assertEqual(code, 0)
        self.assertIn("two", self.remote_branches())

    def test_base_branch_itself_is_never_deleted(self):
        git(self.work, "checkout", "-b", "integration", "main")
        self.commit("integration")
        git(self.work, "checkout", "-b", "feature", "integration")
        self.commit("feature")
        git(self.work, "checkout", "integration")
        git(self.work, "merge", "--no-ff", "-m", "Merge feature", "feature")
        self.push()

        code, out, _ = run(self.work, "--remote", "origin", "--base", "origin/integration", "--apply")
        self.assertEqual(code, 0)
        self.assertIn("integration", self.remote_branches())
        self.assertNotIn("feature", self.remote_branches())
        self.assertIn("is the base", out)

    def test_local_branch_that_moved_is_not_deleted(self):
        self.landed("one")
        stale = git(self.work, "rev-parse", "one")
        git(self.work, "checkout", "one")
        self.commit("later")
        moved = git(self.work, "rev-parse", "one")
        git(self.work, "checkout", "main")
        with chdir(self.work), self.assertRaises(subprocess.CalledProcessError):
            PRUNE.delete(Mock(), "local", "one", stale)
        self.assertEqual(git(self.work, "rev-parse", "--verify", "one"), moved)

    def test_open_pull_request_lookup_fails_closed(self):
        self.landed("one")
        self.push()
        with patch.object(PRUNE, "open_pull_request_heads", side_effect=RuntimeError("no gh")):
            code, _, err = run(self.work, "--remote", "origin", "--keep-open-prs", "--apply")
        self.assertEqual(code, 1)
        self.assertIn("no gh", err)
        self.assertIn("one", self.remote_branches())

    def test_open_pull_request_heads_parse(self):
        result = Mock(returncode=0, stdout='[{"headRefName": "a"}, {"headRefName": "b"}]')
        with patch.object(PRUNE.subprocess, "run", return_value=result):
            self.assertEqual(PRUNE.open_pull_request_heads(), {"a", "b"})
        with patch.object(PRUNE.subprocess, "run", side_effect=FileNotFoundError("gh")):
            with self.assertRaises(RuntimeError):
                PRUNE.open_pull_request_heads()


if __name__ == "__main__":
    unittest.main()
