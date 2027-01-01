#!/usr/bin/env python3
"""An extraction receipt is usable only for its exact complete inputs/output."""

import argparse
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS / "lib"))
import l10n_freshness as freshness

SPEC = importlib.util.spec_from_file_location("freshness_sync", TOOLS / "l10n-sync.py")
SYNC = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(SYNC)

PACKAGING_SPEC = importlib.util.spec_from_file_location("packaging_strings", TOOLS / "compile-localizations.py")
PACKAGING = importlib.util.module_from_spec(PACKAGING_SPEC)
PACKAGING_SPEC.loader.exec_module(PACKAGING)


class PackagedStringTests(unittest.TestCase):
    def test_only_unused_stale_phrases_are_omitted_and_reuse_restores_them(self):
        stale = {"extractionState": "stale", "localizations": {"fr": {}}}
        strings = dict.fromkeys(["Old label", "Siri prompt", "%lld items", "day.title", "Two\nlines here"], stale)
        strings["Current label"] = {}
        strings["Explicit key"] = {"extractionState": "stale", "localizations": {"en": {}}}
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "App").mkdir()
            source = root / "App/Intent.swift"
            source.write_text('requestConfirmation(dialog: "Siri prompt")')
            result = PACKAGING.release_strings(strings, root)
            self.assertEqual(set(result), set(strings) - {"Old label"})
            self.assertIn("Old label", strings)
            source.write_text('Text("""\n  Old label\n  """); requestConfirmation(dialog: "Siri prompt")')
            self.assertEqual(PACKAGING.release_strings(strings, root), strings)

    def test_only_active_widget_sources_and_architectures_contribute_keys(self):
        with tempfile.TemporaryDirectory() as directory:
            objects = Path(directory)
            for arch in ("arm64", "x86_64"):
                folder = objects / arch
                folder.mkdir()
                (folder / "Widgets.SwiftFileList").write_text('"/My App/Widgets/Card.swift"\n')
                for source in ("Card", "Removed"):
                    (folder / f"{source}.stringsdata").write_text(json.dumps({
                        "tables": {"Localizable": [{"key": f"{source}-{arch}"}, {"key": "%@ left"}]}
                    }))
            self.assertEqual(PACKAGING.widget_keys(objects, ["arm64"]), {"Card-arm64", "%@ left"})
            self.assertEqual(PACKAGING.widget_keys(objects, ["arm64", "x86_64"]),
                             {"Card-arm64", "Card-x86_64", "%@ left"})
            (objects / "arm64/Card.stringsdata").unlink()
            with self.assertRaises(FileNotFoundError):
                PACKAGING.widget_keys(objects, ["arm64"])


class ExtractionFreshnessTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        subprocess.run(["git", "init", "-q", str(self.root)], check=True)
        self.write(".gitignore", ".build/\nPlozz.xcodeproj/\nConfig/Secrets.local.xcconfig\n")
        self.write("Sources/Example.swift", 'Text("Hello")\n')
        self.write("Package.swift", "// fixture package\n")
        self.write("Package.resolved", '{"pins":[]}\n')
        self.write("project.yml", "name: Fixture\n")
        self.write("App/Resources/Localizable.xcstrings", '{"strings":{}}\n')
        self.write("Config/Secrets.local.xcconfig", "PRIVATE_KEY = never-show-this\n")
        self.write("Plozz.xcodeproj/project.pbxproj",
                   "\tCURRENT_PROJECT_VERSION = 7;\n\tSWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG;\n")
        self.write(".build/extraction/Build/Intermediates.noindex/Objects-normal/arm64/Example.stringsdata",
                   '{"tables":{"":[{"key":"Hello"}]}}\n')
        subprocess.run(["git", "-C", str(self.root), "add", "."], check=True)
        self.derived = self.root / ".build/extraction"
        self.workspace = self.root / ".build/packages"
        self.catalog = self.root / "App/Resources/Localizable.xcstrings"
        self.toolchain = patch.object(freshness, "toolchain_fingerprint", return_value="toolchain-A")
        self.toolchain.start()
        self.addCleanup(self.toolchain.stop)
        ownership = patch.object(freshness, "phase_paths", return_value=(set(), set()))
        ownership.start()
        self.addCleanup(ownership.stop)
        self.receipt = freshness.ExtractionReceipt(self.root, self.derived, self.workspace, "arm64")

    def write(self, name, text):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        return path

    def record(self):
        self.receipt.record(self.receipt.inputs())

    def matches(self):
        return self.receipt.matches(self.receipt.inputs())

    def test_same_tree_reuses_real_complete_output(self):
        self.assertFalse(self.matches())
        self.record()
        self.assertTrue(self.matches())
        stored = self.receipt.path.read_text()
        self.assertNotIn("never-show-this", stored)
        self.assertNotIn("PRIVATE_KEY", stored)

    def test_changed_added_deleted_and_untracked_inputs_invalidate(self):
        mutations = [
            lambda: self.write("Sources/Example.swift", 'Text("Different")'),
            lambda: self.write("Sources/New.swift", 'Text("New")'),
            lambda: (self.root / "Sources/Example.swift").unlink(),
            lambda: self.write("Package.resolved", '{"pins":[{"identity":"changed"}]}'),
            lambda: self.write("project.yml", "name: Changed"),
            lambda: self.write("Config/Secrets.local.xcconfig", "PRIVATE_KEY = different"),
            lambda: self.write("tools/new-generator.sh", "exit 1"),
        ]
        for mutate in mutations:
            with self.subTest(mutate=mutate):
                self.record()
                mutate()
                self.assertFalse(self.matches())

    def test_catalog_and_snapshot_updates_reuse_extraction_not_validation(self):
        self.record()
        self.write("App/Resources/Localizable.xcstrings", '{"strings":{"new":{}}}')
        self.write("tools/l10n-source-snapshot.json", '{"updated":"source"}')
        self.assertTrue(self.matches())
        # The caller still synchronizes and validates the current catalog.
        result, build, validate, sync = self.execute(self.args(), validation=1)
        self.assertEqual(result, 1)
        build.assert_not_called()
        validate.assert_called_once()
        sync.assert_called_once()

    def test_same_size_and_mtime_source_edit_still_invalidates(self):
        self.record()
        source = self.root / "Sources/Example.swift"
        old = source.stat()
        source.write_text('Text("World")\n')
        os.utime(source, ns=(old.st_atime_ns, old.st_mtime_ns))
        self.assertFalse(self.matches())

    def test_build_stamp_is_ignored_but_other_generated_settings_are_not(self):
        self.record()
        project = self.root / "Plozz.xcodeproj/project.pbxproj"
        project.write_text(project.read_text().replace("VERSION = 7", "VERSION = 8.12"))
        self.assertTrue(self.matches())
        project.write_text(project.read_text().replace("= DEBUG", "= RELEASE"))
        self.assertFalse(self.matches())

    def test_script_mode_changes_invalidate_even_when_contents_do_not(self):
        script = self.write("tools/generate-project.sh", "#!/bin/sh\nexit 0\n")
        script.chmod(0o755)
        self.record()
        script.chmod(0o644)
        self.assertFalse(self.matches())

    def test_toolchain_arch_and_build_environment_invalidate(self):
        self.record()
        self.receipt.toolchain = "toolchain-B"
        self.assertFalse(self.matches())
        self.receipt.toolchain = "toolchain-A"
        with patch.dict(os.environ, {"SWIFT_ACTIVE_COMPILATION_CONDITIONS": "NEW"}):
            self.assertFalse(self.matches())
        self.receipt.arch = "x86_64"
        self.assertFalse(self.matches())

    def test_same_external_xcconfig_path_with_new_bytes_invalidates(self):
        config = self.write(".build/environment.xcconfig", "FLAG = BEFORE")
        with patch.dict(os.environ, {"XCODE_XCCONFIG_FILE": str(config)}):
            self.record()
            config.write_text("FLAG = AFTER")
            self.assertFalse(self.matches())

    def test_toolchain_change_during_extraction_cannot_record_success(self):
        before = self.receipt.inputs()
        with patch.object(freshness, "toolchain_fingerprint", return_value="replacement-toolchain"):
            with self.assertRaises(freshness.FreshnessError):
                self.receipt.record(before)
        self.assertFalse(self.receipt.path.exists())

    def test_missing_changed_and_added_outputs_invalidate(self):
        output = self.derived / "Build/Intermediates.noindex/Objects-normal/arm64/Example.stringsdata"
        self.record()
        output.write_text('{"tables":{}}')
        self.assertFalse(self.matches())
        self.record()
        self.write(".build/extraction/Build/Intermediates.noindex/Objects-normal/arm64/Another.stringsdata", "{}")
        self.assertFalse(self.matches())
        self.record()
        output.unlink()
        self.assertFalse(self.matches())

    def test_malformed_partial_or_missing_receipt_is_not_evidence(self):
        self.record()
        good = json.loads(self.receipt.path.read_text())
        for record in ("broken", "null", '{"platforms":["tvos"]}', json.dumps({**good, "schemaVersion": 2}),
                       json.dumps({**good, "platforms": ["ios", "tvos"]})):
            self.receipt.path.write_text(record)
            self.assertFalse(self.matches())
        self.receipt.invalidate()
        self.assertFalse(self.matches())

    def test_source_race_cannot_record_a_success(self):
        before = self.receipt.inputs()
        self.write("Sources/Example.swift", 'Text("Changed during extraction")')
        with self.assertRaises(freshness.FreshnessError):
            self.receipt.record(before)
        self.assertFalse(self.receipt.path.exists())

    def test_workspace_changes_invalidate(self):
        self.record()
        self.write(".build/packages/workspace-state.json", '{"changed":true}')
        self.assertFalse(self.matches())

    def test_workspace_artifact_order_and_json_format_do_not_invalidate(self):
        state = {
            "version": 6,
            "object": {
                "artifacts": [
                    {"packageRef": {"identity": "one"}, "path": "/one", "source": {"checksum": "one"}},
                    {"packageRef": {"identity": "two"}, "path": "/two", "source": {"checksum": "two"}},
                ],
                "dependencies": [{"identity": "one", "revision": "pin-one"}],
            },
        }
        self.write(".build/packages/workspace-state.json", json.dumps(state, indent=2))
        self.record()
        state["object"]["artifacts"].reverse()
        self.write(".build/packages/workspace-state.json", json.dumps(state, sort_keys=True))
        self.assertTrue(self.matches())

    def test_real_workspace_input_changes_still_invalidate(self):
        baseline = {
            "version": 6,
            "object": {
                "artifacts": [
                    {"packageRef": {"identity": "one"}, "path": "/one", "source": {"checksum": "one"}},
                    {"packageRef": {"identity": "two"}, "path": "/two", "source": {"checksum": "two"}},
                ],
                "dependencies": [{"identity": "one", "revision": "pin-one"}],
                "orderedValues": ["first", "second"],
            },
        }
        mutations = [
            lambda obj: obj["artifacts"][0]["source"].update(checksum="changed"),
            lambda obj: obj["artifacts"][0].update(path="/changed"),
            lambda obj: obj["artifacts"][0]["packageRef"].update(identity="changed"),
            lambda obj: obj["artifacts"].pop(),
            lambda obj: obj["artifacts"].append(obj["artifacts"][0]),
            lambda obj: obj["dependencies"][0].update(revision="pin-two"),
            lambda obj: obj["orderedValues"].reverse(),
        ]
        for mutate in mutations:
            with self.subTest(mutate=mutate):
                self.write(".build/packages/workspace-state.json", json.dumps(baseline))
                self.record()
                changed = json.loads(json.dumps(baseline))
                mutate(changed["object"])
                self.write(".build/packages/workspace-state.json", json.dumps(changed))
                self.assertFalse(self.matches())

    def test_malformed_workspace_state_is_not_reusable_evidence(self):
        for invalid in ("{broken", "null", "[]"):
            with self.subTest(invalid=invalid):
                self.write(".build/packages/workspace-state.json", "{}")
                self.record()
                self.write(".build/packages/workspace-state.json", invalid)
                self.assertFalse(self.matches())
                with self.assertRaises(freshness.FreshnessError):
                    self.receipt.record(self.receipt.inputs())

    def test_package_status_uses_a_longer_bounded_budget_than_metadata(self):
        checkout = self.workspace / "checkouts/Dependency"
        checkout.mkdir(parents=True)
        with patch.object(freshness.subprocess, "check_output", side_effect=[b"", b"pin-one"]) as run:
            freshness.package_workspace_fingerprint(self.root, self.workspace)
        status, head = run.call_args_list
        self.assertEqual(status.args[0], ("git", "status", "--porcelain", "--untracked-files=all"))
        self.assertEqual(status.kwargs["timeout"], 120)
        self.assertEqual(head.args[0], ("git", "rev-parse", "HEAD"))
        self.assertEqual(head.kwargs["timeout"], 30)

    def test_dirty_replaced_or_timed_out_checkout_invalidates_even_with_same_package_lock(self):
        checkout = self.workspace / "checkouts/Dependency"
        checkout.mkdir(parents=True)
        original = freshness.command
        state = {"dirty": False, "head": "pin-one", "timeout": False}
        def command(root, *args, timeout=30):
            if root == checkout:
                if args[1] == "status":
                    if state["timeout"]:
                        raise subprocess.TimeoutExpired(args, timeout)
                    return b" M Source.swift\n" if state["dirty"] else b""
                return state["head"].encode()
            return original(root, *args, timeout=timeout)
        with patch.object(freshness, "command", side_effect=command):
            self.record()
            state["dirty"] = True
            self.assertFalse(self.matches())
            state["dirty"] = False
            self.assertTrue(self.matches())
            state["head"] = "pin-two"
            self.assertFalse(self.matches())
            state["head"] = "pin-one"
            state["timeout"] = True
            self.assertFalse(self.matches())
            with self.assertRaises(subprocess.TimeoutExpired):
                self.record()

    def test_parent_push_hook_environment_does_not_redirect_dependency_git(self):
        checkout = self.workspace / "checkouts/Dependency"
        checkout.mkdir(parents=True)
        subprocess.run(["git", "init", "-q", str(checkout)], check=True)
        (checkout / "Source.swift").write_text("// dependency fixture\n")
        subprocess.run(["git", "-C", str(checkout), "add", "."], check=True)
        subprocess.run([
            "git", "-C", str(checkout), "-c", "user.name=Fixture",
            "-c", "user.email=fixture@example.invalid", "-c", "commit.gpgSign=false",
            "commit", "-qm", "Fixture",
        ], check=True)
        expected = freshness.package_workspace_fingerprint(self.root, self.workspace)
        with patch.dict(os.environ, {
            "GIT_DIR": str(self.root / ".git"),
            "GIT_WORK_TREE": str(self.root),
            "GIT_INDEX_FILE": str(self.root / ".git/index"),
        }):
            self.assertEqual(
                freshness.package_workspace_fingerprint(self.root, self.workspace), expected
            )
            self.record()
            self.assertTrue(self.matches())

    def test_other_architecture_and_product_copies_are_not_current_extraction(self):
        self.record()
        self.write(".build/extraction/Build/Intermediates.noindex/Objects-normal/x86_64/Stale.stringsdata", "{}")
        self.write(".build/extraction/Build/Products/Fixture.app/arm64/Copy.stringsdata", "{}")
        self.assertTrue(self.matches())
        files = freshness.extraction_files(self.derived, "arm64")
        self.assertEqual(len(files), 1)

    def test_external_config_symlink_bytes_are_fingerprinted_not_exposed(self):
        target = self.write(".build/local-key.xcconfig", "PRIVATE_KEY = one")
        config = self.root / "Config/Secrets.local.xcconfig"
        config.unlink()
        config.symlink_to(target)
        self.record()
        target.write_text("PRIVATE_KEY = two")
        self.assertFalse(self.matches())

    def args(self, **overrides):
        values = dict(platform=None, no_build=False, clean=False, quiet=True,
                      reuse_if_unchanged=True, check=True)
        return argparse.Namespace(**{**values, **overrides})

    def execute(self, args, *, build=None, sync=None, validation=0):
        patches = [
            patch.object(SYNC, "REPO", self.root),
            patch.object(SYNC, "CATALOG", self.catalog),
            patch.object(SYNC, "DERIVED", self.derived),
            patch.object(SYNC, "CLONED_SOURCE_PACKAGES", self.workspace),
            patch.object(SYNC, "ARCH", "arm64"),
            patch.object(SYNC, "build_for_extraction",
                         side_effect=build or (lambda _platforms, _quiet, receipt: receipt.inputs())),
            patch.object(SYNC, "collect_stringsdata", return_value=[
                self.derived / "Build/Intermediates.noindex/Objects-normal/arm64/Example.stringsdata"
            ]),
            patch.object(SYNC, "check_conflicts", return_value=0),
            patch.object(SYNC, "validate_catalog", return_value=validation),
            patch.object(SYNC, "sync", side_effect=sync),
        ]
        active = [p.start() for p in patches]
        try:
            result = SYNC.extract_and_sync(args)
            return result, active[5], active[8], active[9]
        finally:
            for p in reversed(patches):
                p.stop()

    def test_warm_check_skips_only_build_and_still_syncs_and_validates(self):
        self.record()
        result, build, validate, sync = self.execute(self.args())
        self.assertEqual(result, 0)
        build.assert_not_called()
        validate.assert_called_once()
        sync.assert_called_once()
        self.assertTrue(sync.call_args.kwargs["allow_stale"])

    def test_cache_miss_runs_the_real_build_before_recording(self):
        result, build, _, _ = self.execute(self.args())
        self.assertEqual(result, 0)
        build.assert_called_once()
        self.assertEqual(build.call_args.args[0], ["ios", "macos", "tvos"])
        self.assertTrue(self.matches())

    def test_mac_extraction_build_uses_native_unsigned_scheme(self):
        with patch.object(SYNC.subprocess, "run", return_value=subprocess.CompletedProcess([], 0)) as run:
            SYNC.build_for_extraction(["macos"], quiet=True)
        command = run.call_args.args[0]
        self.assertEqual(command[command.index("-scheme") + 1], "PlozzMac")
        self.assertEqual(command[command.index("-destination") + 1], "generic/platform=macOS")
        self.assertIn("SWIFT_EMIT_LOC_STRINGS=YES", command)
        self.assertIn("CODE_SIGNING_ALLOWED=NO", command)

    def test_failing_build_invalidates_old_receipt_before_attempt(self):
        self.record()
        def fail(*_):
            self.assertFalse(self.receipt.path.exists())
            raise SystemExit(1)
        with self.assertRaises(SystemExit):
            self.execute(self.args(reuse_if_unchanged=False), build=fail)
        self.assertFalse(self.matches())

    def test_partial_and_unsafe_no_build_cannot_seed_a_complete_receipt(self):
        for args in (self.args(platform="tvos", reuse_if_unchanged=False),
                     self.args(platform="macos", reuse_if_unchanged=False),
                     self.args(no_build=True, reuse_if_unchanged=False)):
            with self.subTest(args=args):
                self.record()
                result, _, _, sync = self.execute(args)
                self.assertEqual(result, 0)
                self.assertFalse(self.receipt.path.exists())
                self.assertFalse(sync.call_args.kwargs["allow_stale"])

    def test_partial_build_excludes_other_sdks_and_full_sync_requires_mac_shell(self):
        def emit(configuration, module, folder="Sources"):
            source = self.write(f"{folder}/{module}/View.swift", 'Text("Example")')
            return self.write(
                f".build/extraction/Build/Intermediates.noindex/Plozz.build/{configuration}/"
                f"{module}.build/Objects-normal/arm64/View.stringsdata",
                json.dumps({"source": str(source), "tables": {"Localizable": [{"key": module}]}}),
            )
        ios = emit("Debug-iphonesimulator", "AppShelliOS")
        widget = emit("Debug-iphonesimulator", "Widget", "Widgets")
        tv = emit("Debug-appletvsimulator", "AppShell")
        shared = emit("Debug", "CoreModels")
        emit("Debug", "MacPresentationTests", "Tests")
        emit("Debug", "Vendor", ".build/checkouts")
        with patch.object(SYNC, "REPO", self.root), patch.object(SYNC, "DERIVED", self.derived):
            with self.assertRaisesRegex(freshness.FreshnessError, "AppShellMac"):
                SYNC.collect_stringsdata("arm64", sorted(SYNC.PLATFORMS))
            mac = emit("Debug", "AppShellMac")
            self.assertCountEqual(SYNC.collect_stringsdata("arm64", ["macos"]), [mac, shared])
            self.assertCountEqual(SYNC.collect_stringsdata("arm64", sorted(SYNC.PLATFORMS)), [ios, tv, mac, shared, widget])
            mac.write_text("{")
            with self.assertRaisesRegex(freshness.FreshnessError, "Unreadable"):
                SYNC.collect_stringsdata("arm64", sorted(SYNC.PLATFORMS))

    def test_out_of_date_check_restores_catalog_and_does_not_cache_success(self):
        before = self.catalog.read_text()
        result, _, _, _ = self.execute(self.args(), sync=lambda *_a, **_k: self.catalog.write_text('{"changed":true}'))
        self.assertEqual(result, 1)
        self.assertEqual(self.catalog.read_text(), before)
        self.assertFalse(self.receipt.path.exists())

    def prepare_hook(self):
        self.write("tools/main-landing.py", (TOOLS / "main-landing.py").read_text())
        self.write("tools/check.sh", (TOOLS / "check.sh").read_text()).chmod(0o755)
        self.write("bin/python3", f'''#!/bin/sh
case "$1" in
  tools/main-landing.py|tools/l10n-*.py) exec "{sys.executable}" "$@" ;;
  *) exit 0 ;;
esac
''').chmod(0o755)
        self.write("tools/check-settings-search.sh", '''#!/bin/sh
echo settings >> "$HOOK_LOG"
test "$FAIL_STEP" != settings
''').chmod(0o755)
        self.write("tools/l10n-guard.sh", '#!/bin/sh\necho guard >> "$HOOK_LOG"\n')
        (self.root / "tools/l10n-guard.sh").chmod(0o755)
        for name in ("testflight-resolutions.py", "l10n-sync.py", "l10n-export-source.py"):
            self.write("tools/" + name, """
import json,os,sys
from pathlib import Path
with open(os.environ["HOOK_LOG"],"a") as stream:
    stream.write(json.dumps([Path(__file__).name,*sys.argv[1:]])+"\\n")
raise SystemExit(7 if os.environ.get("FAIL_STEP")==Path(__file__).name else 0)
""")
        return self.write(".githooks/pre-push", (TOOLS.parent / ".githooks/pre-push").read_text())

    def run_hook(self, update, **overrides):
        env = {**os.environ, "HOOK_LOG": str(self.root / "hook.log"),
               "PATH": f"{self.root}/bin:{os.environ['PATH']}", **overrides}
        # Stub checks in this independent repository do not inherit the caller's locks.
        for name in ("PLOZZ_MAIN_LANDING_FD", "APPLE_BUILD_LEASE_LOCK_FD", "APPLE_BUILD_LEASE_PROOF_FD"):
            env.pop(name, None)
        return subprocess.run(["bash", str(self.root / ".githooks/pre-push")], cwd=self.root,
                              input=update, text=True, capture_output=True, env=env)

    def test_main_hook_validates_catalog_without_rebuilding_at_publication(self):
        self.prepare_hook()
        log = self.root / "hook.log"
        result = self.run_hook("feature a refs/heads/main b\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        lines = log.read_text().splitlines()
        self.assertEqual(json.loads(lines[0]), ["testflight-resolutions.py", "--lint", "b", "a"])
        self.assertIn("guard", lines)
        self.assertEqual(lines.count("settings"), 1)
        calls = [json.loads(line) for line in lines[1:] if line.startswith("[")]
        sync = [call for call in calls if call[0] == "l10n-sync.py"]
        self.assertEqual(len(sync), 1)
        self.assertEqual(sync[0], ["l10n-sync.py", "--validate-only"])
        self.assertTrue(any("--check-snapshot" in call for call in calls))

    def test_portable_checks_catch_swift_syntax_and_keep_settings_and_localization(self):
        self.prepare_hook()
        log = self.root / "hook.log"
        env = dict(os.environ, HOOK_LOG=str(log), PATH=f"{self.root}/bin:{os.environ['PATH']}")
        for source, valid in [("struct Broken {", False), ("struct Valid {}", True)]:
            self.write("Sources/Example.swift", source)
            result = subprocess.run(["tools/check.sh", "--portable"], cwd=self.root, env=env,
                                    text=True, capture_output=True, timeout=30)
            self.assertEqual(result.returncode == 0, valid, result.stdout + result.stderr)
            if not valid:
                self.assertIn("Example.swift", result.stderr)
                self.assertFalse(log.exists())
        self.assertIn("settings", log.read_text().splitlines())
        self.assertIn("guard", log.read_text().splitlines())

    def test_hook_stops_on_failed_check_and_leaves_feature_push_fast(self):
        self.prepare_hook()
        log = self.root / "hook.log"
        for step, check in (("l10n-sync.py", "string-catalog"), ("settings", "settings-search")):
            result = self.run_hook("feature a refs/heads/main b\n", FAIL_STEP=step)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(f"FAIL  {check}", result.stdout)
            log.unlink()
        result = self.run_hook("feature a refs/heads/feature b\n", FAIL_STEP="l10n-sync.py")
        self.assertEqual(result.returncode, 0)
        self.assertFalse(log.exists())

    def test_isolated_hook_does_not_borrow_parent_lock_descriptors(self):
        self.prepare_hook()
        with patch.dict(os.environ, {
            "PLOZZ_MAIN_LANDING_FD": "99999",
            "APPLE_BUILD_LEASE_LOCK_FD": "99998",
            "APPLE_BUILD_LEASE_PROOF_FD": "99997",
        }):
            result = self.run_hook("feature a refs/heads/main b\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("--check-snapshot", (self.root / "hook.log").read_text())


if __name__ == "__main__":
    unittest.main()
