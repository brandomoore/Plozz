import json
from pathlib import Path
import runpy
import tempfile
import unittest


probe = runpy.run_path(str(Path(__file__).parents[1] / "scan-navigation.py"))


class ScanNavigationTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.trace = Path(folder.name) / "trace"

    def test_boundary_requires_continuous_load_and_complete_round_trips(self):
        rows = [dict(expanded=i % 2, firstFrameMS=i, focusedMS=4, layoutMS=2, focusMS=1) for i in range(10)]

        def measure(counts):
            loads = "".join(f"load {t} {n}\n" for t, n in enumerate(counts))
            self.trace.write_text(f"boundary 0 ready\n{loads}boundary 5 {json.dumps(rows)}\n")
            return probe["summarize"](self.trace, True)

        result = measure(range(6))
        self.assertEqual(result["listingsPerSecond"], 1)
        self.assertEqual(result["firstFrameMS"], {"p50": 4, "p95": 9, "p99": 9})
        with self.assertRaisesRegex(ValueError, "stalled"):
            measure([0, 1, 1, 1, 1, 2])
        rows.pop()
        with self.assertRaisesRegex(ValueError, "round trips"):
            measure(range(6))

    def test_remote_rejects_missing_or_wrong_focus(self):
        events = dict(input=[], focus=[], callback=[])
        for index, name in enumerate(probe["ROUTE"] * 5):
            key = ["up", "down", "left", "right"].index(name)
            events["input"].append((index, index, key))
            events["focus"].append((index + .01, index, 1 << key))
            events["callback"].append((index + .02, index))
        self.assertEqual(len(probe["remote"](events)[2]["eventFocus"]), 60)
        events["focus"][0] = (.01, 0, 1)
        with self.assertRaisesRegex(ValueError, "unmatched"):
            probe["remote"](events)
        events["focus"].pop()
        with self.assertRaisesRegex(ValueError, "Incomplete"):
            probe["remote"](events)
