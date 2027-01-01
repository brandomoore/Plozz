import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


SCRIPT = Path(__file__).resolve().parents[1] / "iptv-compare.py"


def tunes(channels=("lab-1", "lab-2")):
    profile = "public" if channels[0].startswith("public-") else "steady"
    header = f"IPTV_LAB profile={profile} pairs=3 seconds=12 preview=0 channels=20 days=2 source=abc\n"
    return header + "".join(
        f"LIVE_TUNE format={channel} pair={pair} rewind=true route=localHLS "
        f"select_ms=100 engine_ms=98 gap_ms=33 frames=356 preview=false motion_ms={motion} stalls=1 rebuffers=2\n"
        for pair, motion in enumerate((200, 400, 300)) for channel in channels
    ) + "** TEST EXECUTE SUCCEEDED **\n"


def guide(gap=16000, cpu=0.3):
    route = list(range(1, 13)) + list(reversed(range(12)))
    rows = ["GUIDE_TRAVEL setup destinations=4 mountedTabMarkers=4 rows=1000\n"]
    for rep, tail in enumerate((5, 10, 20, gap, 22000, 23000)):
        gaps = [tail] * 19 + [90000]
        rows.append(f"GUIDE_TRAVEL rep={rep} elapsed=3 cpu={cpu} lookup=0.1 media=2.9 "
                    f"route={route} gapsUs={gaps}\n")
    return "".join(rows) + "GUIDE_TRAVEL PASS\n"


class IPTVCompareTests(unittest.TestCase):
    def run_cli(self, base=tunes(), candidate=tunes(), travel=guide()):
        with tempfile.TemporaryDirectory() as directory:
            paths = [Path(directory) / name for name in ("base", "candidate", "before", "after")]
            for path, contents in zip(paths, (base, candidate, guide(), travel)):
                path.write_text(contents, encoding="utf-8")
            return subprocess.run(
                [sys.executable, SCRIPT, *paths[:2], "--base-guide", paths[2], "--candidate-guide", paths[3]],
                capture_output=True, text=True, check=False,
            )

    def test_complete_runs_report_per_channel_tails_and_discard_warmup(self):
        for channels in (("lab-1", "lab-2"), ("public-1", "public-2", "public-3")):
            with self.subTest(channels=channels):
                result = self.run_cli(tunes(channels), tunes(channels))
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.count("motion_ms: 300.000/400.000"), len(channels))
                self.assertIn("stalls: 1.000/1.000", result.stdout)
                self.assertIn("rebuffers: 2.000/2.000", result.stdout)
                self.assertIn("p95_gap_us: 16000 -> 16000", result.stdout)

    def test_same_partial_runs_cannot_pass(self):
        rows = tunes().splitlines(keepends=True)
        for log in ("".join(rows[1:]), "".join(rows[:-1]), "".join(rows[:-3] + rows[-1:]),
                    tunes().replace("lab-1", "public-1"), tunes().replace("stalls=1", "stalls=-1"),
                    tunes().replace("rebuffers=2", ""), tunes().replace("preview=0", "preview=1")):
            with self.subTest(log=log[:120]):
                self.assertEqual(self.run_cli(log, log).returncode, 2)

    def test_either_guide_increase_fails(self):
        for travel in (guide(gap=16001, cpu=0.2), guide(gap=15000, cpu=0.300001)):
            result = self.run_cli(travel=travel)
            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertIn("REGRESSION", result.stdout)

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
                result = self.run_cli(candidate=candidate)
                self.assertEqual(result.returncode, 2, result.stdout)
                self.assertIn("INCOMPLETE", result.stderr)

    def test_guide_requires_all_six_valid_passes_and_success(self):
        for travel in ("", guide().replace("PASS", "FAIL"), guide().split("\n", 2)[2],
                       guide().replace("rep=1", "rep=0"), guide().replace("media=2.9", "media=2.4", 1),
                       guide().replace("route=[1, ", "route=["), guide().replace("cpu=0.3", "cpu=inf")):
            with self.subTest(travel=travel[:80]):
                result = self.run_cli(travel=travel)
                self.assertEqual(result.returncode, 2, result.stdout)
                self.assertIn("INCOMPLETE", result.stderr)
