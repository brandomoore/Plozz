import importlib.util
from pathlib import Path
import unittest

SPEC = importlib.util.spec_from_file_location(
    "run_test_bundles", Path(__file__).resolve().parents[1] / "run-test-bundles.py")
RUNNER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(RUNNER)

PASSING = """Test Case '-[A.B testOne]' started.
Test Case '-[A.B testOne]' passed (0.1 seconds).
Executed 1 test, with 0 failures (0 unexpected) in 0.1 (0.1) seconds
"""


class EvaluateTests(unittest.TestCase):
    def test_counts_both_frameworks(self):
        log = PASSING + "✔ Test run with 7 tests in 1 suite passed after 1.7 seconds.\n"
        result = RUNNER.evaluate(log, 0)
        self.assertTrue(result["passed"])
        self.assertEqual(result["tests"], 8)

    def test_never_passes_without_complete_evidence(self):
        cases = {
            "empty": ("", 0),
            "nothing executed": ("Executed 0 tests, with 0 failures (0 unexpected)\n", 0),
            "everything skipped": ("Executed 2 tests, with 2 tests skipped and 0 failures (0 unexpected)\n", 0),
            "crash after passing": (PASSING, 11),
            "hang after passing": (PASSING, None),
            "assertion": ("Test Case '-[A.B testOne]' failed (0.1 seconds).\n"
                          "Executed 1 test, with 1 failure (0 unexpected)\n", 0),
            "swift testing": (PASSING + "✘ Test run with 3 tests in 1 suite failed after 0.1 seconds with 1 issue.\n", 0),
        }
        for name, (log, code) in cases.items():
            with self.subTest(name):
                self.assertFalse(RUNNER.evaluate(log, code)["passed"])

    def test_an_entirely_skipped_bundle_is_neither_a_pass_nor_a_failure(self):
        result = RUNNER.evaluate("Executed 2 tests, with 2 tests skipped and 0 failures (0 unexpected)\n", 0)
        self.assertTrue(result["all_skipped"])
        self.assertFalse(result["passed"])
        self.assertFalse(RUNNER.evaluate(PASSING, 0)["all_skipped"])

    def test_names_the_test_that_was_running(self):
        log = PASSING + "Test Case '-[A.B testTwo]' started.\n"
        self.assertIn("A.B testTwo", RUNNER.evaluate(log, None)["reason"])

    def test_parallel_bundle_execution_preserves_suite_order_and_runs_concurrently(self):
        import json
        import tempfile
        import threading
        import time
        from unittest.mock import patch

        with tempfile.TemporaryDirectory() as tmp:
            products = Path(tmp) / "Products"
            results_dir = Path(tmp) / "Results"
            suites = ["AlphaTests", "BetaTests", "GammaTests"]
            for s in suites:
                (products / f"{s}.xctest").mkdir(parents=True)

            active = 0
            peak = 0
            guard = threading.Lock()

            def fake_run_bundle(bundle, simulator, developer, log_path, silence, platform="tvos"):
                nonlocal active, peak
                with guard:
                    active += 1
                    peak = max(peak, active)
                time.sleep(0.15)
                log_path.write_text(PASSING, encoding="utf-8")
                with guard:
                    active -= 1
                return 0

            with patch.object(RUNNER, "run_bundle", side_effect=fake_run_bundle), \
                 patch.object(RUNNER.subprocess, "run") as mock_sdk, \
                 patch.object(RUNNER.sys, "argv", [
                     "run-test-bundles.py", "--products", str(products),
                     "--simulator", "SIM-UUID", "--results", str(results_dir),
                     "--jobs", "3", *suites,
                 ]):
                mock_sdk.return_value.stdout = "/Applications/Xcode.app/Contents/Developer/Platforms/AppleTVSimulator.platform"
                rc = RUNNER.main()

            self.assertEqual(rc, 0)
            self.assertGreaterEqual(peak, 2)
            written = json.loads((results_dir / "results.json").read_text(encoding="utf-8"))
            self.assertEqual(list(written.keys()), suites)
            self.assertTrue(all(written[s]["passed"] for s in suites))

    def test_macos_platform_runs_without_simulator_or_tvos_sdk(self):
        import json
        import tempfile
        from unittest.mock import patch

        with tempfile.TemporaryDirectory() as tmp:
            products = Path(tmp) / "Debug"
            results_dir = Path(tmp) / "Results"
            (products / "TraktServiceTests.xctest").mkdir(parents=True)
            seen = []

            def fake_run_bundle(bundle, simulator, developer, log_path, silence, platform="tvos"):
                seen.append((platform, simulator, developer))
                log_path.write_text(PASSING, encoding="utf-8")
                return 0

            with patch.object(RUNNER, "run_bundle", side_effect=fake_run_bundle), \
                 patch.object(RUNNER.subprocess, "run") as mock_sdk, \
                 patch.object(RUNNER.sys, "argv", [
                     "run-test-bundles.py", "--platform", "macos",
                     "--products", str(products), "--results", str(results_dir),
                     "TraktServiceTests",
                 ]):
                rc = RUNNER.main()

            self.assertEqual(rc, 0)
            mock_sdk.assert_not_called()
            self.assertEqual(seen, [("macos", None, None)])
            written = json.loads((results_dir / "results.json").read_text(encoding="utf-8"))
            self.assertTrue(written["TraktServiceTests"]["passed"])

    def test_resolve_test_targets_maps_class_names_and_selectors_to_owning_targets(self):
        import tempfile

        with tempfile.TemporaryDirectory() as tmp:
            tests_root = Path(tmp)
            (tests_root / "ProviderPlexTests").mkdir()
            (tests_root / "ProviderPlexTests/PlexVersionsRefreshTests.swift").write_text(
                "final class PlexVersionsRefreshTests: XCTestCase {}\n", encoding="utf-8"
            )
            (tests_root / "ProviderJellyfinTests").mkdir()
            (tests_root / "ProviderJellyfinTests/JellyfinVersionsWatchlistRefreshTests.swift").write_text(
                "@Suite struct JellyfinVersionsWatchlistRefreshTests {}\n", encoding="utf-8"
            )
            known = ["CoreModelsTests", "ProviderPlexTests", "ProviderJellyfinTests"]
            resolved, notes = RUNNER.resolve_test_targets(
                [
                    "PlexVersionsRefreshTests",
                    "JellyfinVersionsWatchlistRefreshTests",
                    "ProviderPlexTests/PlexVersionsRefreshTests/testFoo",
                    "CoreModelsTests",
                ],
                known,
                tests_root,
            )
            self.assertEqual(resolved, ["ProviderPlexTests", "ProviderJellyfinTests", "CoreModelsTests"])
            self.assertEqual(len(notes), 3)


if __name__ == "__main__":
    unittest.main()
