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


if __name__ == "__main__":
    unittest.main()
