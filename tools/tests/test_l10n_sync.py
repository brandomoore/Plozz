#!/usr/bin/env python3
"""Regression tests for release-language/catalog parity."""

from __future__ import annotations

import importlib.util
import json
import plistlib
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch


MODULE_PATH = Path(__file__).resolve().parents[1] / "l10n-sync.py"
SPEC = importlib.util.spec_from_file_location("l10n_sync", MODULE_PATH)
assert SPEC and SPEC.loader
l10n_sync = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(l10n_sync)


def entry(*languages: str) -> dict:
    return {
        "localizations": {
            language: {
                "stringUnit": {
                    "state": "needs_review",
                    "value": f"{language} value",
                }
            }
            for language in ("en", *languages)
        }
    }


def info_documents(*languages: str) -> dict[Path, dict]:
    documents: dict[Path, dict] = {}
    for catalog_path, _ in l10n_sync.INFOPLIST_PAIRS:
        keys = (
            ["NSLocalNetworkUsageDescription"]
            if "Resources/InfoPlist" in str(catalog_path)
            else [
                "NSLocalNetworkUsageDescription",
                "NSCameraUsageDescription",
                "NSMotionUsageDescription",
            ]
        )
        documents[catalog_path] = {
            "strings": {key: entry(*languages) for key in keys}
        }
    return documents


class LanguageReleaseParityTests(unittest.TestCase):
    def test_shared_permission_catalog_checks_each_target_and_rejects_orphan_prompts(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            catalog = Path("InfoPlist.xcstrings")
            network = "NSLocalNetworkUsageDescription"
            camera = "NSCameraUsageDescription"
            motion = "NSMotionUsageDescription"
            prompts = {network: "en value", camera: "en value", motion: "en value"}
            (root / catalog).write_text(json.dumps({"strings": {key: entry("nl") for key in prompts}}))
            ios, mac = Path("iOS.plist"), Path("App/PlozzMac/Info.plist")
            (root / mac).parent.mkdir(parents=True)
            (root / ios).write_bytes(plistlib.dumps(prompts))
            (root / mac).write_bytes(plistlib.dumps({network: "en value"}))
            with patch.object(l10n_sync, "REPO", root), patch.object(
                l10n_sync, "INFOPLIST_PAIRS", [(catalog, ios), (catalog, mac)]
            ):
                self.assertEqual(l10n_sync.infoplist_problems(), [])
                for mobile_only in (camera, motion):
                    with self.subTest(key=mobile_only):
                        (root / mac).write_bytes(plistlib.dumps({network: "en value", mobile_only: "en value"}))
                        self.assertTrue(any(mobile_only in error for error in l10n_sync.infoplist_problems()))
                (root / mac).write_bytes(plistlib.dumps({network: "new value"}))
                self.assertIn(str(mac), l10n_sync.infoplist_problems()[0])
                (root / mac).write_bytes(plistlib.dumps({}))
                self.assertIn(network, l10n_sync.infoplist_problems()[0])
                (root / mac).write_bytes(plistlib.dumps({network: "en value"}))
                (root / ios).write_bytes(plistlib.dumps({network: "en value"}))
                self.assertTrue(any(camera in error for error in l10n_sync.infoplist_problems()))

    def test_episode_indices_are_identifiers_but_release_counts_require_plurals(self) -> None:
        for key in ("Season %lld · Episode %lld", "S%lld · E%lld", "Season %lld premiere"):
            with self.subTest(key=key):
                self.assertEqual(l10n_sync.plural_problems({key: {}}), [])
        for key in ("%lld episodes", "Season %lld · %lld episodes", "S%lld · %lld episodes"):
            with self.subTest(key=key):
                self.assertEqual(len(l10n_sync.plural_problems({key: {}})), 1)

    def test_version_number_is_an_identifier_but_version_counts_require_plurals(self) -> None:
        self.assertEqual(l10n_sync.plural_problems({"Version %lld": {}, "Version %lld · %@": {}, "%lld–%lld of %lld": {}}), [])
        for key in ("%lld versions", "%lld versions selected"):
            with self.subTest(key=key):
                self.assertEqual(len(l10n_sync.plural_problems({key: {}})), 1)

    def test_chapter_number_is_an_identifier_but_chapter_count_requires_plurals(self) -> None:
        self.assertEqual(l10n_sync.plural_problems({"Chapter %lld": {}}), [])
        problems = l10n_sync.plural_problems({"%lld chapters": {}})
        self.assertEqual(len(problems), 1)
        self.assertIn("has no plural variations", problems[0])

    def test_source_preflight_preserves_structure_checks_but_defers_missing_translations(self):
        with tempfile.TemporaryDirectory() as directory:
            catalog = Path(directory) / "Localizable.xcstrings"
            catalog.write_text(json.dumps({"strings": {"New": entry()}}))
            with patch.object(l10n_sync, "CATALOG", catalog), \
                    patch.object(l10n_sync, "plural_problems", return_value=[]) as plurals, \
                    patch.object(l10n_sync, "infoplist_problems", return_value=[]) as permissions, \
                    patch.object(l10n_sync, "language_release_problems", return_value=["missing translation"]) as release:
                self.assertEqual(l10n_sync.validate_catalog(require_translations=False), 0)
                plurals.assert_called_once()
                permissions.assert_called_once()
                release.assert_not_called()
                self.assertEqual(l10n_sync.validate_catalog(), 1)
                release.assert_called_once()
            with patch.object(l10n_sync, "CATALOG", catalog), \
                    patch.object(l10n_sync, "plural_problems", return_value=["invalid plural"]), \
                    patch.object(l10n_sync, "infoplist_problems", return_value=["permission mismatch"]):
                self.assertEqual(l10n_sync.validate_catalog(require_translations=False), 2)

    def test_stale_catalog_entries_are_not_active(self) -> None:
        active = entry("nl")
        stale = entry("nl")
        stale["extractionState"] = "stale"

        self.assertEqual(
            l10n_sync.active_catalog_strings(
                {"Active": active, "Removed": stale}
            ),
            {"Active": active},
        )

    def test_exact_release_catalog_permission_parity_passes(self) -> None:
        strings = {"A": entry("nl", "pl"), "B": entry("nl", "pl")}
        self.assertEqual(
            l10n_sync.language_release_problems(
                strings,
                release_ready=["nl", "pl"],
                info_documents=info_documents("nl", "pl"),
            ),
            [],
        )

    def test_catalog_language_hidden_from_picker_fails(self) -> None:
        problems = l10n_sync.language_release_problems(
            {"A": entry("es", "nl")},
            release_ready=["nl"],
            info_documents=info_documents("nl"),
        )
        self.assertTrue(
            any("catalog-only=['es']" in problem for problem in problems),
            problems,
        )

    def test_release_language_missing_app_key_fails(self) -> None:
        problems = l10n_sync.language_release_problems(
            {"A": entry("nl"), "B": entry()},
            release_ready=["nl"],
            info_documents=info_documents("nl"),
        )
        self.assertTrue(
            any("app catalog is missing 1 key" in problem for problem in problems),
            problems,
        )

    def test_permission_catalog_missing_release_language_fails(self) -> None:
        problems = l10n_sync.language_release_problems(
            {"A": entry("nl")},
            release_ready=["nl"],
            info_documents=info_documents(),
        )
        self.assertTrue(
            any(
                "InfoPlist.xcstrings languages must exactly match releaseReady"
                in problem
                for problem in problems
            ),
            problems,
        )

    def test_duplicate_release_tag_fails(self) -> None:
        problems = l10n_sync.language_release_problems(
            {"A": entry("nl")},
            release_ready=["nl", "nl"],
            info_documents=info_documents("nl"),
        )
        self.assertIn(
            "AppLanguage.releaseReady contains duplicate tags",
            problems,
        )


if __name__ == "__main__":
    unittest.main()
