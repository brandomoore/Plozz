import runpy
import unittest
from pathlib import Path

SYNC = runpy.run_path(str(Path(__file__).resolve().parents[1] / "sync-app-store-releases.py"))


def live(platform, build):
    return {"build": build, "tag": "release/0" + build, "platforms": {platform}, "marketing": "2026.11.23",
            "version": "2026.11.29", "notes": f"{platform} public notes"}


def existing(build, number, *, beta=False, body="Existing notes", draft=False):
    return {"tag_name": "release/0" + build, "prerelease": beta, "id": number, "body": body, "draft": draft}


class StoreReleaseTests(unittest.TestCase):
    def test_shared_build_labels_each_apple_series(self):
        rows = [live("IOS", "76"), live("TV_OS", "76"), dict(live("MAC_OS", "76"), marketing="2026.11.27")]
        writes, _ = SYNC["plan"](rows, [existing("76", 1, beta=True)], "release/075")
        body = writes[0][2]["body"]
        self.assertIn("**Mac** (2026.11.27)", body)
        self.assertIn("**Apple TV** (2026.11.23)", body)

    def test_promotes_only_public_builds_and_creates_missing_tv_hotfix(self):
        mobile, tv = live("IOS", "75"), live("TV_OS", "75.1")
        releases = [existing("75", 1, beta=True), existing("76", 2, beta=True)]
        writes, latest = SYNC["plan"]([tv, mobile], releases, "release/070")
        self.assertEqual(latest, tv["tag"])
        self.assertEqual([(a, t, f["make_latest"]) for a, t, f in writes],
                         [("edit", 1, "false"), ("create", tv["tag"], "true")])
        self.assertFalse(writes[0][2]["prerelease"])
        self.assertIn("IOS public notes", writes[0][2]["body"])
        self.assertTrue(writes[0][2]["body"].endswith("Existing notes"))
        self.assertIn("TV_OS public notes", writes[1][2]["body"])

    def test_both_platforms_on_one_tag_preserve_body_and_assets_and_then_noop(self):
        rows = [live("TV_OS", "76"), live("IOS", "76")]
        before = existing("76", 42, beta=True, body="Handwritten changelog")
        writes, latest = SYNC["plan"](rows, [before], "release/075")
        self.assertEqual(len(writes), 1)
        update = writes[0][2]
        self.assertEqual(set(update), {"body", "prerelease", "make_latest"})
        self.assertIn("IOS public notes", update["body"])
        self.assertIn("TV_OS public notes", update["body"])
        self.assertTrue(update["body"].endswith(before["body"]))
        self.assertEqual(SYNC["plan"](rows, [{**before, **update}], latest), ([], latest))

    def test_stable_manually_curated_release_is_not_rewritten(self):
        rows = [live("TV_OS", "75.1"), live("IOS", "75")]
        writes, _ = SYNC["plan"](rows, [existing("75", 1), existing("75.1", 2)], "release/070")
        self.assertEqual(writes, [("edit", 2, {"make_latest": "true"})])

    def test_missing_platform_human_draft_and_broken_managed_block_stop_the_plan(self):
        rows = [live("IOS", "75"), live("TV_OS", "75.1")]
        for builds, releases in ((rows[:1], []), (rows, [existing("75.1", 2, draft=True)]),
                                 (rows, [existing("75.1", 2, body=SYNC["START"])])):
            with self.subTest(builds=builds, releases=releases), self.assertRaises(SYNC["BRIDGE"].BridgeError):
                SYNC["plan"](builds, releases, None)
