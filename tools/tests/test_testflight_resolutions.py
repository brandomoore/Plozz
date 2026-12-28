#!/usr/bin/env python3
"""Offline regression coverage for the hosted, delivery-gated issue watcher."""

import copy
from contextlib import redirect_stderr, redirect_stdout
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import Mock, patch

from test_testflight_discord import Apple, build, catalog_fixture
from test_discord_bridge import Discord, GitHub, THREAD, SECOND, thread, message, synchronize


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("testflight_resolutions", ROOT / "tools/testflight-resolutions.py")
APP = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(APP)
BRIDGE = APP.BRIDGE
FIX = {"issue": 177, "commit": "a" * 40, "platforms": ["iOS", "tvOS"]}


def release(number="59.4", platforms=("TV_OS", "IOS")):
    return {
        "build": number, "platforms": set(platforms), "marketing": "2026.9.25",
        "version": "2026.10.21", "source": "b" * 40, "tag": APP.NOTES.release_tag(number),
    }


class ResolutionGitHub:
    def __init__(self):
        self.issue = {
            "number": 177, "state": "open", "state_reason": None,
            "updated_at": "2026-10-21T01:00:00Z", "labels": [{"name": "bug"}],
        }
        self.comments = []
        self.events = []
        self.writes = []
        self.fail_after_comment = False
        self.fail_before_close = False
        self.fail_after_close = False
        self.label_exists = True

    def pages(self, path):
        return copy.deepcopy(self.events if path.endswith("/events") else self.comments)

    def call(self, method, path, data=None):
        if method == "GET":
            if "/labels/" in path:
                if not self.label_exists:
                    raise BRIDGE.APIError("GitHub", "GET", 404)
                return {"name": APP.AWAITING_LABEL}
            return copy.deepcopy(self.issue)
        self.writes.append((method, path, copy.deepcopy(data)))
        if method == "POST" and path.endswith("/comments"):
            comment = {
                "id": len(self.comments) + 1, "body": data["body"],
                "user": {"login": BRIDGE.GITHUB_BOT},
                "issue_url": f"https://api.github.com/repos/{BRIDGE.REPO}/issues/177",
                "created_at": "2026-10-21T02:00:00Z",
            }
            self.comments.append(comment)
            if self.fail_after_comment:
                self.fail_after_comment = False
                raise BRIDGE.TransientBridgeError("Ambiguous comment write")
            return copy.deepcopy(comment)
        if method == "PATCH" and "/comments/" in path:
            comment = next(c for c in self.comments if c["id"] == int(path.rsplit("/", 1)[1]))
            comment.update(data)
            return copy.deepcopy(comment)
        if method == "POST" and path.endswith("/labels"):
            if "/issues/" not in path:
                self.label_exists = True
                return data
            self.issue["labels"].extend({"name": name} for name in data["labels"])
            return copy.deepcopy(self.issue["labels"])
        if method == "DELETE":
            self.issue["labels"] = [label for label in self.issue["labels"] if label["name"] != APP.AWAITING_LABEL]
            return None
        if method == "PATCH":
            if self.fail_before_close:
                self.fail_before_close = False
                raise BRIDGE.BridgeError("Close rejected")
            self.issue.update(data)
            if self.fail_after_close:
                self.fail_after_close = False
                raise BRIDGE.BridgeError("Ambiguous close")
            return copy.deepcopy(self.issue)
        raise AssertionError((method, path))


def resolve(github, releases=(), publish=True, fixes=None):
    with (
        redirect_stdout(io.StringIO()),
        patch.object(APP, "ancestor", return_value=True),
        patch.object(APP, "reverted", return_value=False),
        patch.object(APP, "git", return_value="2026-10-20T00:00:00+00:00"),
    ):
        APP.resolve_issues(github, fixes or [FIX], list(releases), publish=publish)


class ResolutionTests(unittest.TestCase):
    def test_quarantine_warns_but_service_errors_still_fail_after_processing_main(self):
        for unavailable in (False, True):
            with (self.subTest(unavailable=unavailable),
                  patch("sys.argv", ["watcher", "--mode", "check"]),
                  patch.dict("os.environ", {"DISCORD_BRIDGE_ENABLED": "false", "GITHUB_ACTIONS": "false"}),
                  patch.object(BRIDGE, "API"), patch.object(APP.ANNOUNCEMENTS, "apple_token"),
                  patch.object(APP.NOTES, "build_parts"),
                  patch.object(APP, "delivered_releases", return_value=[],
                               side_effect=APP.Error("Apple unavailable") if unavailable else None),
                  patch.object(APP, "declared_fixes", return_value=([FIX], ["competing declarations"])),
                  patch.object(APP, "resolve_issues") as resolve_main,
                  redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()) as diagnostics):
                self.assertEqual(APP.main(), int(unavailable))
                self.assertIn("WARNING: competing declarations", diagnostics.getvalue())
                resolve_main.assert_called_once()
                self.assertEqual(resolve_main.call_args.args[1:], ([FIX], []))
                self.assertEqual(resolve_main.call_args.kwargs["delivery_known"], not unavailable)

    def test_recovery_rediscovers_a_comment_after_lost_response(self):
        github = ResolutionGitHub()
        github.fail_after_comment = True
        with (patch.object(BRIDGE, "API", return_value=github),
              patch.object(APP.ANNOUNCEMENTS, "apple_token"), patch.object(APP.NOTES, "build_parts"),
              patch.object(APP, "delivered_releases", return_value=[release()]),
              patch.object(APP, "declared_fixes", return_value=([FIX], [])),
              patch.object(APP, "git", return_value="2026-10-20T00:00:00+00:00"),
              patch.object(APP, "ancestor", return_value=True), patch.object(APP, "reverted", return_value=False),
              patch.dict("os.environ", {"TESTFLIGHT_RESOLUTION_ENABLED": "true", "DISCORD_BRIDGE_ENABLED": "false"}),
              patch("sys.argv", ["watcher", "--mode", "sync", "--recover"]),
              patch.object(APP.time, "sleep") as sleep, redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO())):
            self.assertEqual(APP.main(), 0)
        sleep.assert_called_once_with(20)
        self.assertEqual(len(github.comments), 1)
        self.assertEqual(github.issue["state"], "closed")

    def test_retry_budget_and_permanent_errors_surface_in_actions(self):
        outage = BRIDGE.APIError("App Store Connect", "GET", 503)
        denied = BRIDGE.APIError("GitHub", "PATCH", 403)
        for failures, expected in (([outage], 2), ([denied], 1), ([outage, denied], 1)):
            def fail(_):
                BRIDGE.raise_sync_failures([(e, str(e)) for e in failures])
            with (self.subTest(failures=failures), patch.object(APP, "synchronize", side_effect=fail) as sync,
                  patch("sys.argv", ["watcher", "--recover"]), patch.object(APP.time, "sleep"),
                  patch.dict("os.environ", {"GITHUB_ACTIONS": "true"}), redirect_stdout(io.StringIO()) as log):
                self.assertEqual(APP.main(), 1)
                self.assertEqual(sync.call_count, expected)
                self.assertIn("::error::", log.getvalue())

    def test_expired_build_does_not_strand_a_failed_main_close(self):
        github = ResolutionGitHub()
        github.fail_before_close = True
        with self.assertRaises(BRIDGE.BridgeError):
            resolve(github, [release()])
        resolve(github)
        self.assertEqual((len(github.comments), github.issue["state"]), (1, "closed"))

    def test_merged_fix_closes_and_marks_awaiting_release_once(self):
        github = ResolutionGitHub()
        github.label_exists = False
        resolve(github)
        self.assertEqual(github.issue["state"], "closed")
        self.assertEqual(github.issue["state_reason"], "completed")
        self.assertIn({"name": APP.AWAITING_LABEL}, github.issue["labels"])
        self.assertIn("next TestFlight release", github.comments[0]["body"])
        self.assertNotIn("has reached external", github.comments[0]["body"])
        count = len(github.writes)
        resolve(github)
        self.assertEqual(len(github.writes), count)

    def test_partial_delivery_updates_closed_issue_then_posts_one_build_comment(self):
        github = ResolutionGitHub()
        resolve(github, [release(platforms=("TV_OS",))])
        self.assertEqual(github.issue["state"], "closed")
        self.assertIn("build 59.4", github.comments[0]["body"])
        self.assertIn("next TestFlight release for iPhone and iPad", github.comments[0]["body"])
        resolve(github, [release()])
        self.assertEqual(github.issue["state"], "closed")
        self.assertEqual(github.issue["state_reason"], "completed")
        self.assertEqual(len(github.comments), 2, "Delivery must create a notification, not only edit an old comment.")
        self.assertNotIn({"name": APP.AWAITING_LABEL}, github.issue["labels"])
        self.assertIn({"name": "bug"}, github.issue["labels"])
        self.assertIn("Apple TV", github.comments[-1]["body"])
        self.assertIn("iPhone and iPad", github.comments[-1]["body"])
        count = len(github.writes)
        resolve(github, [release()])
        self.assertEqual(len(github.writes), count)

    def test_each_platform_retains_its_first_observed_delivered_build(self):
        github = ResolutionGitHub()
        resolve(github, [release("59.4", ("TV_OS",))])
        resolve(github, [release("59.5")])
        receipt = BRIDGE.release_resolution(github.comments[-1], 177)
        self.assertEqual(receipt["deliveries"]["tvOS"]["build"], "59.4")
        self.assertEqual(receipt["deliveries"]["iOS"]["build"], "59.5")

    def test_followup_fix_before_release_notifies_the_already_closed_issue(self):
        github = ResolutionGitHub()
        resolve(github)
        followup = {**FIX, "commit": "c" * 40}
        resolve(github, [release()], fixes=[followup])
        receipt = BRIDGE.release_resolution(github.comments[-1], FIX["issue"])
        self.assertEqual((receipt["commit"], receipt["status"]), (followup["commit"], "delivered"))
        self.assertNotIn({"name": APP.AWAITING_LABEL}, github.issue["labels"])

    def test_expired_partial_delivery_waits_and_later_creates_a_new_delivery_notification(self):
        github = ResolutionGitHub()
        resolve(github, [release("59.4", ("TV_OS",))])
        resolve(github, [release("59.5", ("IOS",))])
        self.assertEqual(github.issue["state"], "closed")
        self.assertEqual(len(github.comments), 1)
        self.assertEqual(BRIDGE.release_resolution(github.comments[0], 177)["status"], "awaiting_release")
        resolve(github, [release("59.5")])
        self.assertEqual(github.issue["state"], "closed")
        self.assertEqual(len(github.comments), 2)
        self.assertEqual(BRIDGE.release_resolution(github.comments[-1], 177)["status"], "delivered")

    def test_platform_specific_fix_does_not_wait_for_unaffected_platform(self):
        github = ResolutionGitHub()
        resolve(github, [release(platforms=("TV_OS",))], fixes=[{**FIX, "platforms": ["tvOS"]}])
        self.assertEqual(github.issue["state"], "closed")

    def test_checks_are_read_only(self):
        github = ResolutionGitHub()
        resolve(github, [release()], publish=False)
        self.assertEqual(github.writes, [])

    def test_source_without_fix_or_with_revert_never_closes(self):
        for include, reverted in ((False, False), (True, True)):
            github = ResolutionGitHub()
            with (
                patch.object(APP, "ancestor", return_value=include),
                patch.object(APP, "reverted", return_value=reverted),
                patch.object(APP, "git", return_value="2026-10-20T00:00:00+00:00"),
                redirect_stdout(io.StringIO()),
            ):
                APP.resolve_issues(github, [FIX], [release()], publish=True)
            self.assertEqual(github.issue["state"], "open")

    def test_branch_only_fix_waits_for_all_affected_platforms(self):
        github = ResolutionGitHub()
        with (patch.object(APP, "ancestor", side_effect=lambda commit, source: source != "HEAD"),
              patch.object(APP, "reverted", return_value=False),
              patch.object(APP, "git", return_value="2026-10-20T00:00:00+00:00")):
            APP.resolve_issues(github, [FIX], [release(platforms=("IOS",))], publish=True)
            self.assertEqual(github.issue["state"], "open")
            self.assertNotIn("on `main`", github.comments[0]["body"])
            APP.resolve_issues(github, [FIX], [release()], publish=True)
            self.assertEqual(github.issue["state"], "closed")

    def test_ambiguous_notification_does_not_duplicate_and_failed_close_recovers(self):
        for field in ("fail_after_comment", "fail_before_close", "fail_after_close"):
            with self.subTest(field=field):
                github = ResolutionGitHub()
                setattr(github, field, True)
                with self.assertRaises(BRIDGE.BridgeError):
                    resolve(github, [release()])
                resolve(github, [release()])
                self.assertEqual(github.issue["state"], "closed")
                self.assertEqual(len(github.comments), 1)

    def test_reopened_issue_is_not_closed_again_by_same_fix(self):
        github = ResolutionGitHub()
        resolve(github, [release()])
        github.issue.update(state="open", state_reason="reopened")
        github.events.append({"event": "reopened", "created_at": "2026-10-21T03:00:00Z"})
        count = len(github.writes)
        resolve(github, [release()])
        self.assertEqual(github.issue["state"], "open")
        self.assertEqual(len(github.writes), count)

    def test_previously_closed_issues_are_not_backfilled_or_reopened(self):
        github = ResolutionGitHub()
        github.issue.update(state="closed", state_reason="not_planned")
        resolve(github, [release()])
        self.assertEqual(github.writes, [])

    def test_reopen_before_first_receipt_is_respected(self):
        github = ResolutionGitHub()
        github.events.append({"event": "reopened", "created_at": "2026-10-21T01:00:00Z"})
        resolve(github, [release()])
        self.assertEqual(github.writes, [])

    def test_reopen_during_delivery_notification_does_not_close(self):
        github = ResolutionGitHub()
        original = github.call

        def reopened(method, path, data=None):
            if method == "POST" and path.endswith("/comments"):
                github.events.append({"event": "reopened", "created_at": "2026-10-21T01:59:00Z"})
            return original(method, path, data)

        with patch.object(github, "call", side_effect=reopened):
            resolve(github, [release()])
        self.assertEqual(github.issue["state"], "open")

    def test_new_declaration_after_reopen_can_resolve(self):
        github = ResolutionGitHub()
        github.events.append({"event": "reopened", "created_at": "2026-10-19T01:00:00Z"})
        resolve(github, [release()])
        self.assertEqual(github.issue["state"], "closed")

    def test_human_cannot_forge_a_receipt_or_duplicate_bot_records(self):
        github = ResolutionGitHub()
        resolve(github)
        github.comments[0]["user"]["login"] = "someone"
        resolve(github, [release()])
        self.assertEqual(len(github.comments), 1, "A human receipt cannot enroll a closed issue.")
        other = ResolutionGitHub()
        resolve(other)
        other.comments.append(copy.deepcopy(other.comments[0]))
        with self.assertRaisesRegex(BRIDGE.BridgeError, "duplicate release records"):
            resolve(other, [release()])

    def test_concurrent_issue_change_defers_writes(self):
        github = ResolutionGitHub()
        original = github.call
        reads = 0

        def changed(method, path, data=None):
            nonlocal reads
            if method == "GET" and path.endswith("/issues/177"):
                reads += 1
                if reads == 2:
                    github.issue["updated_at"] = "2026-10-21T04:00:00Z"
            return original(method, path, data)

        with patch.object(github, "call", side_effect=changed):
            resolve(github, [release()])
        self.assertEqual(github.writes, [])


class SourceTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.patch = patch.object(APP, "ROOT", self.root)
        self.patch.start()
        self.addCleanup(self.patch.stop)
        self.run_git("init", "-q")
        self.run_git("config", "user.email", "test@example.invalid")
        self.run_git("config", "user.name", "Test")
        self.run_git("config", "core.hooksPath", "/dev/null")
        path = self.root / "App/Resources/ReleaseNotes.json"
        path.parent.mkdir(parents=True)
        path.write_text(json.dumps(catalog_fixture()))
        self.run_git("add", ".")
        self.run_git("commit", "-qm", "Baseline")

    def run_git(self, *args):
        return subprocess.run(
            ["git", *args], cwd=self.root, check=True, capture_output=True, text=True,
        ).stdout.strip()

    def commit(self, message):
        self.run_git("commit", "--allow-empty", "-qm", message)
        return self.run_git("rev-parse", "HEAD")

    def test_only_explicit_full_fix_trailers_are_declarations(self):
        self.commit("Related changes\n\nRefs #177")
        self.assertEqual(APP.declared_fixes(), ([], []))
        first = self.commit("Fix episode entry\n\nRefs #177\n\nTestFlight-Fix: #177 [tvOS]")
        self.assertEqual(APP.declared_fixes(), ([{"issue": 177, "commit": first, "platforms": ["tvOS"]}], []))
        latest = self.commit("Follow-up fix\n\nRefs #177\n\nTestFlight-Issue: 177 [tvOS,iOS]")
        self.assertEqual(APP.declared_fixes(), ([{**FIX, "commit": latest}], []))
        spaced = self.commit("Follow-up\n\nTestFlight-Issue: 177 [tvOS, iOS]")
        self.assertEqual(APP.declared_fixes(), ([{**FIX, "commit": spaced}], []))

    def test_malformed_trailer_and_standard_revert_fail_closed(self):
        fixed = self.commit("Fix\n\nTestFlight-Fix: #177 [tvOS]")
        self.commit(f"Revert fix\n\nThis reverts commit {fixed}.")
        self.assertTrue(APP.reverted(fixed, "HEAD"))
        self.commit("Bad declaration\n\nTestFlight-Fix: #177 [macOS]")
        fixes, errors = APP.declared_fixes()
        self.assertEqual(fixes, [])
        self.assertIn("invalid TestFlight declaration", errors[0])

    def test_preflight_rejects_new_malformed_and_legacy_trailers_without_blocking_old_quarantine(self):
        base = self.commit("Existing mistake\n\nTestFlight-Issue: 85 [Mac]")
        clean = self.commit("Good fix\n\nTestFlight-Issue: 86 [tvOS, iOS]")
        APP.lint_declarations(base, clean)
        new = self.commit("Bad fix\n\nTestFlight-Issue: 87 [Mac]")
        with self.assertRaisesRegex(APP.Error, new):
            APP.lint_declarations(base, new)
        legacy = self.commit("Historical syntax\n\nTestFlight-Fix: #88 [tvOS]")
        with self.assertRaisesRegex(APP.Error, "closing keyword"):
            APP.lint_declarations(new, legacy)

    def test_preflight_catches_conflict_with_main_and_accepts_integrated_declaration(self):
        start = self.run_git("rev-parse", "HEAD")
        base = self.commit("Main fix\n\nTestFlight-Issue: 177 [tvOS]")
        self.run_git("checkout", "-qb", "topic", start)
        tip = self.commit("Parallel fix\n\nTestFlight-Issue: 177 [iOS]")
        with self.assertRaisesRegex(APP.Error, "Issue #177 has competing fixes"):
            APP.lint_declarations(base, tip)
        self.run_git("merge", "--no-edit", base)
        resolved = self.commit("Integrated fix\n\nTestFlight-Issue: 177 [tvOS,iOS]")
        APP.lint_declarations(base, resolved)

    def test_documented_trailer_has_no_github_closing_reference(self):
        guide = (ROOT / ".github/CONTRIBUTING.md").read_text()
        example = guide.split("```text\n", 1)[1].split("```", 1)[0]
        self.assertIn("Refs #177", example)
        self.assertIn("TestFlight-Issue: 177 [tvOS]", example)
        self.assertNotRegex(example.lower(), r"\b(?:fix(?:es|ed)?|close[sd]?|resolve[sd]?):?\s+#")

    def test_historical_session_footer_preserves_explicit_declaration(self):
        for key, reference in (("TestFlight-Fix", "#216"), ("TestFlight-Issue", "216")):
            sha = self.commit(
                f"Restore sign-ins\n\nRefs #216\n\n{key}: {reference} [tvOS,iOS]"
                "\n\nCopilot-Session: c34f31ee-9ce6-4d07-be36-e8d3149dbfc4"
            )
            self.assertEqual(APP.declared_fixes(), ([{**FIX, "issue": 216, "commit": sha}], []))

    def test_malformed_history_does_not_block_unrelated_new_fixes(self):
        self.commit("Earlier fix\n\nTestFlight-Issue: 177 [tvOS]")
        self.commit("Malformed follow-up\n\nRefs #177\n\nTestFlight-Issue: 177 [macOS]")
        valid = self.commit("Different fix\n\nTestFlight-Issue: 178 [iOS]")
        fixes, errors = APP.declared_fixes()
        self.assertEqual(fixes, [{"issue": 178, "commit": valid, "platforms": ["iOS"]}])
        self.assertEqual(len(errors), 1)
        replacement = self.commit("Complete follow-up\n\nTestFlight-Issue: 177 [tvOS,iOS]")
        fixes, errors = APP.declared_fixes()
        self.assertEqual(fixes[0], {**FIX, "commit": replacement})
        self.assertEqual(errors, [])

    def test_prose_after_declaration_is_not_a_metadata_footer(self):
        self.commit("Example\n\nTestFlight-Issue: 177 [tvOS]\n\nNot a complete fix.")
        fixes, errors = APP.declared_fixes()
        self.assertEqual(fixes, [])
        self.assertIn("final trailer block", errors[0])

    def test_malformed_legacy_number_is_quarantined_even_in_a_mixed_block(self):
        self.commit("Old fix\n\nTestFlight-Issue: 250 [tvOS]")
        self.commit("Malformed mixed block\n\nTestFlight-Issue: 238 [tvOS]\nTestFlight-Fix: 250 [tvOS]")
        fixes, errors = APP.declared_fixes()
        self.assertEqual(fixes, [])
        self.assertEqual(len(errors), 1)
        replacement = self.commit("Partial replacement\n\nTestFlight-Issue: 238 [tvOS]")
        fixes, errors = APP.declared_fixes()
        self.assertEqual(fixes, [{"issue": 238, "commit": replacement, "platforms": ["tvOS"]}])
        self.assertEqual(len(errors), 1)
        self.commit("Final replacement\n\nTestFlight-Issue: 250 [tvOS]")
        fixes, errors = APP.declared_fixes()
        self.assertEqual([fix["issue"] for fix in fixes], [238, 250])
        self.assertEqual(errors, [])

    def test_unidentifiable_line_cannot_hide_behind_an_identifiable_line(self):
        self.commit("Old fix\n\nTestFlight-Issue: 250 [tvOS]")
        self.commit("Unknown scope\n\nRefs #250\n\nTestFlight-Issue: 238 [tvOS]\nTestFlight-Fix: missing [tvOS]")
        self.commit("Known scope only\n\nTestFlight-Issue: 238 [tvOS]")
        fixes, errors = APP.declared_fixes()
        self.assertEqual([fix["issue"] for fix in fixes], [238])
        self.assertEqual(len(errors), 1)

    def test_duplicate_and_mixed_invalid_declarations_quarantine_the_whole_commit(self):
        self.commit("Old fix\n\nTestFlight-Issue: 177 [tvOS]")
        for trailer in (
            "TestFlight-Issue: 177 [tvOS]\nTestFlight-Fix: #177 [tvOS]",
            "TestFlight-Issue: 177 [tvOS]\nTestFlight-Issue: 178 [macOS]",
        ):
            self.commit(f"Incomplete metadata\n\n{trailer}")
            fixes, errors = APP.declared_fixes()
            self.assertEqual(fixes, [])
            self.assertTrue(errors)

    def test_published_available_tag_and_exact_catalog_are_required(self):
        self.run_git("tag", "release/056")
        github = Mock(pages=Mock(return_value=[{"tag_name": "release/056", "draft": False}]))
        result = APP.delivered_releases(Apple(build(), build("IOS")), github, (56, 0, 0))
        self.assertEqual(len(result), 1)
        self.assertEqual(result[0]["source"], self.run_git("rev-parse", "HEAD"))
        self.assertEqual(result[0]["version"], "2026.10.14")
        self.assertEqual(APP.delivered_releases(Apple(build("MAC_OS")), github, (56, 0, 0)), [])
        github.pages.return_value = []
        self.assertEqual(APP.delivered_releases(Apple(build()), github, (56, 0, 0)), [])
        github.pages.return_value = [{"tag_name": "release/056", "draft": False}]
        self.assertEqual(APP.delivered_releases(
            Apple(build(external="WAITING_FOR_BETA_REVIEW")), github, (56, 0, 0),
        ), [])

    def test_available_branch_release_can_declare_fixes_before_main_merge(self):
        main = self.run_git("rev-parse", "HEAD")
        fixed = self.commit("Branch fix\n\nTestFlight-Fix: #177 [tvOS]")
        self.run_git("tag", "release/056")
        self.run_git("checkout", "--detach", main)
        self.assertEqual(APP.declared_fixes(), ([], []))
        self.assertEqual(APP.declared_fixes(("HEAD", fixed)), (
            [{"issue": 177, "commit": fixed, "platforms": ["tvOS"]}], [],
        ))

    def test_tag_catalog_mismatch_prevents_resolution(self):
        self.run_git("tag", "release/057")
        github = Mock(pages=Mock(return_value=[{"tag_name": "release/057", "draft": False}]))
        with self.assertRaisesRegex(ValueError, "not in the catalog"):
            APP.delivered_releases(Apple(build(number="57")), github, (56, 0, 0))

    def test_forum_uses_the_best_verified_channel_per_platform(self):
        before = self.run_git("rev-parse", "HEAD")
        commit = self.commit("Row layouts")
        github = Mock()
        github.pages.return_value = []
        store = [{**release(), "source": commit, "platforms": {"IOS"}}]
        beta = [{**release(), "source": commit, "build": "60"}]
        with patch.object(APP, "HISTORICAL_IMPLEMENTATIONS", {568: (commit, ("tvOS", "iOS"))}):
            status = APP.forum_availability(github, [], beta, store)
            self.assertIsNone(status(111))
            self.assertIn("**iPhone and iPad:** App Store", status(568))
            self.assertIn("**Apple TV:** TestFlight", status(568))
            github.pages.assert_called_once()

            # A newer beta without the implementation cannot borrow the older one's status.
            beta.append({**release(), "source": before, "build": "61"})
            status = APP.forum_availability(github, [], beta, store)
            self.assertNotIn("Apple TV", status(568))
            self.assertNotIn("TestFlight", status(568))
            github.pages.return_value = [{"event": "reopened", "created_at": "2099-01-01T00:00:00Z"}]
            self.assertIs(APP.forum_availability(github, [], beta, store)(568), BRIDGE.WITHDRAWN)
            github.pages.return_value = []
            self.commit(f"Undo layouts\n\nThis reverts commit {commit}.")
            self.assertIs(APP.forum_availability(github, [], beta, store)(568), BRIDGE.WITHDRAWN)


class DiscordResolutionTests(unittest.TestCase):
    def setUp(self):
        self.discord = Discord([thread(), thread(SECOND)])
        self.github = GitHub()
        matcher = Mock()
        matcher.match.side_effect = lambda report, candidates: candidates[0]["number"] if candidates else None
        synchronize(self.discord, self.github, matcher)
        self.number = self.github.issues[0]["number"]

    def receipt(self, delivered=True, user=None):
        receipt = {
            "issue": self.number, "commit": FIX["commit"], "platforms": ["tvOS"], "deliveries": {},
            "status": "delivered" if delivered else "awaiting_release",
        }
        if delivered:
            receipt["deliveries"]["tvOS"] = {k: release()[k] for k in ("build", "version", "tag", "source")}
        self.github.comments.append({
            "id": 500, "body": APP.resolution_body(receipt),
            "user": {"login": user or BRIDGE.GITHUB_BOT},
            "issue_url": f"https://api.github.com/repos/{BRIDGE.REPO}/issues/{self.number}",
            "created_at": "2026-10-21T02:00:00Z",
        })

    def sync(self):
        with (
            patch.dict("os.environ", {"TESTFLIGHT_RESOLUTION_ENABLED": "true"}),
            redirect_stdout(io.StringIO()),
        ):
            index = BRIDGE.GitHubIndex(self.github)
            for linked_thread in self.discord.threads:
                messages = copy.deepcopy(self.discord.messages[linked_thread["id"]])
                BRIDGE.sync_issue_to_discord(self.discord, copy.deepcopy(linked_thread), messages, index, self.number)

    def test_delivery_message_precedes_archive_and_retry_does_not_write(self):
        self.receipt()
        self.github.issues[0].update(state="closed", state_reason="completed")
        self.sync()
        for linked_thread in self.discord.threads:
            self.assertTrue(linked_thread["thread_metadata"]["archived"])
            embeds = [m["embeds"][0] for m in self.discord.messages[linked_thread["id"]] if m.get("embeds")]
            self.assertTrue(any("**Apple TV:**" in e["description"] and "(build 59.4)" in e["description"]
                                and e["title"] == "Available in TestFlight" for e in embeds))
            self.assertFalse(any(BRIDGE.RESOLUTION_HEADER in e["description"] for e in embeds))
        count = len(self.discord.writes)
        self.sync()
        self.assertEqual(len(self.discord.writes), count)
        self.assertFalse(any("locked" in data for _, _, data in self.discord.writes))

    def test_historical_delivery_edits_existing_cards_and_survives_normal_sync(self):
        self.github.issues[0].update(state="closed", state_reason="completed")
        self.github.writes.clear()
        self.discord.writes.clear()
        channels = {identifier: {"id": identifier, "topic": BRIDGE.PUBLIC_NOTICE} for identifier in BRIDGE.FORUMS}
        status = "**iPhone and iPad:** App Store 2026.12.11 (build 77.0)"
        with (patch.object(BRIDGE, "inspect_discord", return_value=channels),
              patch.object(BRIDGE, "require_channel_permissions"), redirect_stdout(io.StringIO())):
            BRIDGE.sync_release_resolutions(self.discord, self.github, publish=True, availability=lambda _: status)
            synchronize(self.discord, self.github)
            self.assertEqual([method for method, _, _ in self.discord.writes], ["PATCH", "PATCH"])
            for identifier in (THREAD, SECOND):
                card, = BRIDGE.discord_records(self.discord.messages[identifier], "issue:1")
                self.assertEqual(card["embeds"][0]["fields"], [{"name": "Verified availability", "value": status}])
            self.assertFalse(self.github.writes)
            BRIDGE.sync_release_resolutions(self.discord, self.github, publish=True, availability=lambda _: "")
            self.assertEqual(card["embeds"][0]["fields"], [])
            self.github.issues[0].update(state="open", state_reason="reopened")
            synchronize(self.discord, self.github)
            self.assertEqual(card["embeds"][0]["title"], "Reopened on GitHub")

    def test_store_status_does_not_replay_or_erase_testflight_milestones(self):
        self.github.issues[0].update(state="closed", state_reason="completed")
        self.receipt(delivered=False)
        self.sync()
        self.discord.writes.clear()
        status = "**Apple TV:** App Store 2026.12.13 (build 78.1)"
        index = BRIDGE.GitHubIndex(self.github)
        for linked in self.discord.threads:
            BRIDGE.sync_issue_to_discord(self.discord, linked, copy.deepcopy(self.discord.messages[linked["id"]]),
                                         index, self.number, availability=status)
        self.sync()
        self.assertEqual([method for method, _, _ in self.discord.writes], ["PATCH", "PATCH"])
        self.github.comments.pop()
        self.receipt(delivered=True)
        self.sync()
        self.sync()
        for identifier in (THREAD, SECOND):
            messages = self.discord.messages[identifier]
            for phase in ("awaiting_release", "delivered"):
                self.assertEqual(len(BRIDGE.discord_records(messages, f"resolution:1:{FIX['commit']}:{phase}")), 1)

    def test_withdrawn_delivery_cannot_reappear_on_the_next_forum_scan(self):
        self.github.issues[0].update(state="closed", state_reason="completed")
        self.receipt()
        self.discord.writes.clear()
        index = BRIDGE.GitHubIndex(self.github)
        for linked in self.discord.threads:
            BRIDGE.sync_issue_to_discord(self.discord, linked, copy.deepcopy(self.discord.messages[linked["id"]]),
                                         index, self.number, availability=BRIDGE.WITHDRAWN)
        self.sync()
        self.assertEqual([method for method, _, _ in self.discord.writes], ["PATCH", "PATCH"])
        for linked in self.discord.threads:
            card, = BRIDGE.discord_records(self.discord.messages[linked["id"]], "issue:1")
            self.assertIn("No current build verified", str(card["embeds"]))
            self.assertNotIn("Available in TestFlight", str(card["embeds"]))
            self.assertFalse(linked["thread_metadata"].get("archived", False))

    def test_watcher_refreshes_a_manual_closure_without_enrolling_it(self):
        self.github.issues[0].update(state="closed", state_reason="completed")
        self.github.writes.clear()
        self.discord.writes.clear()
        channels = {identifier: {"id": identifier, "topic": BRIDGE.PUBLIC_NOTICE} for identifier in BRIDGE.FORUMS}
        store = release("77.0", ("IOS",))
        apple = Mock()
        with (patch.dict("os.environ", {"TESTFLIGHT_RESOLUTION_ENABLED": "true", "DISCORD_BRIDGE_ENABLED": "true",
                                        "TESTFLIGHT_DISCORD_MIN_BUILD": "56"}),
              patch.object(APP, "HISTORICAL_IMPLEMENTATIONS", {1: (FIX["commit"], ("iOS",))}),
              patch.object(BRIDGE, "API", side_effect=[self.github, apple, self.discord]),
              patch.object(BRIDGE, "inspect_discord", return_value=channels),
              patch.object(BRIDGE, "require_channel_permissions"),
              patch.object(APP.ANNOUNCEMENTS, "apple_token"),
              patch.object(APP.ANNOUNCEMENTS, "app_store_builds", return_value=[store]),
              patch.object(APP.ANNOUNCEMENTS, "published_release", return_value={"draft": False}),
              patch.object(APP, "verified_release_source", return_value=store),
              patch.object(APP, "delivered_releases", return_value=[]),
              patch.object(APP, "declared_fixes", return_value=([], [])),
              patch.object(APP, "git", return_value="2026-10-20T00:00:00+00:00"),
              patch.object(APP, "ancestor", return_value=True), patch.object(APP, "reverted", return_value=False),
              redirect_stdout(io.StringIO())):
            APP.synchronize(True)
        self.assertFalse(self.github.writes)
        self.assertEqual([method for method, _, _ in self.discord.writes], ["PATCH", "PATCH"])
        self.assertIn("App Store 2026.10.21 (build 77.0)", str(self.discord.writes))

    def test_implementation_and_delivery_each_get_one_message_despite_edits(self):
        self.receipt(delivered=False)
        self.sync()
        self.github.comments[-1]["body"] += "\nAdditional context."
        self.sync()
        receipt = self.github.comments.pop()
        self.receipt(delivered=True)
        self.assertEqual(self.github.comments[-1]["id"], receipt["id"])
        self.sync()
        self.sync()
        for identifier in (THREAD, SECOND):
            messages = [m for m in self.discord.messages[identifier] if m.get("embeds")]
            self.assertEqual(len(messages), 3)
            pending, = BRIDGE.discord_records(messages, f"resolution:{self.number}:{FIX['commit']}:awaiting_release")
            self.assertEqual(pending["embeds"][0]["title"], "Waiting for TestFlight")
            self.assertIn("when you can try it on Apple TV", pending["embeds"][0]["description"])
            self.assertNotIn("Additional context", pending["embeds"][0]["description"])
            self.assertEqual(len(BRIDGE.discord_records(messages, f"resolution:{self.number}:{FIX['commit']}:delivered")), 1)

    def test_new_link_baselines_existing_resolution_without_historical_announcements(self):
        self.receipt()
        for identifier in (THREAD, SECOND):
            self.discord.messages[identifier] = [m for m in self.discord.messages[identifier] if not m.get("embeds")]
        self.sync()
        self.sync()
        for identifier in (THREAD, SECOND):
            self.assertEqual(sum(bool(m.get("embeds")) for m in self.discord.messages[identifier]), 1)

    def test_feature_update_names_each_platforms_verified_build(self):
        forum = next(key for key, kind in BRIDGE.FORUMS.items() if kind == "enhancement")
        feature = thread(parent_id=forum)
        receipt = {"platforms": ["tvOS", "iOS"], "status": "awaiting_release", "deliveries": {
            "tvOS": {"version": "2026.11.20", "build": "59.4"},
        }}
        title, text = BRIDGE.testflight_update(feature, receipt)
        self.assertEqual(title, "Waiting for TestFlight")
        self.assertIn("feature", text)
        self.assertIn("iPhone and iPad", text)
        self.assertNotIn("Apple TV", text)
        receipt["status"] = "delivered"
        receipt["deliveries"]["iOS"] = {"version": "2026.11.21", "build": "60"}
        title, text = BRIDGE.testflight_update(feature, receipt)
        self.assertEqual(title, "Available in TestFlight")
        self.assertIn("**Apple TV:** Plozz 2026.11.20 (build 59.4)", text)
        self.assertIn("**iPhone and iPad:** Plozz 2026.11.21 (build 60)", text)

    def test_legacy_resolution_message_is_reused_then_delivery_gets_new_message(self):
        self.receipt(delivered=False)
        for identifier in (THREAD, SECOND):
            self.discord.messages[identifier].append(message(
                "1556500000000999999", "", BRIDGE.BOT, bot=True, embeds=[{
                    "title": f"GitHub #{self.number}",
                    "description": self.github.comments[-1]["body"].partition("\n")[2].lstrip(),
                    "footer": {"text": BRIDGE.FOOTER + "comment:500:0"},
                }],
            ))
        self.discord.writes.clear()
        self.sync()
        self.assertFalse(any(method == "POST" for method, _, _ in self.discord.writes))
        self.github.comments.pop()
        self.receipt()
        self.sync()
        self.assertEqual(sum(method == "POST" for method, _, _ in self.discord.writes), 2)

    def test_old_baseline_is_reworded_without_posting_a_historical_milestone(self):
        self.receipt()
        commit = FIX["commit"]
        for identifier in (THREAD, SECOND):
            card, = BRIDGE.discord_records(self.discord.messages[identifier], f"issue:{self.number}")
            card["embeds"][0]["fields"] = [{"name": "Implementation", "value":
                f"[{commit[:7]}](https://github.com/{BRIDGE.REPO}/commit/{commit}) - Available in TestFlight"}]
        self.discord.writes.clear()
        self.sync()
        self.sync()
        self.assertEqual([method for method, _, _ in self.discord.writes], ["PATCH", "PATCH"])

    def test_failed_milestone_keeps_previous_baseline_and_does_not_archive(self):
        self.receipt()
        self.github.issues[0].update(state="closed", state_reason="completed")
        original = self.discord.call

        def fail_milestone(method, path, data=None, query=None):
            if method == "POST" and ":resolution:" in data["embeds"][0]["footer"]["text"]:
                raise BRIDGE.TransientBridgeError("Lost send")
            return original(method, path, data, query)

        with patch.object(self.discord, "call", side_effect=fail_milestone):
            with self.assertRaisesRegex(BRIDGE.TransientBridgeError, "Lost send"):
                self.sync()
        self.assertFalse(self.discord.threads[0]["thread_metadata"].get("archived", False))
        status = BRIDGE.discord_records(self.discord.messages[THREAD], f"issue:{self.number}")[0]
        self.assertEqual(status["embeds"][0]["fields"], [])
        self.sync()
        self.assertTrue(self.discord.threads[0]["thread_metadata"]["archived"])

    def test_ambiguous_milestone_send_rediscovers_remote_message_without_duplicate(self):
        self.receipt()
        original = self.discord.call
        failed = False

        def lose_response(method, path, data=None, query=None):
            nonlocal failed
            result = original(method, path, data, query)
            if method == "POST" and not failed and ":resolution:" in data["embeds"][0]["footer"]["text"]:
                failed = True
                raise BRIDGE.TransientBridgeError("Lost response")
            return result

        with patch.object(self.discord, "call", side_effect=lose_response):
            with self.assertRaisesRegex(BRIDGE.TransientBridgeError, "Lost response"):
                self.sync()
        self.sync()
        for identifier in (THREAD, SECOND):
            self.assertEqual(sum(bool(m.get("embeds")) for m in self.discord.messages[identifier]), 2)

    def test_pending_manual_closure_and_forged_receipt_do_not_archive(self):
        for delivered, user, state in (
            (False, None, "closed"), (True, "person", "closed"), (True, None, "open"),
        ):
            with self.subTest(delivered=delivered, user=user, state=state):
                self.github.comments = [c for c in self.github.comments if c["id"] != 500]
                self.receipt(delivered, user)
                self.github.issues[0].update(state=state, state_reason="completed")
                self.sync()
                self.assertFalse(self.discord.threads[0]["thread_metadata"].get("archived", False))

    def test_disabled_activation_and_locked_posts_are_never_archived(self):
        self.receipt()
        self.github.issues[0].update(state="closed", state_reason="completed")
        with patch.dict("os.environ", {"TESTFLIGHT_RESOLUTION_ENABLED": "false"}):
            index = BRIDGE.GitHubIndex(self.github)
            BRIDGE.sync_issue_to_discord(
                self.discord, copy.deepcopy(self.discord.threads[0]),
                copy.deepcopy(self.discord.messages[THREAD]), index, self.number,
            )
        self.assertFalse(self.discord.threads[0]["thread_metadata"].get("archived", False))
        self.discord.threads[0]["thread_metadata"]["locked"] = True
        self.github.comments[-1]["body"] += "\nA new update"
        self.sync()
        self.assertFalse(self.discord.threads[0]["thread_metadata"].get("archived", False))

    def test_watcher_has_no_model_or_local_host_dependency(self):
        workflow = (ROOT / ".github/workflows/testflight-resolutions.yml").read_text()
        self.assertIn("runs-on: ubuntu-24.04", workflow)
        self.assertIn("group: discord-issue-bridge", workflow)
        self.assertIn("ref: main", workflow)
        self.assertNotIn("self-hosted", workflow)
        self.assertNotIn("COPILOT_GITHUB_TOKEN", workflow)
        self.assertNotIn("setup-node", workflow)
        self.assertNotIn("fastlane", workflow)
        self.assertIn("TESTFLIGHT_RESOLUTION_ENABLED", workflow)

    def test_deterministic_delivery_uses_existing_links_without_model_or_starter(self):
        self.receipt()
        self.github.issues[0].update(state="closed", state_reason="completed")
        self.discord.messages[THREAD] = [m for m in self.discord.messages[THREAD] if m["id"] != THREAD]
        channels = {identifier: {"id": identifier, "topic": BRIDGE.PUBLIC_NOTICE} for identifier in BRIDGE.FORUMS}
        with (
            patch.object(BRIDGE, "inspect_discord", return_value=channels),
            patch.object(BRIDGE, "require_channel_permissions") as permissions,
            patch.object(BRIDGE, "CopilotMatcher", side_effect=AssertionError("No model calls")),
            patch.dict("os.environ", {"TESTFLIGHT_RESOLUTION_ENABLED": "true"}),
            redirect_stdout(io.StringIO()),
        ):
            before = len(self.discord.writes)
            BRIDGE.sync_release_resolutions(self.discord, self.github, publish=False)
            self.assertEqual(len(self.discord.writes), before)
            BRIDGE.sync_release_resolutions(self.discord, self.github, publish=True)
        self.assertEqual(permissions.call_count, 4)
        self.assertTrue(all(t["thread_metadata"]["archived"] for t in self.discord.threads))

    def test_reopen_during_discord_send_prevents_new_archival(self):
        self.receipt()
        self.github.issues[0].update(state="closed", state_reason="completed")
        with patch.object(self.github, "call", return_value={"state": "open", "state_reason": "reopened"}):
            self.sync()
        self.assertFalse(any(t["thread_metadata"].get("archived") for t in self.discord.threads))

    def test_thread_management_permission_is_required_without_administrator(self):
        channel = {"id": THREAD, "permission_overwrites": []}
        discord = Mock()
        discord.call.side_effect = [
            {"roles": []},
            [{"id": BRIDGE.GUILD, "permissions": str((1 << 10) | (1 << 38))}],
        ]
        with self.assertRaisesRegex(BRIDGE.BridgeError, "Manage Threads"):
            BRIDGE.require_channel_permissions(discord, channel, {"Manage Threads": 34})


if __name__ == "__main__":
    unittest.main()
