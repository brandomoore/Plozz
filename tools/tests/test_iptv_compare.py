import contextlib
import io
import runpy
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch


SCRIPT = Path(__file__).resolve().parents[1] / "iptv-compare.py"
with patch.object(sys, "path", [str(SCRIPT.parent), *sys.path]):
    main = runpy.run_path(str(SCRIPT))["main"]


def tunes(channels=("lab-1", "lab-2")):
    profile = "public" if channels[0].startswith("public-") else "steady"
    header = f"IPTV_LAB profile={profile} pairs=3 seconds=12 preview=0 channels=20 days=2 source=abc device=tv\n"
    return header + "".join(
        f"LIVE_TUNE format={channel} pair={pair} rewind=true route=localHLS "
        f"select_ms=100 engine_ms=98 gap_ms=33 frames=356 preview=false motion_ms={motion} stalls=0 rebuffers=0\n"
        for pair, motion in enumerate((290, 400, 300)) for channel in channels
    ) + "** TEST EXECUTE SUCCEEDED **\n"


def guide(gap=16000, cpu=0.3):
    route = list(range(1, 13)) + list(reversed(range(12)))
    rows = ["GUIDE_TRAVEL setup destinations=28 mountedTabMarkers=29 rows=240\n",
            "GUIDE_TRAVEL source=iptv route=localHLS\n"]
    for rep, tail in enumerate((90000, gap - 20, gap - 10, gap, gap + 10, gap + 20)):
        gaps = [tail] * 19 + [90000]
        rows.append(f"GUIDE_TRAVEL rep={rep} elapsed=3 cpu={cpu} lookup=0.1 media=2.9 "
                    f"route={route} gapsUs={gaps}\n")
    return "".join(rows) + "GUIDE_TRAVEL PASS\n"


class IPTVCompareTests(unittest.TestCase):
    def run_cli(self, base=tunes(), candidate=tunes(), travel=guide()):
        with tempfile.TemporaryDirectory() as directory:
            paths = [Path(directory) / name for name in ("base", "candidate")]
            for path, contents, capture in zip(paths, (base, candidate), (guide(), travel)):
                path.write_text(contents.replace("** TEST", capture + "** TEST"), encoding="utf-8")
            output = io.StringIO()
            with contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
                code = main(list(map(str, paths)))
            return code, output.getvalue()

    def test_complete_runs_report_per_channel_tails_and_discard_warmup(self):
        for channels in (("lab-1", "lab-2"), ("public-1", "public-2", "public-3")):
            with self.subTest(channels=channels):
                code, output = self.run_cli(tunes(channels), tunes(channels))
                self.assertEqual(code, 0, output)
                self.assertEqual(output.count("motion_ms: 300.000/400.000"), len(channels))
                self.assertIn("p95_gap_ms: 16.000 -> 16.000", output)

    def test_same_partial_runs_cannot_pass(self):
        rows = tunes().splitlines(keepends=True)
        for log in ("".join(rows[1:]), "".join(rows[:-1]), "".join(rows[:-3] + rows[-1:]),
                    tunes().replace("lab-1", "public-1"), tunes().replace("stalls=0", "stalls=-1"),
                    tunes().replace("rebuffers=0", ""), tunes().replace("preview=0", "preview=1")):
            with self.subTest(log=log[:120]):
                self.assertEqual(self.run_cli(log, log)[0], 2)

    def test_guide_budget_distinguishes_noise_from_regression(self):
        self.assertEqual(self.run_cli(travel=guide(gap=16001, cpu=0.309))[0], 0)
        self.assertEqual(self.run_cli(travel="partial OS log" + guide())[0], 0)
        for travel in (guide(gap=33000), guide(cpu=0.4)):
            self.assertEqual(self.run_cli(travel=travel)[0], 1)
        noisy = guide()
        for rep in (1, 2, 3, 4, 5):
            noisy = noisy.replace(f"rep={rep} elapsed=3 cpu=0.3", f"rep={rep} elapsed=3 cpu={rep / 10}")
        self.assertEqual(self.run_cli(travel=noisy)[0], 2)

    def test_playback_regressions_fail_even_with_identical_guide(self):
        for old, new in (("gap_ms=33", "gap_ms=1333"), ("rebuffers=0", "rebuffers=1"),
                         ("stalls=0", "stalls=1"), ("motion_ms=400", "motion_ms=700")):
            code, output = self.run_cli(candidate=tunes().replace(old, new, 1))
            self.assertEqual(code, 1, output)
            self.assertIn("REGRESSION", output)

    def test_unmatched_incomplete_or_skipped_tunes(self):
        rows = tunes().splitlines(keepends=True)
        for candidate in ("", "".join(rows[:-2] + rows[-1:]), tunes().replace(rows[1], rows[2]),
                          tunes().replace("source=abc", "source=def"), tunes().replace("days=2", "days=3"),
                          tunes(("public-1", "public-2", "public-3")), tunes(("lab-1", "public-2")),
                          tunes().replace("preview=false", "preview=true"),
                          tunes().replace("localHLS", "nativeHLS"), tunes().replace("frames=356", "frames=5"),
                          tunes().replace("gap_ms=33", "gap_ms=nan"), tunes().replace("motion_ms", "unknown"),
                          tunes() + "Test Case '-[LiveTuneTimingHostedTests testIPTVLab]' skipped (0.0 seconds)."):
            with self.subTest(candidate=candidate[:120]):
                code, output = self.run_cli(candidate=candidate)
                self.assertEqual(code, 2, output)
                self.assertIn("INCOMPLETE", output)

    def test_guide_requires_all_six_valid_passes_and_success(self):
        for travel in ("", guide().replace("PASS", "FAIL"), guide().split("\n", 2)[2],
                       guide().replace("source=iptv", "source=file"),
                       guide().replace("rep=1", "rep=0"), guide().replace("media=2.9", "media=2.4", 1),
                       guide().replace("route=[1, ", "route=["), guide().replace("cpu=0.3", "cpu=inf")):
            with self.subTest(travel=travel[:80]):
                code, output = self.run_cli(travel=travel)
                self.assertEqual(code, 2, output)
                self.assertIn("INCOMPLETE", output)
