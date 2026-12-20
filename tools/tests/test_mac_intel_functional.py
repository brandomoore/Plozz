import runpy
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
import unittest


runner = runpy.run_path(str(Path(__file__).with_name("mac_intel_functional.py")))


class IntelEvidenceTests(unittest.TestCase):
    def setUp(self):
        cases = runner["CASES"]
        self.summary = dict(result="Passed", totalTestCount=len(cases), passedTests=len(cases),
                            skippedTests=0, failedTests=0, expectedFailures=0, testFailures=[])
        self.nodes = [dict(nodeType="Test Case", nodeIdentifier=case + "()", result="Passed") for case in cases]
        self.tree = dict(devices=[dict(architecture="x86_64", platform="macOS")],
                         testNodes=[dict(nodeType="Unit test bundle", children=self.nodes)])

    def verify(self):
        with redirect_stdout(StringIO()):
            runner["verify"](self.summary, self.tree)

    def test_wrong_architecture_is_not_intel_coverage(self):
        self.verify()
        self.tree["devices"][0]["architecture"] = "arm64"
        with self.assertRaises(ValueError):
            self.verify()

    def test_stalled_spaces_never_share_a_host_or_change_coverage(self):
        groups = runner["test_groups"](True)
        self.assertCountEqual([name for group in groups for name in group], runner["CASES"])
        for group in groups:
            if any("WindowKeyboard" in name or "MutedNowPlaying" in name for name in group):
                self.assertEqual(len(group), 1)
        self.assertEqual(runner["test_groups"](False), (runner["CASES"],))

    def test_summary_alone_cannot_hide_skips_or_repeated_tests(self):
        self.nodes[0]["children"] = [dict(nodeType="Repetition", result="Passed") for _ in range(2)]
        with self.assertRaises(ValueError):
            self.verify()
        del self.nodes[0]["children"]
        self.nodes[-1]["result"] = "Skipped"
        with self.assertRaises(ValueError):
            self.verify()
        self.nodes[-1] = self.nodes[0]
        with self.assertRaises(ValueError):
            self.verify()
