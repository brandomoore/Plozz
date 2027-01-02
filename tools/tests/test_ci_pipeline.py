#!/usr/bin/env python3
"""CI topology, trust boundaries, cache compatibility, and failure regressions.

These checks use only the standard library. actionlint separately validates the
complete GitHub Actions YAML/expression grammar.
"""

from __future__ import annotations

import importlib.util
from collections import Counter
from contextlib import redirect_stdout
from io import StringIO
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import textwrap
import time
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))


def load_tool(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / f"tools/{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


CACHE = load_tool("ci-cache")
HOSTED = load_tool("ci-hosted")
RETRY = load_tool("ci-retry")
SHARDS = load_tool("ci-shards")
XCODE = load_tool("select-ci-xcode")
WORKFLOW = (ROOT / ".github/workflows/ci.yml").read_text()
PREPARE = (ROOT / ".github/actions/ci-prepare/action.yml").read_text()
SAVE = (ROOT / ".github/actions/ci-save/action.yml").read_text()
TRUST = (
    "success() && github.ref == 'refs/heads/main' && "
    "(github.event_name == 'push' || github.event_name == 'workflow_dispatch')"
)


def named_blocks(source: str, indent: int) -> dict[str, str]:
    matches = list(re.finditer(rf"(?m)^{' ' * indent}([\w-]+):\s*\n", source))
    return {
        match[1]: source[match.end(): matches[index + 1].start() if index + 1 < len(matches) else len(source)]
        for index, match in enumerate(matches)
    }


JOBS = named_blocks(WORKFLOW.split("\njobs:\n", 1)[1], 2)


class PrivacyManifestTests(unittest.TestCase):
    def test_app_reasons_match_first_party_usage(self):
        shared = {
            "NSPrivacyAccessedAPICategoryFileTimestamp": {"C617.1"},
            "NSPrivacyAccessedAPICategorySystemBootTime": {"35F9.1"},
            "NSPrivacyAccessedAPICategoryUserDefaults": {"CA92.1"},
        }
        for platform, disk_reasons in (
            ("tvOS", {"85F4.1"}),
            ("iOS", {"85F4.1", "E174.1"}),
        ):
            with self.subTest(platform=platform):
                path = ROOT / "App/Privacy" / platform / "PrivacyInfo.xcprivacy"
                manifest = plistlib.loads(path.read_bytes())
                entries = manifest["NSPrivacyAccessedAPITypes"]
                actual = {
                    entry["NSPrivacyAccessedAPIType"]: set(entry["NSPrivacyAccessedAPITypeReasons"])
                    for entry in entries
                }
                self.assertEqual(len(entries), len(actual), "Do not duplicate API categories")
                self.assertEqual(
                    actual, {**shared, "NSPrivacyAccessedAPICategoryDiskSpace": disk_reasons}
                )

    def test_each_executable_bundles_its_own_manifest(self):
        project = (ROOT / "project.yml").read_text()
        targets = named_blocks(named_blocks(project, 0)["targets"], 2)
        for target, path in (
            ("Plozz", "App/Privacy/tvOS/PrivacyInfo.xcprivacy"),
            ("PlozziOS", "App/Privacy/iOS/PrivacyInfo.xcprivacy"),
            ("PlozzTopShelf", "TopShelf/PrivacyInfo.xcprivacy"),
            ("PlozzWidgets", "App/Privacy/Widgets/PrivacyInfo.xcprivacy"),
        ):
            with self.subTest(target=target):
                self.assertIn(f"- path: {path}\n        buildPhase: resources", targets[target])
        extension = plistlib.loads((ROOT / "TopShelf/PrivacyInfo.xcprivacy").read_bytes())
        self.assertEqual(extension["NSPrivacyAccessedAPITypes"], [])


class AttributionTests(unittest.TestCase):
    def test_license_references_follow_committed_dependency_pins(self):
        packages = json.loads((ROOT / "Package.resolved").read_text())["pins"]
        pins = {pin["identity"]: pin["state"] for pin in packages}
        notice = (ROOT / "NOTICE.md").read_text()
        attributions = (ROOT / "Sources/CoreModels/PlozzAttributions.swift").read_text()
        self.assertIn(pins["aetherengine"]["revision"], notice)
        for package in packages:
            with self.subTest(package=package["identity"]):
                ref = package["state"].get("version") or package["state"]["revision"]
                self.assertIn(package["location"].removesuffix(".git") + "/tree/" + ref, attributions)
        for identity in ("ffmpegbuild-spm", "libdovi"):
            self.assertIn(f'`{pins[identity]["version"]}`', notice)
        self.assertNotIn("libtruehd", pins)

    def test_metadata_services_and_bundled_fonts_are_credited(self):
        attributions = (ROOT / "Sources/CoreModels/PlozzAttributions.swift").read_text()
        metadata = (ROOT / "Sources/CoreModels/MetadataSourceAttribution.swift").read_text()
        services = re.findall(r'name:\s*"([^"]+)"', metadata)
        services += ["Emby", "Silo", "WeTrakr", "Last.fm", "Seerr", "LRCLIB", "IntroDB",
                     "TheIntroDB", "Cover Art Archive", "Wikimedia Commons"]
        for service in services:
            with self.subTest(service=service):
                self.assertIn(service, attributions)
        normalized = re.sub(r"[^a-z0-9]", "", attributions.lower())
        for directory in (ROOT / "App/Resources/Fonts", ROOT / "Sources/CoreUI/Resources"):
            for path in sorted([*directory.glob("*.ttf"), *directory.glob("*.otf")]):
                with self.subTest(font=path.name):
                    family = re.sub(r"[^a-z0-9]", "", path.stem.split("-")[0].lower())
                    self.assertIn(family, normalized)
        titles = re.findall(r'title:\s*"([^"]+)"', attributions)
        self.assertEqual(len(titles), len(set(titles)))

    def test_current_engine_components_replace_retired_stack_credits(self):
        attributions = (ROOT / "Sources/CoreModels/PlozzAttributions.swift").read_text()
        for current in ("dav1d", "zimg", "WTFPL", "libzvbi", "SMBClient", "Sentry",
                        "Swift Runtime Library Exception", "FreeType License", "libbluray", "OpenJDK", "DejaVu"):
            self.assertIn(current, attributions)
        for retired in ("libavdevice", "libplacebo", "MoltenVK", "GnuTLS", "Nettle",
                        "GMP", "AMSMB2", "OpenSSL", "YouTubeKit", "LibDTSX"):
            self.assertNotIn(retired, attributions)


def run_block(source: str) -> str:
    match = re.search(r"(?m)^([ ]+)run: \|\n((?:\1  .*\n|\n)+)", source)
    if not match:
        raise AssertionError("Expected a literal run block")
    return textwrap.dedent(match[2])


class WorkflowTests(unittest.TestCase):
    def test_longest_focus_suites_do_not_share_a_runner(self):
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "Fixture.swift"
            slow = {"IPTVContinuityHostedTests", "HomeRowArrangementHostedTests"}
            for classes in (slow | {"HomeTests"}, {"HomeTests", "OtherTests"}):
                source.write_text("".join(f"class {name}: XCTestCase {{}}\n" for name in sorted(classes)))
                with patch.object(SHARDS, "focus_source_paths", return_value=[source]):
                    items = SHARDS.focus_test_classes()
                self.assertCountEqual(items, classes)
                for index in (1, 2):
                    self.assertLessEqual(len(slow.intersection(SHARDS.partition(items, index, 2))), 1)

    def test_installed_release_wins_over_newer_rc_aliases_and_older_default(self):
        scratch = ROOT / ".build/ci-pipeline-tests"
        scratch.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=scratch) as directory:
            applications = Path(directory)

            def install(name):
                app = applications / f"Xcode_{name}.app"
                binary = app / "Contents/Developer/usr/bin/xcodebuild"
                binary.parent.mkdir(parents=True)
                binary.touch()
                return app

            (applications / "Xcode.app").symlink_to(install("26.6"))
            (applications / "Xcode_27.3.app").symlink_to(install("27.3_Release_Candidate"))
            install("27.4_beta")
            with self.assertRaisesRegex(ValueError, "No release Xcode"):
                XCODE.release_xcode(applications)
            install("27.1")
            current = install("27.2")
            self.assertEqual(XCODE.release_xcode(applications), current / "Contents/Developer")

    def test_empty_shards_and_failed_or_empty_selectors_cannot_run_the_default_suite(self):
        with self.assertRaisesRegex(SystemExit, "empty shards"):
            SHARDS.verify(["single"], 2)
        with self.assertRaisesRegex(SystemExit, "empty shards"):
            SHARDS.partition([], 1, 1)
        for lane in ("package-tests", "hosted-focus"):
            script = run_block(JOBS[lane]).replace("${{ matrix.shard }}", "1")
            for selector in ("return 0", "echo incomplete; return 8"):
                with self.subTest(lane=lane, selector=selector):
                    result = subprocess.run(
                        ["bash", "-e", "-c", f"python3() {{ {selector}; }}\n{script}"],
                        cwd=ROOT / "tools/tests", capture_output=True, text=True,
                    )
                    self.assertNotEqual(result.returncode, 0)
                    self.assertNotIn("Shard 1/", result.stdout)

    def test_existing_triggers_permissions_and_concurrency_are_preserved(self):
        self.assertIn(
            "on:\n  push:\n    branches: [ main ]\n  pull_request:\n  workflow_dispatch:",
            WORKFLOW,
        )
        self.assertIn("permissions:\n  contents: read", WORKFLOW)
        self.assertIn(
            "  group: ci-${{ github.run_attempt > 1 && github.run_id || github.ref }}\n"
            "  cancel-in-progress: ${{ github.ref != 'refs/heads/main' }}",
            WORKFLOW,
        )
        self.assertNotIn("pull_request_target", WORKFLOW)
        self.assertNotIn("secrets.", WORKFLOW + PREPARE + SAVE)
        self.assertEqual(WORKFLOW.count("uses: actions/checkout@v5"), 6)
        self.assertEqual(WORKFLOW.count("persist-credentials: false"), 6)

    def test_expensive_lanes_are_independent_after_preflight(self):
        self.assertEqual(set(JOBS), {"guards", *CACHE.LANES, "build-and-test"})
        self.assertNotIn("needs:", JOBS["guards"])
        for lane in CACHE.LANES:
            with self.subTest(lane=lane):
                block = JOBS[lane]
                self.assertIn("    needs: guards\n", block)
                self.assertEqual(block.count("needs:"), 1)
                self.assertIn("    runs-on: xcode-27\n", block)
                timeout = {"app-build": 60, "package-tests": 80, "hosted-focus": 180,
                           "hosted-iphone": 180, "hosted-mac": 180}[lane]
                self.assertIn(f"    timeout-minutes: {timeout}\n", block)
                self.assertIn(f"          lane: {lane}\n", block)
                self.assertIn("uses: ./.github/actions/ci-prepare", block)
        self.assertNotIn("strategy:", JOBS["app-build"])
        for lane, shards in (("package-tests", "[1, 2, 3]"), ("hosted-focus", "[1, 2]")):
            with self.subTest(sharded=lane):
                self.assertIn("      fail-fast: false\n", JOBS[lane])
                self.assertIn(f"        shard: {shards}\n", JOBS[lane])
        self.assertNotIn("continue-on-error", WORKFLOW + PREPARE + SAVE)

    def test_apple_jobs_share_bounded_queues_without_replacing_pending_checks(self):
        groups = Counter()
        for lane in ("guards", *CACHE.LANES):
            with self.subTest(lane=lane):
                block = JOBS[lane]
                queue = named_blocks(block, 4)["concurrency"]
                self.assertIn("      queue: max\n", queue)
                self.assertNotIn("cancel-in-progress:", queue)
                group = re.search(r"(?m)^      group: (.+)$", queue)[1]
                if lane == "guards":
                    self.assertEqual(group, "plozz-ci-preflight")
                    continue
                matrix = re.search(r"(?m)^        shard: (.+)$", block)
                shards = json.loads(matrix[1]) if matrix else [None]
                expanded = {group.replace("${{ matrix.shard }}", str(shard)) for shard in shards}
                self.assertEqual(len(expanded), len(shards), "Keep shards of the same suite parallel")
                groups.update(expanded)
        self.assertEqual(len(groups), 5)
        self.assertEqual(sorted(groups.values()), [1, 1, 2, 2, 2], "Don't stack three jobs in one queue")
        for shard in (1, 2):
            self.assertEqual(groups[f"plozz-ci-focus-{shard}"], 1, "Don't wait behind a full focus run to start package tests")

    def test_shared_preflight_runs_without_cache_gates(self):
        before_artifact = JOBS["guards"].split("- name: Retain preflight diagnostics")[0]
        self.assertIn("run: tools/check.sh --ci\n", before_artifact)
        self.assertNotIn("if:", before_artifact)
        self.assertIn('GIT_CONFIG_PARAMETERS: "\'safe.bareRepository=all\'"', WORKFLOW)

    def test_full_matrix_and_hosted_tests_remain_unconditional_and_bounded(self):
        self.assertIn("tools/ci-shards.py package --index", JOBS["package-tests"])
        self.assertIn("tools/ci-shards.py focus --index", JOBS["hosted-focus"])
        self.assertIn(
            'python3 tools/run-bounded.py 3600 "package test shard" -- \\\n'
            '            tools/run-tests.sh "${SELECTED[@]}"\n',
            JOBS["package-tests"],
        )
        package_deadline = int(re.search(
            r'run-bounded\.py (\d+) "package test shard"', JOBS["package-tests"]
        )[1])
        package_job_minutes = int(re.search(r"timeout-minutes: (\d+)", JOBS["package-tests"])[1])
        self.assertGreaterEqual(package_job_minutes * 60 - package_deadline, 15 * 60,
                                "Keep setup, timeout teardown, and diagnostic uploads inside the outer job budget.")
        self.assertIn('tools/run-focus-tests.sh "${SELECTED[@]}"', JOBS["hosted-focus"])
        self.assertIn('PLOZZ_FOCUS_TEST_TIMEOUT: "4800"', JOBS["hosted-focus"])
        self.assertEqual(
            re.findall(r"PLOZZ_FOCUS_TEST_TIMEOUT:\s*([^\n]+)", WORKFLOW + PREPARE),
            ['"4800"'],
        )
        self.assertEqual(
            re.findall(r"PLOZZ_FOCUS_BUILD_TIMEOUT:\s*([^\n]+)", WORKFLOW + PREPARE),
            ['"5400"'],
        )
        hosted_deadlines = [
            int(re.search(rf'{name}:\s*"(\d+)"', JOBS["hosted-focus"])[1])
            for name in ("PLOZZ_FOCUS_BUILD_TIMEOUT", "PLOZZ_FOCUS_TEST_TIMEOUT")
        ]
        hosted_job_minutes = int(re.search(r"timeout-minutes: (\d+)", JOBS["hosted-focus"])[1])
        # A cold hosted build takes over 30 minutes on a fork cache; the bounds
        # match the original single job and leave 20 minutes inside the job.
        self.assertGreaterEqual(
            hosted_job_minutes * 60 - sum(hosted_deadlines), 10 * 60,
            "Keep setup, timeout teardown, and diagnostic uploads outside both hosted deadlines.",
        )
        for lane in ("package-tests", "hosted-focus", "hosted-iphone", "hosted-mac"):
            before_save = JOBS[lane].split("- name: Save successful trusted caches")[0]
            self.assertNotIn("if:", before_save)
        for unsafe in (
            "-only-testing", "-skip-testing", "test-fast.sh",
            "PLOZZ_SKIP_", "PLOZZ_HANG_SECS:",
            "PLOZZ_RESULT_TIMEOUT:", "PLOZZ_PARALLEL: YES",
        ):
            self.assertNotIn(unsafe, WORKFLOW + PREPARE)

    def test_hosted_individual_hangs_retain_a_bounded_failure_verdict(self):
        runner = (ROOT / "tools/run-focus-tests.sh").read_text()
        execution = runner.split("xcodebuild test-without-building", 1)[1]
        self.assertIn("-test-timeouts-enabled YES", execution)
        self.assertIn("-default-test-execution-time-allowance 600", execution)
        self.assertIn("-maximum-test-execution-time-allowance 600", execution)
        self.assertIn("-collect-test-diagnostics on-failure", execution)
        self.assertNotIn("-collect-test-diagnostics never", execution)
        self.assertIn('xcresult-summary.py verdict "$RUN_DIR/summary.json"', execution)

    def test_only_engine_builds_require_xcode_27(self):
        self.assertIn("    runs-on: macos-26\n", JOBS["guards"])
        self.assertNotIn("select-ci-xcode.py", JOBS["guards"])
        for lane in CACHE.LANES:
            with self.subTest(lane=lane):
                self.assertIn("    runs-on: xcode-27\n", JOBS[lane])
        self.assertLess(PREPARE.index('tools/select-ci-xcode.py >> "$GITHUB_ENV"'),
                        PREPARE.index("xcodebuild -version"))
        for source in (JOBS["guards"], PREPARE):
            self.assertIn("xcodebuild -version", source)
            self.assertIn("xcrun swift --version", source)
        self.assertNotIn("xcode-select", WORKFLOW + PREPARE)
        self.assertNotIn("Xcode_26", WORKFLOW + PREPARE)

    def test_cache_hits_do_not_skip_generation_or_sdk_selection(self):
        self.assertLess(PREPARE.index("xcodebuild -version"), PREPARE.index("ci-cache.py keys"))
        self.assertIn("inputs.lane != 'app-build' && inputs.lane != 'hosted-mac'", PREPARE)
        self.assertIn("inputs.lane == 'hosted-iphone' && 'iphonesimulator' || 'appletvsimulator'", PREPARE)
        self.assertIn('tools/select-ci-simulator.py --sdk "$SDK" --sdk-version "$sdk_version"', PREPARE)
        self.assertIn('PLOZZ_SIM_ID=%s\\n', PREPARE)
        self.assertLess(PREPARE.index("tools/generate-project.sh"), PREPARE.index("ci-cache.py keys"))
        self.assertLess(PREPARE.index("ci-cache.py keys"), PREPARE.index("actions/cache/restore"))
        self.assertNotIn("cache-hit ==", PREPARE)
        self.assertNotIn("xcodegen generate", PREPARE)

    def test_normal_ci_does_not_build_or_enable_the_experimental_java_runtime(self):
        source = WORKFLOW + PREPARE + SAVE
        self.assertNotIn("build-disc-runtime.py", source)
        self.assertNotIn("PLOZZ_EXPERIMENTAL_BDJ", source)

    def test_cache_saves_are_successful_main_only_and_have_one_package_writer(self):
        self.assertEqual(WORKFLOW.count("if: ${{ " + TRUST + " }}"), 5)
        self.assertEqual(SAVE.count("if: ${{ " + TRUST), 3)
        self.assertEqual(WORKFLOW.count("seed-packages: 'true'"), 1)
        self.assertIn("seed-packages: 'true'", JOBS["app-build"])
        self.assertIn("inputs.seed-packages == 'true'", SAVE)
        self.assertIn("inputs.build-hit != 'true'", SAVE)
        self.assertIn("inputs.package-hit != 'true'", SAVE)
        self.assertEqual(SAVE.count("uses: actions/cache/save@v6"), 2)
        self.assertNotIn("actions/cache/save", PREPARE)
        self.assertNotIn("uses: actions/cache@", WORKFLOW + PREPARE + SAVE)

    def test_shared_cache_is_compressed_only_and_fallback_is_lane_compatible(self):
        package_paths = (
            ".build/ci/swiftpm-cache/repositories\n"
            "          .build/ci/swiftpm-cache/artifacts"
        )
        self.assertIn(package_paths, PREPARE)
        self.assertIn(package_paths, SAVE)
        self.assertEqual(PREPARE.count("restore-keys:"), 1)
        self.assertIn("restore-keys: ${{ steps.keys.outputs.build-prefix }}", PREPARE)
        for unsafe in ("~/", "$HOME", "$RUNNER_TEMP", "/tmp/", "rm -rf", "keychains", "Provisioning"):
            self.assertNotIn(unsafe, WORKFLOW + PREPARE + SAVE)

    def test_timestamp_restore_and_capture_are_bound_to_the_matching_lane_snapshot(self):
        self.assertLess(
            PREPARE.index("- name: Restore lane-private compilation"),
            PREPARE.index('python3 tools/ci-cache.py restore "$CI_LANE"'),
        )
        self.assertLess(
            SAVE.index('python3 tools/ci-cache.py record "$CI_LANE"'),
            SAVE.index("- name: Save lane-private compilation"),
        )
        self.assertIn("CI_LANE: ${{ inputs.lane }}", SAVE)
        for lane in CACHE.LANES:
            saving = JOBS[lane].split("uses: ./.github/actions/ci-save")[1]
            self.assertIn(f"lane: {lane}", saving)
            self.assertIn(CACHE.timestamp_manifest(lane), CACHE.build_paths(lane))

    def test_all_lanes_retain_unique_diagnostics_even_on_failure(self):
        names = []
        for lane in ("guards", *CACHE.LANES):
            artifact = JOBS[lane].split("uses: actions/upload-artifact@v7")[1]
            name = re.search(r"(?m)^          name: (.+)$", artifact)[1]
            names.append(name)
            self.assertTrue(name.startswith(f"{lane}-diagnostics-"))
            self.assertIn("${{ github.run_id }}-${{ github.run_attempt }}", name)
            self.assertIn("retention-days: 7", artifact)
            self.assertIn("if: ${{ always() }}", JOBS[lane])
            self.assertNotIn("DerivedData", artifact)
            self.assertNotIn("SourcePackages", artifact)
        self.assertEqual(len(names), len(set(names)))
        self.assertIn(".build/test-results", JOBS["package-tests"])
        self.assertIn(".build/focus-test-results", JOBS["hosted-focus"])
        for lane, platform in (("hosted-iphone", "ios"), ("hosted-mac", "macos")):
            job = JOBS[lane]
            self.assertIn(f'.build/ci-logs/{lane}\n            .build/xcresults/{platform}\n', job)
            self.assertIn('shell: bash', job)  # Explicit bash gives Actions -eo pipefail.
            self.assertIn(f'python3 tools/ci-hosted.py {platform} 2>&1 | tee "$PLOZZ_LOG_DIR/hosted.log"', job)
            budget = int(re.search(r'PLOZZ_BUILD_TIMEOUT: "(\d+)"', job)[1])
            minutes = int(re.search(r"timeout-minutes: (\d+)", job)[1])
            self.assertGreaterEqual(minutes * 60 - 2 * budget, 15 * 60)

    def test_app_build_uses_explicit_private_storage_and_original_compile_flags(self):
        build = JOBS["app-build"]
        for fragment in (
            'configure_plozz_package_resolution "$PLOZZ_CLONED_SOURCE_PACKAGES"',
            '"${PACKAGE_RESOLUTION_ARGS[@]}"',
            '-derivedDataPath "$PLOZZ_DERIVED_DATA"',
            "-scheme Plozz",
            "'generic/platform=tvOS Simulator'",
            "ARCHS=arm64",
            "ONLY_ACTIVE_ARCH=YES",
            "CODE_SIGNING_ALLOWED=NO",
        ):
            self.assertIn(fragment, build)

    def test_app_log_pipe_preserves_original_failure_status(self):
        # Exercise the actual workflow's post-pipe status handling with harmless
        # stand-ins, including simultaneous build and log-writer failures.
        status_code = run_block(JOBS["app-build"])
        status_code = status_code[status_code.index('statuses=("${PIPESTATUS[@]}")'):]
        for build_status, log_status, expected in ((0, 0, 0), (65, 0, 65), (65, 9, 65), (0, 9, 9)):
            with self.subTest(build=build_status, log=log_status):
                result = subprocess.run(
                    ["bash", "-c", f"(exit {build_status}) | (exit {log_status})\n{status_code}"],
                    capture_output=True,
                    text=True,
                )
                self.assertEqual(result.returncode, expected)

    def test_host_and_test_bundle_keep_one_umbrella_product(self):
        source = (ROOT / "project.yml").read_text().split("\ntargets:\n", 1)[1]
        targets = named_blocks(source.split("\nschemes:\n")[0], 2)
        for target in ("PlozzFocusHost", "PlozzFocusTests"):
            self.assertEqual(re.findall(r"\bproduct: (\w+)", targets[target]), ["AppShell"])
        self.assertIn("target: PlozzFocusHost", targets["PlozzFocusTests"])
        self.assertNotIn("CoreUI.framework", PREPARE + SAVE)


class HostedRunnerTests(unittest.TestCase):
    def setUp(self):
        self.env = {k: v for k, v in os.environ.items() if not k.startswith(("APPLE_BUILD_LEASE_", "PLOZZ_"))}
        scratch = ROOT / ".build/ci-pipeline-tests"
        scratch.mkdir(parents=True, exist_ok=True)
        self.fixture = tempfile.TemporaryDirectory(dir=scratch, prefix="hosted runner ")
        self.addCleanup(self.fixture.cleanup)
        self.root = Path(self.fixture.name)
        (self.root / "tools/lib").mkdir(parents=True)
        (self.root / "Plozz.xcodeproj").mkdir()
        (self.root / "Plozz.xcodeproj/project.pbxproj").touch()
        for name in ("run-focus-tests.sh", "run-bounded.py", "xcresult-summary.py", "lib/local-build.sh",
                     "ci-hosted.py", "lib/swift_source.py", "xcbuild.sh"):
            shutil.copy(ROOT / "tools" / name, self.root / "tools" / name)
        for platform, folder in (("ios", "iOSPresentationTests"), ("macos", "MacPresentationTests")):
            directory = self.root / "Tests" / folder
            directory.mkdir(parents=True)
            for name in HOSTED.HOSTS[platform][2]:
                (directory / f"{name}.swift").write_text(
                    f"class {name}: XCTestCase {{ func testFixture() {{}} }}\n// func testNotDiscovered()"
                )
        (self.root / "tools/lib/apple-build-lease.sh").write_text(
            "acquire_apple_build_shared_lease() { :; }\ninstall_apple_build_lease_traps() { :; }\n"
        )
        (self.root / "tools/lib/swift-package-storage.sh").write_text(
            'configure_plozz_package_resolution() { PACKAGE_RESOLUTION_ARGS=(-clonedSourcePackagesDirPath "$1"); }\n'
        )
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.executable("xcodebuild", """
            import json, os, sys
            from pathlib import Path
            with Path("calls.jsonl").open("a") as log:
                log.write(json.dumps(sys.argv[1:]) + "\\n")
            action = sys.argv[1]
            if action == "build-for-testing":
                products = Path(sys.argv[sys.argv.index("-derivedDataPath") + 1], "Build/Products")
                products.mkdir(parents=True, exist_ok=True)
                scheme = sys.argv[sys.argv.index("-scheme") + 1]
                (products / f"{scheme}_fixture.xctestrun").touch()
            code = "BUILD_EXIT" if action == "build-for-testing" else "TEST_EXIT"
            if action == "test-without-building" and "-only-testing:PlozzFocusTests/PlayerFixture" in sys.argv:
                code = "UI_EXIT"
            sys.exit(int(os.environ.get(code, "0")))
        """)
        self.executable("xcrun", """
            import json, os, sys
            from pathlib import Path
            if sys.argv[1] == "simctl":
                sys.exit(0)
            if os.environ.get("UNREADABLE_RESULT"):
                sys.exit(1)
            count = 1
            if os.environ.get("PRESENTATION_FIXTURE"):
                args = json.loads(Path("calls.jsonl").read_text().splitlines()[-1])
                selected = [arg.split(":")[1].split("/") for arg in args if arg.startswith("-only-testing:")]
                count = len(selected)
                if sys.argv[4] == "tests":
                    children = [dict(nodeType="Test Case", nodeIdentifier=name + "/testFixture()", result="Passed")
                                for _, name in selected]
                    if os.environ.get("MISSING_CLASS"):
                        children.pop()
                    if os.environ.get("SKIPPED_CASE"):
                        children[0]["result"] = "Skipped"
                    print(json.dumps(dict(testNodes=[dict(nodeType="Unit test bundle",
                                         name=selected[0][0], children=children)])))
                    sys.exit(0)
                if os.environ.get("ZERO_TESTS"):
                    count = 0
            failed = bool(os.environ.get("FAILED_RESULT"))
            print(json.dumps(dict(
                result="Failed" if failed else "Passed", totalTestCount=count,
                passedTests=0 if failed else count, failedTests=1 if failed else 0,
                skippedTests=0, expectedFailures=0, testFailures=[]
            )))
        """)
        self.executable("tee", """
            import os, sys
            from pathlib import Path
            content = sys.stdin.read()
            Path(sys.argv[1]).write_text(content)
            print(content, end="")
            code = "BUILD_LOG_EXIT" if sys.argv[1].endswith("/build.log") else "TEST_LOG_EXIT"
            sys.exit(int(os.environ.get(code, "0")))
        """)

    def executable(self, name, body):
        path = self.bin / name
        path.write_text("#!/usr/bin/env python3\n" + textwrap.dedent(body))
        path.chmod(0o755)

    def run_presentation(self, platform, **overrides):
        env = dict(self.env, PATH=f"{self.bin}:{os.environ['PATH']}", CI="true", PRESENTATION_FIXTURE="1",
                   PLOZZ_SIM_ID="owned-fixture-simulator" if platform == "ios" else "", **overrides)
        return subprocess.run(
            ["python3", "tools/ci-hosted.py", platform],
            cwd=self.root, env=env, capture_output=True, text=True, timeout=30,
        )

    def test_presentation_suites_use_the_app_hosts_and_platform_storage_for_both_phases(self):
        for platform, scheme, target, destination in (
            ("ios", "PlozziOSPresentationTests", "PlozziOSPresentationTests", "platform=iOS Simulator,id=owned-fixture-simulator"),
            ("macos", "PlozzMac", "PlozzMacTests", "platform=macOS,arch=arm64"),
        ):
            with self.subTest(platform=platform):
                result = self.run_presentation(platform)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                build, execution = [json.loads(line) for line in (self.root / "calls.jsonl").read_text().splitlines()[-2:]]
                self.assertEqual(build[build.index("-scheme") + 1], scheme)
                self.assertEqual([build[0], execution[0]], ["build-for-testing", "test-without-building"])
                lane = "hosted-iphone" if platform == "ios" else "hosted-mac"
                storage = CACHE.environment(self.root, lane)
                self.assertEqual(build[build.index("-derivedDataPath") + 1], storage["PLOZZ_DERIVED_DATA"])
                self.assertEqual(build[build.index("-clonedSourcePackagesDirPath") + 1], storage["PLOZZ_CLONED_SOURCE_PACKAGES"])
                for call in (build, execution):
                    self.assertEqual(call[call.index("-destination") + 1], destination)
                    selected = [arg for arg in call if arg.startswith("-only-testing:")]
                    self.assertEqual(selected, [f"-only-testing:{target}/{name}" for name in HOSTED.HOSTS[platform][2]])
                    self.assertTrue(selected)

    def test_presentation_driver_failure_and_incomplete_evidence_never_pass(self):
        for flag in ("BUILD_EXIT", "TEST_EXIT", "ZERO_TESTS", "UNREADABLE_RESULT", "MISSING_CLASS", "SKIPPED_CASE"):
            with self.subTest(flag=flag):
                result = self.run_presentation("macos", **{flag: "65"})
                self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                if flag.endswith("_EXIT"):
                    self.assertEqual(result.returncode, 65)

    def test_presentation_rejects_a_partially_executed_class_even_when_totals_agree(self):
        source = self.root / "Tests/iOSPresentationTests/PlexPINPresentationTests.swift"
        source.write_text(source.read_text() + "\nextension PlexPINPresentationTests { func testMissing() async {} }")
        result = self.run_presentation("ios")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("PlexPINPresentationTests/testMissing()", result.stderr)

    def test_presentation_runner_rejects_empty_selection_before_launch(self):
        with patch.dict(HOSTED.HOSTS, macos=("PlozzMac", "PlozzMacTests", ())), patch.object(HOSTED.subprocess, "run") as run:
            with self.assertRaisesRegex(ValueError, "Empty"):
                HOSTED.run_hosted("macos")
            run.assert_not_called()

    def run_runner(self, *selectors, **overrides):
        env = self.env.copy()
        env.update(
            PATH=f"{self.bin}:{env['PATH']}", PLOZZ_SIM_ID="owned-fixture-simulator",
            PLOZZ_FOCUS_BUILD_TIMEOUT="11", PLOZZ_FOCUS_TEST_TIMEOUT="13",
            PLOZZ_HOST_BUILD_SLOTS_DIR=str(self.root / ".host-build-slots"),
            **overrides,
        )
        result = subprocess.run(
            ["bash", "tools/run-focus-tests.sh", "-only-testing:PlozzFocusTests/Fixture", *selectors],
            cwd=self.root, env=env, capture_output=True, text=True, timeout=30,
        )
        calls = [json.loads(line) for line in (self.root / "calls.jsonl").read_text().splitlines()]
        return result, calls

    def test_playback_is_isolated_from_all_focus_tests_and_failure_is_not_lost(self):
        player = "-only-testing:PlozzFocusTests/PlayerFixture"
        playback = "-only-testing:PlozzFocusTests/PlaybackReadAheadBufferingHostedTests"
        subtitles = "-only-testing:PlozzFocusTests/NativeSubtitlePresentationTests"
        result, calls = self.run_runner(player, playback, subtitles, GITHUB_ACTIONS="true", UI_EXIT="65")
        self.assertEqual(result.returncode, 65, result.stdout + result.stderr)
        self.assertEqual([call[0] for call in calls], ["build-for-testing"] + ["test-without-building"] * 3)
        build, *runs = calls
        def selectors(call):
            return [arg for arg in call if arg.startswith("-only-testing:")]
        self.assertEqual(selectors(runs[0]), [player])
        self.assertEqual(selectors(runs[-1]), [playback, subtitles])
        self.assertCountEqual([arg for call in runs for arg in selectors(call)], selectors(build))
        self.assertEqual(len({call[call.index("-xctestrun") + 1] for call in runs}), 1)
        self.assertEqual(len({call[call.index("-resultBundlePath") + 1] for call in runs}), 3)

    def test_skip_filters_keep_the_original_selection_in_one_host(self):
        skip = "-skip-testing:PlozzFocusTests/Fixture/testOmitted"
        result, calls = self.run_runner("-only-testing:PlozzFocusTests/PlaybackFixture", skip, GITHUB_ACTIONS="true")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(len(calls), 2)
        self.assertIn(skip, calls[-1])

    def test_build_and_execution_have_separate_budgets_and_identical_inputs(self):
        result, calls = self.run_runner()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual([call[0] for call in calls], ["build-for-testing", "test-without-building"])
        build, execution = calls
        self.assertEqual(build[build.index("-destination") + 1], execution[execution.index("-destination") + 1])
        manifest = Path(execution[execution.index("-xctestrun") + 1])
        self.assertTrue(manifest.is_relative_to(build[build.index("-derivedDataPath") + 1]))
        self.assertIn("SWIFT_OPTIMIZATION_LEVEL=-O", build)
        self.assertIn("CODE_SIGNING_ALLOWED=NO", build)
        for call in calls:
            self.assertIn("-only-testing:PlozzFocusTests/Fixture", call)
            self.assertEqual(call[call.index("-parallel-testing-enabled") + 1], "NO")
        runner = (ROOT / "tools/run-focus-tests.sh").read_text()
        self.assertIn('${PLOZZ_FOCUS_BUILD_TIMEOUT:-2400}', runner)
        self.assertIn('${PLOZZ_FOCUS_TEST_TIMEOUT:-2400}', runner)
        self.assertIn('tee "$RUN_DIR/build.log"', runner)
        self.assertIn('tee "$RUN_DIR/xcodebuild.log"', runner)

    def test_build_failure_does_not_execute_tests(self):
        result, calls = self.run_runner(BUILD_EXIT="65", BUILD_LOG_EXIT="9")
        self.assertEqual(result.returncode, 65)
        self.assertEqual(len(calls), 1)

    def test_build_timeout_does_not_execute_tests(self):
        result, calls = self.run_runner(BUILD_EXIT="124")
        self.assertEqual(result.returncode, 124)
        self.assertEqual(len(calls), 1)

    def test_failed_build_log_stops_before_tests(self):
        result, calls = self.run_runner(BUILD_LOG_EXIT="9")
        self.assertEqual(result.returncode, 9)
        self.assertEqual(len(calls), 1)

    def test_driver_failure_cannot_be_overridden_by_a_passing_summary(self):
        result, _ = self.run_runner(TEST_EXIT="65", TEST_LOG_EXIT="9")
        self.assertEqual(result.returncode, 65)

    def test_failed_test_log_cannot_pass(self):
        result, _ = self.run_runner(TEST_LOG_EXIT="9")
        self.assertEqual(result.returncode, 9)

    def test_test_timeout_preserves_original_status_without_a_result(self):
        result, _ = self.run_runner(TEST_EXIT="124", UNREADABLE_RESULT="1")
        self.assertEqual(result.returncode, 124)
        self.assertIn("No readable hosted-test result", result.stderr)

    def test_missing_summary_and_failed_summary_cannot_pass(self):
        for flag in ("UNREADABLE_RESULT", "FAILED_RESULT"):
            with self.subTest(flag=flag):
                result, _ = self.run_runner(**{flag: "1"})
                self.assertNotEqual(result.returncode, 0)


class RunnerRecoveryTests(unittest.TestCase):
    def setUp(self):
        self.run = dict(id=123, path=".github/workflows/ci.yml", head_repository={"full_name": RETRY.REPO},
                        head_branch="topic/ci", head_sha="abc", event="workflow_dispatch",
                        status="completed", conclusion="failure", run_attempt=1)
        self.missed = dict(id=42, name="Hosted Mac tests", conclusion="cancelled", labels=["xcode-27"],
                           runner_id=0, runner_name="", steps=[])
        self.jobs = [self.missed, dict(name="Build tvOS simulator app", conclusion="success"),
                     dict(name="Build and test tvOS app", conclusion="failure",
                          steps=[dict(name="Require every CI lane to succeed", conclusion="failure")])]
        self.runs = [self.run.copy()]
        self.responses = {
            "actions/runs/123": self.run,
            "actions/runs/123/attempts/1/jobs?per_page=100": {"jobs": self.jobs, "total_count": 3},
            "check-runs/42/annotations": [{"annotation_level": "failure", "message": RETRY.NO_RUNNER}],
            "git/matching-refs/heads/topic%2Fci": [{"ref": "refs/heads/topic/ci", "object": {"sha": "abc"}}],
            "actions/workflows/ci.yml/runs?branch=topic%2Fci&per_page=100": {"workflow_runs": self.runs},
        }
        self.enterContext(patch.object(RETRY, "read", side_effect=self.responses.__getitem__))
        self.rerun = self.enterContext(patch.object(RETRY.subprocess, "run"))

    def test_capacity_only_retry_preserves_successful_jobs(self):
        self.runs.insert(0, dict(id=124, event="pull_request", head_repository={"full_name": "other/Plozz"}))
        self.assertIn("Hosted Mac tests", RETRY.recover(123, 1, apply=False))
        self.rerun.assert_not_called()
        RETRY.recover(123, 1, apply=True)
        self.rerun.assert_called_once_with(["gh", "run", "rerun", "123", "--repo", RETRY.REPO, "--failed"],
                                            check=True, timeout=60)

    def test_only_preflight_loss_can_explain_skipped_lanes(self):
        self.jobs[1]["conclusion"] = "skipped"
        RETRY.recover(123, 1, apply=True)
        self.rerun.assert_not_called()
        self.missed.update(name="Deterministic preflight", labels=["macos-26"])
        RETRY.recover(123, 1, apply=True)
        self.rerun.assert_called_once()

    def test_never_retry_test_failures_or_other_cancellations(self):
        for other in (dict(conclusion="failure"), dict(runner_id=19), dict(steps=[{"name": "Checkout"}]),
                      dict(labels=["ubuntu-latest"]), dict(id=43)):
            with self.subTest(other=other):
                self.responses["check-runs/43/annotations"] = [{"annotation_level": "failure", "message": "Cancelled"}]
                self.jobs[1] = {**self.missed, **other}
                RETRY.recover(123, 1, apply=True)
                self.rerun.assert_not_called()

    def test_reject_untrusted_stale_and_exhausted_attempts(self):
        for changes in (dict(event="pull_request"), dict(head_repository={"full_name": "other/Plozz"}),
                        dict(path=".github/workflows/other.yml"), dict(status="in_progress"),
                        dict(conclusion="cancelled"), dict(head_sha="old"), dict(run_attempt=3)):
            with self.subTest(changes=changes):
                self.responses["actions/runs/123"] = {**self.run, **changes}
                RETRY.recover(123, changes.get("run_attempt", 1), apply=True)
                self.rerun.assert_not_called()
        self.responses["actions/runs/123"] = self.run
        self.runs[0]["id"] = 124
        RETRY.recover(123, 1, apply=True)
        self.rerun.assert_not_called()

    def test_deleted_branch_or_tag_only_dispatch_cannot_retry(self):
        self.responses["git/matching-refs/heads/topic%2Fci"] = []
        RETRY.recover(123, 1, apply=True)
        self.rerun.assert_not_called()


class AggregateTests(unittest.TestCase):
    def verdict(self, needs):
        script = run_block(JOBS["build-and-test"])
        return subprocess.run(
            ["bash", "-e", "-c", script],
            env=dict(os.environ, NEEDS_JSON=json.dumps(needs)),
            capture_output=True,
            text=True,
        )

    def successes(self):
        return {name: {"result": "success"} for name in ("guards", *CACHE.LANES)}

    def test_exact_compatibility_check_always_waits_for_every_lane(self):
        block = JOBS["build-and-test"]
        self.assertIn("    name: Build and test tvOS app\n", block)
        self.assertIn("    needs: [guards, app-build, package-tests, hosted-focus, hosted-iphone, hosted-mac]\n", block)
        self.assertIn("    if: ${{ always() }}\n", block)
        self.assertIn("NEEDS_JSON: ${{ toJSON(needs) }}", block)
        self.assertEqual(self.verdict(self.successes()).returncode, 0)

    def test_failure_cancellation_and_skip_never_pass(self):
        for lane in ("guards", *CACHE.LANES):
            for status in ("failure", "cancelled", "skipped", "", None):
                with self.subTest(lane=lane, status=status):
                    needs = self.successes()
                    needs[lane]["result"] = status
                    self.assertNotEqual(self.verdict(needs).returncode, 0)

    def test_missing_unexpected_or_resultless_dependencies_fail_closed(self):
        for lane in ("guards", *CACHE.LANES):
            needs = self.successes()
            del needs[lane]
            self.assertNotEqual(self.verdict(needs).returncode, 0)
            needs = self.successes()
            needs[lane] = {}
            self.assertNotEqual(self.verdict(needs).returncode, 0)
        needs = self.successes()
        needs["unexpected"] = {"result": "success"}
        self.assertNotEqual(self.verdict(needs).returncode, 0)
        self.assertNotEqual(self.verdict({}).returncode, 0)


class CacheKeyTests(unittest.TestCase):
    def setUp(self):
        # Keep fixtures inside the checkout, even on machines with a shared /tmp.
        scratch = ROOT / ".build/ci-pipeline-tests"
        scratch.mkdir(parents=True, exist_ok=True)
        self.fixture = tempfile.TemporaryDirectory(dir=scratch, prefix="cache workspace ")
        self.addCleanup(self.fixture.cleanup)
        self.root = Path(self.fixture.name)
        for name in CACHE.CONFIG_INPUTS:
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(f"fixture {name}\n")
        (self.root / "Package.resolved").write_text('{"version": 3, "pins": [{"identity": "dep"}]}')
        project = self.root / "Plozz.xcodeproj"
        project.mkdir()
        (project / "project.pbxproj").write_text(
            "CURRENT_PROJECT_VERSION = 123;\nMARKETING_VERSION = 2026.9.16;\nPRODUCT_NAME = Plozz;\n"
        )
        (project / "Plozz.xcscheme").write_text("<Scheme/>")
        self.toolchain = {
            "workspace": "/checkout/Plozz",
            "xcode": "Xcode 26.2\nBuild version 17C52",
            "host-arch": "arm64",
            "os-build": "24G207",
            "developer": "/Applications/Xcode_26.2.app/Contents/Developer",
            "xcodegen": "Version: 2.44.1",
        }
        for sdk in ("appletvsimulator", "iphonesimulator", "macosx"):
            self.toolchain[f"{sdk}-version"] = "26.2"
            self.toolchain[f"{sdk}-build-version"] = "23K54"
            self.toolchain[f"{sdk}-path"] = f"/Applications/Xcode_26.2.app/SDKs/{sdk}26.2.sdk"
        self.revision = "a" * 40

    def keys(self, **overrides):
        packages, configuration = CACHE.input_fingerprints(self.root)
        return CACHE.cache_keys(
            overrides.get("lane", "app-build"),
            overrides.get("toolchain", self.toolchain),
            packages, configuration, overrides.get("revision", self.revision),
        )

    def test_compiled_roots_are_disjoint_and_do_not_cache_diagnostics_or_credentials(self):
        seen = set()
        for lane in CACHE.LANES:
            paths = CACHE.build_paths(lane)
            self.assertEqual(len(paths), len(CACHE.DERIVED_PARTS) + 2)
            self.assertFalse(seen.intersection(paths))
            seen.update(paths)
            private = {"hosted-iphone": ".build/xcbuild/ios-debug",
                       "hosted-mac": ".build/xcbuild/macos-debug"}.get(lane, f".build/ci/{lane}")
            for path in paths:
                self.assertTrue(path.startswith(f"{private}/"))
                for forbidden in ("Logs", "xcresult", "Keychain", "Provisioning", ".git", "swiftpm-cache"):
                    self.assertNotIn(forbidden, path)
            self.assertIn(f"{private}/SourcePackages", paths)
            self.assertIn(f"{private}/Build" if lane.startswith(("hosted-iphone", "hosted-mac"))
                          else f"{private}/DerivedData/Build", paths)
        with self.assertRaises(ValueError):
            CACHE.build_paths("../outside")

    def test_environment_is_workspace_local_and_hosted_uses_the_same_private_root(self):
        for lane in CACHE.LANES:
            env = CACHE.environment(self.root, lane)
            for value in env.values():
                self.assertTrue(Path(value).is_relative_to(self.root))
            self.assertEqual(env["PLOZZ_DERIVED_DATA"], env["PLOZZ_FOCUS_DERIVED_DATA"])
            self.assertEqual(env["PLOZZ_CLONED_SOURCE_PACKAGES"], env["PLOZZ_FOCUS_PACKAGES"])
            self.assertNotEqual(env["PLOZZ_CLONED_SOURCE_PACKAGES"], env["PLOZZ_PACKAGE_CACHE_PATH"])

    def test_configure_cli_creates_only_workspace_storage(self):
        result = subprocess.run(
            ["python3", str(ROOT / "tools/ci-cache.py"), "configure", "hosted-focus"],
            cwd=self.root,
            env=dict(os.environ, GITHUB_ACTIONS="true", GITHUB_WORKSPACE=str(self.root)),
            text=True,
            capture_output=True,
            check=True,
        )
        emitted = dict(line.split("=", 1) for line in result.stdout.splitlines())
        self.assertEqual(emitted, CACHE.environment(self.root.resolve(), "hosted-focus"))
        for value in emitted.values():
            self.assertTrue(Path(value).is_dir())

    def test_configure_rejects_storage_symlinks_escaping_the_workspace(self):
        sibling = self.root.parent / f"{self.root.name}-outside"
        sibling.mkdir()
        self.addCleanup(sibling.rmdir)
        (self.root / ".build").symlink_to(sibling, target_is_directory=True)
        result = subprocess.run(
            ["python3", str(ROOT / "tools/ci-cache.py"), "configure", "app-build"],
            cwd=self.root,
            env=dict(os.environ, GITHUB_ACTIONS="true", GITHUB_WORKSPACE=str(self.root)),
            text=True,
            capture_output=True,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(list(sibling.iterdir()), [])
        self.assertIn("escapes the workspace", result.stderr)

    def test_key_cli_reads_toolchain_metadata_without_building_and_emits_cache_paths(self):
        values = {
            ("xcodebuild", "-version"): self.toolchain["xcode"],
            ("uname", "-m"): self.toolchain["host-arch"],
            ("sw_vers", "-buildVersion"): self.toolchain["os-build"],
            ("xcodegen", "--version"): self.toolchain["xcodegen"],
            ("git", "rev-parse", "HEAD"): self.revision,
        }
        for sdk in ("appletvsimulator", "iphonesimulator", "macosx"):
            for field in ("version", "build-version", "path"):
                values[("xcrun", "--sdk", sdk, f"--show-sdk-{field}")] = self.toolchain[f"{sdk}-{field}"]
        output = StringIO()
        with (
            patch.object(CACHE, "command", side_effect=lambda *args: values[args]) as command,
            patch.object(Path, "cwd", return_value=self.root),
            patch("sys.argv", ["ci-cache.py", "keys", "hosted-focus"]),
            patch.dict(os.environ, GITHUB_ACTIONS="true", GITHUB_WORKSPACE=str(self.root),
                       DEVELOPER_DIR=self.toolchain["developer"]),
            redirect_stdout(output),
        ):
            CACHE.main()
        self.assertEqual(command.call_count, len(values))
        keys, paths = output.getvalue().split("build-paths<<PLOZZ_CI_PATHS\n")
        emitted = dict(line.split("=", 1) for line in keys.splitlines())
        toolchain = dict(self.toolchain, workspace=str(self.root.resolve()))
        self.assertEqual(emitted, self.keys(lane="hosted-focus", toolchain=toolchain))
        self.assertEqual(paths.splitlines(), CACHE.build_paths("hosted-focus") + ["PLOZZ_CI_PATHS"])
        self.assertTrue(all(len(value) < 512 for value in emitted.values()))

    def test_toolchain_sdk_arch_os_workspace_and_generator_changes_invalidate_every_cache(self):
        before = self.keys()
        for field in self.toolchain:
            with self.subTest(field=field):
                changed = dict(self.toolchain)
                changed[field] += "-changed"
                after = self.keys(toolchain=changed)
                self.assertNotEqual(before["package-key"], after["package-key"])
                self.assertNotEqual(before["build-prefix"], after["build-prefix"])

    def test_only_same_lane_configuration_can_be_a_compiled_fallback(self):
        before = self.keys()
        for lane in ("package-tests", "hosted-focus", "hosted-iphone", "hosted-mac"):
            after = self.keys(lane=lane)
            self.assertNotEqual(before["build-prefix"], after["build-prefix"])
            self.assertEqual(before["package-key"], after["package-key"])
        after = self.keys(revision="b" * 40)
        self.assertEqual(before["build-prefix"], after["build-prefix"])
        self.assertEqual(before["package-key"], after["package-key"])
        self.assertNotEqual(before["build-key"], after["build-key"])
        self.assertTrue(before["build-key"].startswith(before["build-prefix"]))
        with self.assertRaises(ValueError):
            self.keys(revision="main")

    def test_manifest_and_lock_changes_invalidate_both_cache_types(self):
        before = self.keys()
        for name in ("Package.swift", "Package.resolved"):
            with self.subTest(name=name):
                path = self.root / name
                original = path.read_text()
                path.write_text(original + "\n")
                after = self.keys()
                self.assertNotEqual(before["package-key"], after["package-key"])
                self.assertNotEqual(before["build-prefix"], after["build-prefix"])
                path.write_text(original)

    def test_generated_project_schemes_and_runner_settings_invalidate_compilation(self):
        before = self.keys()
        names = (
            "project.yml", "tools/generate-project.sh", ".github/workflows/ci.yml",
            "tools/ci-hosted.py", "tools/xcbuild.sh", ".github/actions/ci-prepare/mac-tests.xcconfig",
            "tools/run-tests.sh", "tools/run-focus-tests.sh", "tools/lib/swift-package-storage.sh", "tools/lib/local-build.sh",
            "Plozz.xcodeproj/project.pbxproj", "Plozz.xcodeproj/Plozz.xcscheme",
        )
        for name in names:
            with self.subTest(name=name):
                path = self.root / name
                original = path.read_text()
                path.write_text(original + "\nchanged\n")
                after = self.keys()
                self.assertEqual(before["package-key"], after["package-key"])
                self.assertNotEqual(before["build-prefix"], after["build-prefix"])
                path.write_text(original)

    def test_only_volatile_version_values_are_normalized_not_build_settings(self):
        before = self.keys()
        path = self.root / "Plozz.xcodeproj/project.pbxproj"
        path.write_text(
            "CURRENT_PROJECT_VERSION = 124;\nMARKETING_VERSION = 2026.9.17;\nPRODUCT_NAME = Plozz;\n"
        )
        self.assertEqual(before, self.keys())
        path.write_text(path.read_text().replace("PRODUCT_NAME = Plozz", "PRODUCT_NAME = Other"))
        self.assertNotEqual(before["build-prefix"], self.keys()["build-prefix"])

    def test_bad_missing_or_empty_lock_fails_instead_of_using_a_broad_fallback(self):
        lock = self.root / "Package.resolved"
        for data in ("invalid", '{"pins": []}'):
            lock.write_text(data)
            with self.assertRaises(ValueError):
                self.keys()
        lock.unlink()
        with self.assertRaises(FileNotFoundError):
            self.keys()

    def test_local_secret_configuration_is_never_accepted_for_cache_publication(self):
        config = self.root / "Config"
        config.mkdir()
        (config / "Secrets.local.xcconfig").write_text("fixture only")
        with self.assertRaisesRegex(ValueError, "local secrets"):
            self.keys()

    def outside_directory(self):
        fixture = tempfile.TemporaryDirectory(
            dir=ROOT / ".build/ci-pipeline-tests", prefix="outside key fixture "
        )
        self.addCleanup(fixture.cleanup)
        return Path(fixture.name)

    def test_all_key_text_reads_use_no_follow_descriptors(self):
        with patch.object(Path, "read_text", side_effect=AssertionError("Unsafe path-based read")):
            self.keys()

    def test_explicit_key_inputs_cannot_be_symlinked_outside_the_workspace(self):
        outside = self.outside_directory()
        for name in (*CACHE.CONFIG_INPUTS, "Plozz.xcodeproj/project.pbxproj"):
            with self.subTest(name=name):
                path = self.root / name
                target = outside / name.replace("/", "-")
                path.rename(target)
                path.symlink_to(target)
                try:
                    with self.assertRaises(OSError):
                        self.keys()
                finally:
                    path.unlink()
                    target.rename(path)

    def test_config_file_symlink_is_rejected_without_reading_its_target(self):
        config = self.root / "Config"
        config.mkdir()
        target = self.outside_directory() / "Settings.xcconfig"
        target.write_text("outside fixture")
        (config / "Settings.xcconfig").symlink_to(target)
        with self.assertRaisesRegex(ValueError, "Symlinked cache-key input"):
            self.keys()

    def test_config_directory_symlinks_are_not_traversed(self):
        outside = self.outside_directory()
        (outside / "Settings.xcconfig").write_text("outside fixture")
        config = self.root / "Config"
        config.symlink_to(outside, target_is_directory=True)
        with self.assertRaises(OSError):
            self.keys()
        config.unlink()
        config.mkdir()
        (config / "Nested").symlink_to(outside, target_is_directory=True)
        with self.assertRaisesRegex(ValueError, "Symlinked cache-key input"):
            self.keys()

    def test_generated_project_root_symlink_is_not_traversed(self):
        project = self.root / "Plozz.xcodeproj"
        outside = self.outside_directory() / "Plozz.xcodeproj"
        project.rename(outside)
        project.symlink_to(outside, target_is_directory=True)
        with self.assertRaises(OSError):
            self.keys()

    def test_generated_scheme_and_workspace_symlinks_are_not_read(self):
        project = self.root / "Plozz.xcodeproj"
        outside = self.outside_directory()
        for name in ("Plozz.xcscheme", "contents.xcworkspacedata"):
            with self.subTest(name=name):
                path = project / name
                if path.exists():
                    path.unlink()
                target = outside / name
                target.write_text("outside fixture")
                path.symlink_to(target)
                with self.assertRaisesRegex(ValueError, "Symlinked cache-key input"):
                    self.keys()
                path.unlink()
        (project / "xcshareddata").symlink_to(outside, target_is_directory=True)
        with self.assertRaisesRegex(ValueError, "Symlinked cache-key input"):
            self.keys()

    def test_hard_linked_metadata_is_not_read(self):
        config = self.root / "Config"
        config.mkdir()
        outside = self.outside_directory() / "Settings.xcconfig"
        outside.write_text("outside fixture")
        os.link(outside, config / "Settings.xcconfig")
        with self.assertRaisesRegex(ValueError, "single-link regular"):
            self.keys()


class SourceTimestampTests(unittest.TestCase):
    def setUp(self):
        scratch = ROOT / ".build/ci-pipeline-tests"
        scratch.mkdir(parents=True, exist_ok=True)
        fixture = tempfile.TemporaryDirectory(dir=scratch, prefix="source timestamps ")
        outside = tempfile.TemporaryDirectory(dir=scratch, prefix="outside fixture ")
        self.addCleanup(fixture.cleanup)
        self.addCleanup(outside.cleanup)
        self.root = Path(fixture.name)
        self.outside = Path(outside.name)
        self.old_time = 1_700_000_000_123_456_789
        self.new_time = self.old_time + 600_000_000_000
        self.tracked = {"Sources/Feature.swift", "Tests/FeatureTests.swift", "Package.swift"}
        for name in self.tracked:
            self.make_file(self.root / name)
        for lane in CACHE.LANES:
            (self.root / CACHE.lane_root(lane)).mkdir(parents=True)
        mock = patch.object(CACHE, "tracked_inputs", side_effect=lambda root: self.tracked.copy())
        mock.start()
        self.addCleanup(mock.stop)
        self.source = self.root / "Sources/Feature.swift"
        self.manifest = self.root / CACHE.timestamp_manifest("app-build")

    def make_file(self, path):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("let value = 1\n")
        path.chmod(0o644)
        os.utime(path, ns=(self.old_time, self.old_time))
        return path

    def record(self, lane="app-build"):
        return CACHE.record_source_timestamps(self.root, lane)

    def restore(self, lane="app-build"):
        return CACHE.restore_source_timestamps(self.root, lane)

    def freshen(self):
        for name in self.tracked:
            path = self.root / name
            os.utime(path, ns=(self.new_time, self.new_time))

    def test_unchanged_tracked_contents_restore_exact_nanosecond_timestamps(self):
        self.assertEqual(self.record(), 3)
        self.freshen()
        before = {name: (self.root / name).read_bytes() for name in self.tracked}
        self.assertEqual(self.restore(), 3)
        for name in self.tracked:
            path = self.root / name
            self.assertEqual(path.stat().st_mtime_ns, self.old_time)
            self.assertEqual(path.read_bytes(), before[name])

    def test_same_size_changed_source_keeps_its_fresh_timestamp(self):
        self.record()
        self.source.write_text("let value = 2\n")
        self.freshen()
        self.assertEqual(self.restore(), 2)
        self.assertEqual(self.source.stat().st_mtime_ns, self.new_time)
        self.assertEqual(self.source.read_text(), "let value = 2\n")

    def test_changed_mode_is_not_mistaken_for_an_unchanged_input(self):
        self.record()
        self.source.chmod(0o755)
        self.freshen()
        self.assertEqual(self.restore(), 2)
        self.assertEqual(self.source.stat().st_mtime_ns, self.new_time)
        self.assertEqual(self.source.stat().st_mode & 0o777, 0o755)

    def test_deleted_and_new_files_do_not_reuse_an_old_timestamp(self):
        self.record()
        self.source.unlink()
        new = self.make_file(self.root / "Sources/New.swift")
        self.tracked.add("Sources/New.swift")
        os.utime(new, ns=(self.new_time, self.new_time))
        self.assertEqual(self.restore(), 2)
        self.assertFalse(self.source.exists())
        self.assertEqual(new.stat().st_mtime_ns, self.new_time)

    def test_untracked_and_out_of_scope_files_are_never_candidates(self):
        untracked = self.make_file(self.root / "Sources/Untracked.swift")
        documentation = self.make_file(self.root / "docs/example.md")
        self.tracked.add("docs/example.md")
        self.assertEqual(self.record(), 3)
        snapshot = json.loads(self.manifest.read_text())
        saved = snapshot["files"]["Sources/Feature.swift"]
        snapshot["files"]["Sources/Untracked.swift"] = saved
        snapshot["files"]["docs/example.md"] = saved
        self.manifest.write_text(json.dumps(snapshot))
        for path in (untracked, documentation):
            os.utime(path, ns=(self.new_time, self.new_time))
        self.assertEqual(self.restore(), 3)
        for path in (untracked, documentation):
            self.assertEqual(path.stat().st_mtime_ns, self.new_time)

    def test_symlinked_file_cannot_restore_or_record_outside_content(self):
        self.record()
        outside = self.make_file(self.outside / "Feature.swift")
        os.utime(outside, ns=(self.new_time, self.new_time))
        self.source.unlink()
        self.source.symlink_to(outside)
        self.assertEqual(self.restore(), 2)
        self.assertEqual(outside.stat().st_mtime_ns, self.new_time)
        self.assertEqual(self.record(), 2)
        self.assertNotIn("Sources/Feature.swift", json.loads(self.manifest.read_text())["files"])

    def test_symlinked_parent_cannot_escape_through_a_regular_leaf_file(self):
        self.record()
        outside = self.make_file(self.outside / "Feature.swift")
        os.utime(outside, ns=(self.new_time, self.new_time))
        self.source.unlink()
        self.source.parent.rmdir()
        self.source.parent.symlink_to(self.outside, target_is_directory=True)
        self.assertEqual(self.restore(), 2)
        self.assertEqual(outside.stat().st_mtime_ns, self.new_time)
        self.assertEqual(self.record(), 2)

    def test_hard_links_are_not_timestamp_candidates(self):
        self.record()
        outside = self.make_file(self.outside / "Feature.swift")
        os.utime(outside, ns=(self.new_time, self.new_time))
        self.source.unlink()
        os.link(outside, self.source)
        self.assertEqual(self.restore(), 2)
        self.assertEqual(outside.stat().st_mtime_ns, self.new_time)
        self.assertEqual(self.record(), 2)

    def test_manifest_symlink_is_neither_followed_nor_truncated(self):
        self.record()
        original = self.manifest.read_text()
        outside = self.outside / "snapshot.json"
        outside.write_text(original)
        self.manifest.unlink()
        self.manifest.symlink_to(outside)
        self.assertEqual(self.restore(), 0)
        with self.assertRaises(OSError):
            self.record()
        self.assertEqual(outside.read_text(), original)

    def test_manifest_hard_link_is_not_truncated(self):
        self.record()
        original = self.manifest.read_text()
        outside = self.outside / "snapshot.json"
        os.link(self.manifest, outside)
        self.assertEqual(self.restore(), 0)
        with self.assertRaises(ValueError):
            self.record()
        self.assertEqual(outside.read_text(), original)

    def test_absolute_and_traversal_paths_are_rejected_even_if_listed_as_tracked(self):
        self.record()
        outside = self.make_file(self.outside / "Feature.swift")
        os.utime(outside, ns=(self.new_time, self.new_time))
        snapshot = json.loads(self.manifest.read_text())
        bad_names = (
            str(outside),
            "../" + self.outside.name + "/Feature.swift",
            "Sources/../../" + self.outside.name + "/Feature.swift",
            "Sources//Feature.swift",
            "Sources/./Feature.swift",
        )
        for name in bad_names:
            self.tracked.add(name)
            snapshot["files"][name] = snapshot["files"]["Sources/Feature.swift"]
        self.manifest.write_text(json.dumps(snapshot))
        self.assertEqual(self.restore(), 3)
        self.assertEqual(outside.stat().st_mtime_ns, self.new_time)

    def test_missing_corrupt_and_unsupported_snapshots_leave_sources_fresh(self):
        self.freshen()
        self.assertEqual(self.restore(), 0)
        for snapshot in ("{", "null", '{"version":2,"files":{}}', '{"version":1,"files":[]}'):
            self.manifest.write_text(snapshot)
            self.assertEqual(self.restore(), 0)
            for name in self.tracked:
                self.assertEqual((self.root / name).stat().st_mtime_ns, self.new_time)

    def test_invalid_future_and_boolean_timestamps_are_not_applied(self):
        self.record()
        original = json.loads(self.manifest.read_text())
        for value in (-1, True, "123", time.time_ns() + 1_000_000_000_000):
            self.freshen()
            original["files"]["Sources/Feature.swift"]["mtime_ns"] = value
            self.manifest.write_text(json.dumps(original))
            self.assertEqual(self.restore(), 2)
            self.assertEqual(self.source.stat().st_mtime_ns, self.new_time)

    def test_content_changes_while_hashing_are_not_restored(self):
        self.record()
        self.freshen()
        original_read = os.read
        changed = False

        def change_while_reading(descriptor, size):
            nonlocal changed
            contents = original_read(descriptor, size)
            if not changed and contents:
                changed = True
                self.source.write_text("let value = 2\n")
                os.utime(self.source, ns=(self.new_time, self.new_time))
            return contents

        # Limit the run to the source under inspection, not the other fixtures.
        self.tracked = {"Sources/Feature.swift"}
        with patch.object(CACHE.os, "read", side_effect=change_while_reading):
            self.assertEqual(self.restore(), 0)
        self.assertEqual(self.source.stat().st_mtime_ns, self.new_time)

    def test_lane_snapshots_are_not_used_by_siblings(self):
        self.record("app-build")
        self.freshen()
        self.assertEqual(self.restore("hosted-focus"), 0)
        self.assertEqual(self.restore("package-tests"), 0)
        self.assertEqual(self.source.stat().st_mtime_ns, self.new_time)
        self.assertEqual(self.restore("app-build"), 3)


if __name__ == "__main__":
    unittest.main()
