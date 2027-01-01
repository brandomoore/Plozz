#!/usr/bin/env python3
"""Regression coverage for canonical SwiftPM lock and writer-local storage."""

from __future__ import annotations

from contextlib import contextmanager
import json
import os
import plistlib
import re
import select
import shutil
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
REQUIRED_FLAGS = (
    "-clonedSourcePackagesDirPath",
    "-packageCachePath",
    "-onlyUsePackageVersionsFromResolvedFile",
    "-skipPackageUpdates",
)


class PackageStorageTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        (ROOT / ".build").mkdir(exist_ok=True)

    def source(self, path: str) -> str:
        return (ROOT / path).read_text(encoding="utf-8")

    def test_shell_helper_emits_locked_writer_local_arguments(self) -> None:
        with tempfile.TemporaryDirectory(prefix="plozz-package-storage-", dir=ROOT / ".build") as temp:
            home = Path(temp) / "home"
            writer = Path(temp) / "writer"
            cache = Path(temp) / "cache"
            env = dict(os.environ, HOME=str(home), PLOZZ_PACKAGE_CACHE_PATH=str(cache))
            script = (
                "source tools/lib/swift-package-storage.sh; "
                f"configure_plozz_package_resolution {str(writer)!r}; "
                "printf '%s\\n' \"${PACKAGE_RESOLUTION_ARGS[@]}\""
            )
            result = subprocess.run(
                ["/bin/bash", "-c", script],
                cwd=ROOT,
                env=env,
                text=True,
                capture_output=True,
                check=True,
            )
            self.assertEqual(
                result.stdout.splitlines(),
                [
                    "-clonedSourcePackagesDirPath",
                    str(writer),
                    "-packageCachePath",
                    str(cache),
                    "-onlyUsePackageVersionsFromResolvedFile",
                    "-skipPackageUpdates",
                ],
            )

    def test_checkout_missing_a_pinned_commit_is_allowed_to_update(self) -> None:
        with tempfile.TemporaryDirectory(prefix="plozz-package-storage-", dir=ROOT / ".build") as temp:
            writer, cache = Path(temp) / "writer", Path(temp) / "cache"
            repository = writer / "repositories/Engine-1234"
            repository.mkdir(parents=True)

            def git(*arguments: str) -> str:
                return subprocess.run(
                    ["git", "-C", str(repository), "-c", "user.name=t", "-c", "user.email=t@example.com", *arguments],
                    text=True, capture_output=True, check=True,
                ).stdout.strip()

            git("init", "-q")
            git("commit", "-q", "--allow-empty", "-m", "pinned")
            pinned = git("rev-parse", "HEAD")
            cases = [(pinned, True, writer), ("0" * 39 + "1", False, writer),
                     (pinned, True, Path(temp) / "new"), ("0" * 39 + "1", False, Path(temp) / "new")]
            for revision, expected, checkout in cases:
                if checkout != writer and not cache.exists():
                    shutil.copytree(writer, cache)
                resolved = Path(temp) / "Package.resolved"
                resolved.write_text(json.dumps({"pins": [
                    {"location": "https://example.com/o/Engine.git", "state": {"revision": revision}}
                ]}))
                arguments = subprocess.run(
                    ["/bin/bash", "-c", "source tools/lib/swift-package-storage.sh; "
                     f"configure_plozz_package_resolution {str(checkout)!r}; "
                     "printf '%s\\n' \"${PACKAGE_RESOLUTION_ARGS[@]}\""],
                    cwd=ROOT, env=dict(os.environ, PLOZZ_PACKAGE_RESOLVED=str(resolved),
                                       PLOZZ_PACKAGE_CACHE_PATH=str(cache)),
                    text=True, capture_output=True, check=True,
                ).stdout.split()
                self.assertEqual("-skipPackageUpdates" in arguments, expected)

    def test_generated_project_tracks_and_syncs_canonical_lock(self) -> None:
        source = self.source("tools/generate-project.sh")
        self.assertIn('shasum -a 256 project.yml Package.swift "$canonical_package_lock"', source)
        self.assertIn(
            'workspace_package_lock="${proj_dir}/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"',
            source,
        )
        self.assertIn('cmp -s "$canonical_package_lock" "$workspace_package_lock"', source)

    def test_shell_writers_use_locked_private_package_storage(self) -> None:
        writers = {
            "tools/run-tests.sh": ".build/test-derived-data",
            "tools/deploy-tv.sh": ".build/package-workspaces/deploy-tv",
            "tools/deploy-ios.sh": ".build/package-workspaces/deploy-ios",
            "tools/build-mac-preview.sh": ".build/package-workspaces/mac-preview",
            "tools/capture-shots.sh": ".build/package-workspaces/capture-shots-",
        }
        for path, private_root in writers.items():
            with self.subTest(path=path):
                source = self.source(path)
                self.assertIn("configure_plozz_package_resolution", source)
                self.assertIn(private_root, source)
                self.assertIn('"${PACKAGE_RESOLUTION_ARGS[@]}"', source)

    def test_python_ci_and_release_writers_are_locked_and_isolated(self) -> None:
        l10n = self.source("tools/l10n-sync.py")
        self.assertIn(".build/package-workspaces/l10n", l10n)
        self.assertIn("tools/generate-project.sh", l10n)
        self.assertIn("pass_fds=lease_fds", l10n)
        for flag in REQUIRED_FLAGS:
            self.assertIn(flag, l10n)

        workflow = self.source(".github/workflows/ci.yml")
        self.assertNotIn("${{ runner.temp }}", workflow)
        self.assertIn('configure_plozz_package_resolution "$PLOZZ_CLONED_SOURCE_PACKAGES"', workflow)

        fastfile = self.source("fastlane/Fastfile")
        self.assertIn(".build\", \"package-workspaces\", \"fastlane", fastfile)
        for option in (
            "cloned_source_packages_path:",
            "package_cache_path:",
            "disable_package_automatic_updates: true",
            "skip_package_repository_fetches: true",
            "skip_package_dependencies_resolution: false",
            "**swift_package_build_options(target)",
        ):
            self.assertIn(option, fastfile)
        self.assertNotIn("swift_package_xcargs", fastfile)
        for flag in REQUIRED_FLAGS:
            self.assertNotIn(flag, fastfile)

    def test_ci_package_storage_is_initialized_on_the_runner(self) -> None:
        workflow = self.source(".github/workflows/ci.yml")
        self.assertIn("uses: ./.github/actions/ci-prepare", workflow)
        action = self.source(".github/actions/ci-prepare/action.yml")
        step = re.search(
            r"    - name: Configure package storage\n(?:      .*\n)*?"
            r"      run: \|\n((?:        .*\n)+)",
            action,
        )
        self.assertIsNotNone(step)
        script = "\n".join(line[8:] for line in step.group(1).splitlines())
        with tempfile.TemporaryDirectory(prefix="plozz ci storage ", dir=ROOT / ".build") as temp:
            workspace = Path(temp)
            (workspace / "tools").mkdir()
            shutil.copyfile(ROOT / "tools/ci-cache.py", workspace / "tools/ci-cache.py")
            github_env = workspace / "github env"
            result = subprocess.run(
                ["/bin/bash", "-e", "-c", script],
                cwd=workspace,
                env=dict(
                    os.environ,
                    GITHUB_ACTIONS="true",
                    GITHUB_WORKSPACE=str(workspace),
                    GITHUB_ENV=str(github_env),
                    CI_LANE="app-build",
                ),
                text=True,
                capture_output=True,
                check=True,
            )
            self.assertEqual(result.stdout, "")
            values = dict(line.split("=", 1) for line in github_env.read_text().splitlines())
            self.assertEqual(
                values["PLOZZ_CLONED_SOURCE_PACKAGES"],
                str(workspace / ".build/ci/app-build/SourcePackages"),
            )
            self.assertTrue(Path(values["PLOZZ_CLONED_SOURCE_PACKAGES"]).is_dir())


class LocalBuildTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="plozz builds ")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.env = {
            k: v
            for k, v in os.environ.items()
            if not k.startswith(("APPLE_BUILD_", "PLOZZ_")) and k not in ("CI", "GITHUB_ACTIONS")
        }
        self.env["PATH"] = f"{self.root}:{self.env['PATH']}"
        self.env["PLOZZ_HOST_BUILD_SLOTS_DIR"] = str(self.root / ".host-build-slots")
        tools = self.root / "tools"
        (tools / "lib").mkdir(parents=True)
        for path in ("xcbuild.sh", "run-bounded.py", "xcresult-summary.py", "lib/local-build.sh", "lib/swift-package-storage.sh"):
            shutil.copy(ROOT / "tools" / path, tools / path)
        (tools / "lib/apple-build-lease.sh").write_text(
            "acquire_apple_build_shared_lease() { :; }\ninstall_apple_build_lease_traps() { :; }\n"
        )
        generate = tools / "generate-project.sh"
        generate.write_text("#!/bin/bash\nmkdir -p Plozz.xcodeproj\ntouch Plozz.xcodeproj/{project.pbxproj,.regenerated}\n")
        generate.chmod(0o700)
        build = self.root / "xcodebuild"
        build.write_text("""#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
print(json.dumps(sys.argv[1:]), flush=True)
if sys.argv[1] == "build-for-testing":
    products = Path(sys.argv[sys.argv.index("-derivedDataPath") + 1], "Build/Products")
    products.mkdir(parents=True, exist_ok=True)
    (products / (sys.argv[sys.argv.index("-scheme") + 1] + "_fixture.xctestrun")).touch()
if os.environ.get("HOLD"):
    sys.stdin.readline()
sys.exit(int(os.environ.get("EXIT_CODE", 0)))
""")
        build.chmod(0o700)
        summary = self.root / "xcrun"
        summary.write_text("""#!/usr/bin/env python3
import json
print(json.dumps(dict(result="Passed", totalTestCount=1, passedTests=1, failedTests=0,
                      skippedTests=0, expectedFailures=0, testFailures=[])))
""")
        summary.chmod(0o700)

    def build(self, *args, **env):
        return subprocess.run(["bash", "tools/xcbuild.sh", *args], cwd=self.root,
                              env={**self.env, **env}, text=True, capture_output=True, timeout=10)

    def test_stable_platform_paths_and_distinct_evidence(self):
        def run(*args, **env):
            result = self.build(*args, **env)
            self.assertEqual(result.returncode, 0, result.stderr)
            flags = json.loads(next(line for line in result.stdout.splitlines() if line.startswith("[")))
            for flag in REQUIRED_FLAGS:
                self.assertIn(flag, flags)
            return {key: flags[flags.index(key) + 1] for key in
                    ("-derivedDataPath", "-clonedSourcePackagesDirPath", "-resultBundlePath") if key in flags}

        app = run("ios")
        phone = run("ios", "-scheme", "PlozziOSPresentationTests", "test", PLOZZ_SIM_ID="phone")
        tablet = run("ios", "-scheme", "PlozziOSPresentationTests", "test",
                     "-only-testing:Suite/Class", PLOZZ_SIM_ID="tablet")
        tv, mac = run("tvos"), run("macos")
        for key in ("-derivedDataPath", "-clonedSourcePackagesDirPath"):
            self.assertEqual(app[key], phone[key])
            self.assertEqual(phone[key], tablet[key])
            self.assertEqual(len({tv[key], mac[key], app[key]}), 3)
            self.assertTrue(Path(app[key]).is_relative_to(self.root / ".build"))
        self.assertNotEqual(phone["-resultBundlePath"], tablet["-resultBundlePath"])
        self.assertNotEqual(self.build("ios", "test").returncode, 0)
        self.assertNotEqual(self.build("macos", "clean").returncode, 0)

    def test_tests_launch_with_the_newest_release_when_the_active_xcode_is_a_beta(self):
        def install(name, version):
            contents = self.root / f"Applications/{name}.app/Contents"
            (contents / "Developer").mkdir(parents=True)
            (contents / "Info.plist").write_bytes(plistlib.dumps({"CFBundleShortVersionString": version}))
            return str(contents / "Developer")

        beta, newest = install("Xcode-beta", "27.0"), install("Xcode-27.10", "27.10")
        older = install("Xcode-27.9", "27.9")
        install("Xcode-28-Beta", "28.0")
        env = {k: v for k, v in self.env.items() if k != "DEVELOPER_DIR"}

        def chosen(active, **extra):
            select = self.root / "xcode-select"
            select.write_text(f"#!/bin/bash\necho '{active}'\n")
            select.chmod(0o700)
            return subprocess.run(
                ["bash", "-c", "source tools/lib/local-build.sh; plozz_test_developer_dir"], cwd=self.root,
                env={**env, "PLOZZ_APPLICATIONS": str(self.root / "Applications"), **extra},
                text=True, capture_output=True, check=True,
            ).stdout.strip()

        self.assertEqual(chosen(beta), newest)
        self.assertEqual(chosen(older), older, "A release the developer selected is respected")
        self.assertEqual(chosen(beta, DEVELOPER_DIR=older), older)

    def test_running_tests_does_not_hold_the_project(self):
        script = (
            "source tools/lib/local-build.sh; lock_plozz_build ios-debug read; "
            "attempt() { /usr/bin/python3 -c 'import fcntl; "
            "fcntl.flock(open(\".build/local-build-locks/project.lock\", \"a\"), fcntl.LOCK_EX | fcntl.LOCK_NB)' "
            "4>&- 2>/dev/null && echo free || echo held; }; "
            "attempt; release_plozz_project_lock; attempt"
        )
        result = subprocess.run(["bash", "-c", script], cwd=self.root, env=self.env,
                                text=True, capture_output=True, check=True)
        self.assertEqual(result.stdout.split(), ["held", "free"])

    def test_redirected_products_cannot_share_a_different_checkouts_build_database(self):
        parent = self.root / ".build/xcbuild"
        parent.mkdir(parents=True)
        (parent / "ios-debug").symlink_to(self.root)
        refused = self.build("ios")
        self.assertEqual(refused.returncode, 75, refused.stderr)
        self.assertNotIn("-derivedDataPath", refused.stdout)

    @contextmanager
    def queued_build(self, args, resource, exit_code=0):
        (self.root / "Plozz.xcodeproj").mkdir()
        (self.root / "Plozz.xcodeproj/project.pbxproj").touch()
        command = ["bash", "tools/xcbuild.sh"]
        options = dict(cwd=self.root, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        with subprocess.Popen([*command, "macos"], stdin=subprocess.PIPE,
                              env={**self.env, "HOLD": "1", "EXIT_CODE": str(exit_code)}, **options) as first:
            second = None
            try:
                self.assertTrue(select.select([first.stdout], [], [], 5)[0])
                self.assertIn("Incremental Debug", first.stdout.readline())
                second = subprocess.Popen([*command, *args], env=self.env, **options)
                self.assertTrue(select.select([second.stderr], [], [], 5)[0])
                self.assertIn(resource, second.stderr.readline())
                self.assertIsNone(second.poll())
                yield second
            finally:
                first.communicate(input="\n", timeout=5)
                if second is not None:
                    output, errors = second.communicate(timeout=5)
            self.assertEqual(first.returncode, exit_code)
            self.assertEqual(second.returncode, 0, errors)
            self.assertIn("-derivedDataPath", output)

    def test_writer_waits_but_other_platform_and_checkout_can_build(self):
        with self.queued_build(["macos"], "macos-debug", exit_code=65) as waiting:
            self.assertEqual(self.build("ios").returncode, 0)
            other = self.root / "another checkout"
            shutil.copytree(self.root / "tools", other / "tools")
            subprocess.run(["bash", "tools/xcbuild.sh", "macos"], cwd=other, env=self.env,
                           check=True, capture_output=True, timeout=5)
            self.assertIsNone(waiting.poll())

    def test_project_regeneration_waits_for_a_reader_on_another_platform(self):
        with self.queued_build(["ios", "--regen"], "Xcode project"):
            self.assertFalse((self.root / "Plozz.xcodeproj/.regenerated").exists())
        self.assertTrue((self.root / "Plozz.xcodeproj/.regenerated").exists())

    def test_changed_package_pin_refreshes_an_existing_project_once(self):
        workspace = self.root / "Plozz.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
        workspace.parent.mkdir(parents=True)
        (self.root / "Plozz.xcodeproj/project.pbxproj").touch()
        workspace.write_text("previous")
        (self.root / "Package.resolved").write_text("current")
        generator = self.root / "tools/generate-project.sh"
        generator.write_text(f'#!/bin/bash\necho generated >> builds\ncp Package.resolved "{workspace}"\n')
        for platform in ("ios", "tvos"):
            result = self.build(platform)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(workspace.read_text(), "current")
        self.assertEqual((self.root / "builds").read_text().splitlines(), ["generated"])

    def test_shared_compilation_and_module_caches_default_and_opt_out(self):
        home = self.root / "home"
        default_dd = home / "Library/Developer/Xcode/DerivedData"
        expected_cas = str(default_dd / "CompilationCache.noindex")
        expected_mod = str(default_dd / "ModuleCache.noindex")

        def run_flags(cwd=None, *args, **env):
            target_cwd = self.root if cwd is None else cwd
            result = subprocess.run(
                ["bash", "tools/xcbuild.sh", *args],
                cwd=target_cwd,
                env={**self.env, "HOME": str(home), **env},
                text=True,
                capture_output=True,
                timeout=10,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            return json.loads(next(line for line in result.stdout.splitlines() if line.startswith("[")))

        first = run_flags(None, "macos")
        self.assertIn("COMPILATION_CACHE_ENABLE_CACHING=YES", first)
        self.assertIn(f"COMPILATION_CACHE_CAS_PATH={expected_cas}", first)
        self.assertIn("COMPILATION_CACHE_LIMIT_SIZE=20480", first)
        self.assertIn(f"MODULE_CACHE_DIR={expected_mod}", first)
        self.assertIn("COMPILER_INDEX_STORE_ENABLE=NO", first)
        self.assertIn("DEBUG_INFORMATION_FORMAT=dwarf", first)
        self.assertEqual(first[first.index("-jobs") + 1], "10")

        other = self.root / "second-checkout"
        shutil.copytree(self.root / "tools", other / "tools")
        second = run_flags(other, "macos")
        self.assertNotEqual(
            first[first.index("-derivedDataPath") + 1],
            second[second.index("-derivedDataPath") + 1],
        )
        self.assertIn(f"COMPILATION_CACHE_CAS_PATH={expected_cas}", second)
        self.assertIn(f"MODULE_CACHE_DIR={expected_mod}", second)

        for env_override in ({"PLOZZ_SHARED_CACHE": "0"}, {"CI": "true"}, {"GITHUB_ACTIONS": "true"}):
            with self.subTest(env_override=env_override):
                disabled = run_flags(None, "macos", **env_override)
                self.assertFalse(
                    any(flag.startswith(("COMPILATION_CACHE_", "MODULE_CACHE_DIR=")) for flag in disabled),
                    disabled,
                )
                if env_override != {"PLOZZ_SHARED_CACHE": "0"}:
                    self.assertNotIn("-jobs", disabled)

        no_jobs = run_flags(None, "macos", PLOZZ_XCODE_JOBS="0")
        self.assertNotIn("-jobs", no_jobs)
        custom_jobs = run_flags(None, "macos", PLOZZ_XCODE_JOBS="4")
        self.assertEqual(custom_jobs[custom_jobs.index("-jobs") + 1], "4")

        custom_cas = self.root / "custom-cas"
        custom_mod = self.root / "custom-mod"
        custom = run_flags(
            None,
            "macos",
            PLOZZ_COMPILATION_CACHE_PATH=str(custom_cas),
            PLOZZ_MODULE_CACHE_PATH=str(custom_mod),
            PLOZZ_COMPILATION_CACHE_LIMIT_MB="8192",
        )
        self.assertIn(f"COMPILATION_CACHE_CAS_PATH={custom_cas}", custom)
        self.assertIn(f"MODULE_CACHE_DIR={custom_mod}", custom)
        self.assertIn("COMPILATION_CACHE_LIMIT_SIZE=8192", custom)

        symlink_cas = self.root / "symlink-cas"
        symlink_cas.symlink_to(self.root)
        refused = self.build("macos", HOME=str(home), PLOZZ_COMPILATION_CACHE_PATH=str(symlink_cas))
        self.assertEqual(refused.returncode, 75, refused.stderr)
        self.assertNotIn("COMPILATION_CACHE_ENABLE_CACHING=YES", refused.stdout)

    def test_host_build_slot_limits_concurrent_xcodebuild_invocations(self):
        (self.root / "Plozz.xcodeproj").mkdir()
        (self.root / "Plozz.xcodeproj/project.pbxproj").touch()
        slot_env = {**self.env, "PLOZZ_MAX_CONCURRENT_BUILDS": "1"}
        options = dict(cwd=self.root, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        with subprocess.Popen(
            ["bash", "tools/xcbuild.sh", "macos"],
            stdin=subprocess.PIPE,
            env={**slot_env, "HOLD": "1"},
            **options,
        ) as first:
            second = None
            try:
                self.assertTrue(select.select([first.stdout], [], [], 5)[0])
                self.assertIn("Incremental Debug", first.stdout.readline())
                self.assertTrue(select.select([first.stdout], [], [], 5)[0])
                self.assertIn("-derivedDataPath", first.stdout.readline())
                second = subprocess.Popen(
                    ["bash", "tools/xcbuild.sh", "ios"],
                    env=slot_env,
                    **options,
                )
                self.assertTrue(select.select([second.stderr], [], [], 5)[0])
                self.assertIn("Waiting for one of 1 host Xcode build slots...", second.stderr.readline())
                self.assertIsNone(second.poll())
            finally:
                first.communicate(input="\n", timeout=5)
                if second is not None:
                    output, errors = second.communicate(timeout=5)
            self.assertEqual(first.returncode, 0)
            self.assertEqual(second.returncode, 0, errors)
            self.assertIn("-derivedDataPath", output)

    def test_host_build_slot_scales_jobs_down_when_second_build_overlaps(self):
        (self.root / "Plozz.xcodeproj").mkdir()
        (self.root / "Plozz.xcodeproj/project.pbxproj").touch()
        slot_env = {**self.env, "PLOZZ_MAX_CONCURRENT_BUILDS": "2"}
        options = dict(cwd=self.root, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        with subprocess.Popen(
            ["bash", "tools/xcbuild.sh", "macos"],
            stdin=subprocess.PIPE,
            env={**slot_env, "HOLD": "1"},
            **options,
        ) as first:
            try:
                self.assertTrue(select.select([first.stdout], [], [], 5)[0])
                self.assertIn("Incremental Debug", first.stdout.readline())
                self.assertTrue(select.select([first.stdout], [], [], 5)[0])
                first_flags = json.loads(first.stdout.readline())
                self.assertEqual(first_flags[first_flags.index("-jobs") + 1], "10")

                second = self.build("ios", PLOZZ_MAX_CONCURRENT_BUILDS="2")
                self.assertEqual(second.returncode, 0, second.stderr)
                second_flags = json.loads(
                    next(line for line in second.stdout.splitlines() if line.startswith("["))
                )
                self.assertEqual(second_flags[second_flags.index("-jobs") + 1], "6")
            finally:
                first.communicate(input="\n", timeout=5)
            self.assertEqual(first.returncode, 0)


if __name__ == "__main__":
    unittest.main()
