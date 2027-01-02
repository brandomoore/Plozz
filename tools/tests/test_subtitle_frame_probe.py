import contextlib
import importlib.util
import io
from pathlib import Path
import runpy
import struct
import tempfile
import unittest
from unittest.mock import Mock, patch


SCRIPT = Path(__file__).resolve().parents[1] / "subtitle-frame-probe.py"
SPEC = importlib.util.spec_from_file_location("subtitle_frame_probe", SCRIPT)
PROBE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(PROBE)
GATE = runpy.run_path(str(SCRIPT.with_name("run-subtitle-gate.py")))


class SubtitleHardwareGateTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.log = Path(temp.name) / "capture.log"
        self.cues = [(start, start + 3) for start in range(2, 38, 5)]

    def replay(self, case="dialogue", link="clean", *, missing=None, blank=None, freeze=0, flash=False,
               wrong_marker=None, count=975, transferred=1, delay=0):
        codec = "ass" if case == "animation" else "srt"
        lines = [f"SYNC selected codec={codec}", "SYNC route=Optional(Route.localHLS)"]
        for i in range(count):
            pts = i * GATE["STEP"]
            visible = any(start <= pts < end for start, end in self.cues)
            marker = PROBE.marker(i + (1 if i == wrong_marker else 0)) if case == "animation" else -1
            pixels = 90 if (visible or case == "animation") and i != blank else 0
            wall = pts + (freeze if i > 200 else 0)
            lines.append(f"SYNC refresh={wall} frame={-1 if i == missing else pts} elapsed={pts} "
                         f"source={pts} pixels={pixels} marker={marker}")
            if i == 200:
                for step in range(1, freeze * 24 + 1):
                    ink = 0 if flash and step == 20 else pixels
                    lines.append(f"SYNC refresh={wall + step / 24} frame=-1 elapsed={pts} "
                                 f"source={pts} pixels={ink} marker={marker}")
        self.log.write_text("\n".join(lines))
        with contextlib.redirect_stdout(io.StringIO()):
            return GATE["evaluate"](self.log, case, link, self.cues, bytes_sent=transferred, clip_bytes=1,
                                    delay=delay)["errors"]

    def test_second_read_of_the_movie_fails_unless_an_advance_was_requested(self):
        self.assertIn("excess subtitle network reads", self.replay(transferred=2))
        self.assertIn("excess subtitle network reads", self.replay(transferred=2, delay=1))
        self.assertEqual(self.replay(transferred=2, delay=-1), [])

    def test_gate_rejects_a_missing_picture_blank_cue_and_partial_run(self):
        self.assertEqual(self.replay(), [])
        self.assertIn("video cadence", self.replay(missing=170))
        self.assertIn("missing ink at 7.000", self.replay(blank=200))
        with self.assertRaises(ValueError):
            self.replay(count=850)

    def test_network_pause_requires_a_real_hold_stable_pixels_and_recovery(self):
        self.assertTrue(self.replay(link="outage"))
        self.assertEqual(self.replay(link="outage", freeze=2), [])
        self.assertIn("unexpected stall", self.replay(link="remote", freeze=2))
        self.assertIn("subtitle changed over frozen video", self.replay(link="outage", freeze=2, flash=True))

    def test_marker_sequence_must_advance_once_per_picture_even_across_wrap(self):
        self.assertEqual(self.replay(case="animation"), [])
        self.assertTrue(self.replay(case="animation", wrong_marker=111))

    def test_clean_relaunch_cannot_hide_an_intermittent_marker_lead(self):
        def capture(url, log, codec):
            self.assertEqual(codec, "hdmv_pgs_subtitle")
            log.write_text("captured")
            errors = ["screen marker mismatch"] if log.parent.name == "launch-2" else []
            route = "localHLS" if errors else "software"
            return {"screens": str(log.parent), "route": route, "errors": errors}

        run = GATE["witness_runs"]
        with patch.dict(run.__globals__, witness=capture):
            result = run("http://127.0.0.1/clip.mkv", self.log.parent, "hdmv_pgs_subtitle")
        self.assertEqual(result["errors"], ["launch 2: screen marker mismatch"])
        self.assertEqual(result["routes"], ["software", "localHLS", "software"])
        self.assertEqual(len(set(result["screens"])), 3)

    def test_screen_capture_requires_the_route_and_selects_the_right_marker(self):
        frames = self.log.parent / "frames"
        frames.mkdir()
        for i in range(24):
            (frames / f"{i}.png").touch()
        witness = GATE["witness"]
        check = Mock(return_value=0)
        with patch("subprocess.run") as launch, patch.dict(witness.__globals__["PROBE"], check_witness=check):
            def capture(*args, stdout, **kwargs):
                print(f"Artifacts: {self.log.parent}", file=stdout)
                if route:
                    print(f"PLZREMOTE_SUBTITLE route={route}", file=stdout)
                    print(f"PLZREMOTE_SUBTITLE paired {paired}/120", file=stdout)

            launch.side_effect = capture
            route = None
            with self.assertRaisesRegex(ValueError, "video route"):
                witness("http://127.0.0.1/clip.mkv", self.log, "ass")
            route = "localHLS"
            paired = 120
            for codec, text in [("subrip", True), ("webvtt", True), ("hdmv_pgs_subtitle", False), ("ass", False)]:
                folder = self.log.parent / codec
                folder.mkdir()
                result = witness("http://127.0.0.1/clip.mkv", folder / "capture.log", codec)
                check.assert_called_with(frames, text=text, minimum_positions=8)
                self.assertEqual(result, {"screens": str(frames), "route": route, "errors": []})
            paired = 119
            result = witness("http://127.0.0.1/clip.mkv", self.log.parent / "partial.log", "ass")
            self.assertIn("unexpected timed-picture coverage 119/120", result["errors"])
            route, paired = "software", 0
            folder = self.log.parent / "software"
            folder.mkdir()
            result = witness("http://127.0.0.1/clip.mkv", folder / "capture.log", "ass")
            self.assertEqual(result["errors"], [])


class SubtitleFrameProbeTests(unittest.TestCase):
    @unittest.skipUnless(importlib.util.find_spec("numpy"), "Screenshot comparison requires NumPy")
    def test_picture_identity_survives_tone_mapping_but_rejects_repeats_and_disagreeing_axes(self):
        import numpy as np

        y, x = np.indices((20, 20))
        a, b = (x > 3) * 60, (x > 12) * 60
        c, d = (y > 3) * 60, (y > 12) * 60
        references = np.array([a + c, b + d, x + y, x + y])
        mapped = 255 * ((b + d) / 120) ** 0.7
        matches = list(PROBE.picture_matches(references, np.array([mapped, a + d, x + y, x * 0])))
        self.assertEqual(matches[0], (1, True))
        self.assertFalse(any(clear for _, clear in matches[1:]))

    def test_recording_checks_preroll_repeats_wrap_skips_and_ambiguous_refreshes(self):
        frames = [(i, i) for i in range(1, 29)] + [(28, 28), (1, 1)]
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(PROBE.check_recording([(None, None), *frames, (None, None)]), 0)
            for missing in [(1, None), (None, 1)]:
                self.assertEqual(PROBE.check_recording([missing, *frames]), 1)
            for extra in [(1, 2), (None, None), (3, 3)]:
                self.assertEqual(PROBE.check_recording([*frames, extra, (2, 2)]), 1)
            with self.assertRaises(ValueError):
                PROBE.check_recording([(1, 1)] * 100)

    def test_redundant_video_band_can_survive_a_mask_but_must_not_disagree(self):
        class Capture:
            def getpixel(self, xy):
                x, y = xy
                start = self.upper if y < 600 else 128
                return (255, 255, 255) if start <= x < start + 48 else (0, 0, 0)

        capture = Capture()
        capture.upper = -100
        self.assertEqual(PROBE.read_box(capture, video=True), 2)
        capture.upper = 64
        self.assertIsNone(PROBE.read_box(capture, video=True))

    def test_continuity_counts_pictures_not_refreshes_or_leading_and_trailing_blanks(self):
        with tempfile.TemporaryDirectory() as directory, contextlib.redirect_stdout(io.StringIO()):
            log = Path(directory) / "capture.log"

            def check(ink):
                log.write_text("".join(f"SYNC refresh={i / 60} frame={i / 60 if i % 2 == 0 else -1} pixels={pixels}\n"
                                       for i, pixels in enumerate(ink)))
                return PROBE.continuity(log)

            self.assertEqual(check([0, 3, 0, 0, 0, 0, 4, 0]), 0)
            self.assertNotEqual(check([0, 3, 0, 0, 4, 4, 4, 0]), 0)
            self.assertNotEqual(check([3, 0, 3]), 0)
            with self.assertRaises(ValueError):
                check([0, 0, 0])

    def test_faint_ink_is_reported_without_excusing_a_single_clear_refresh(self):
        with tempfile.TemporaryDirectory() as directory:
            log = Path(directory) / "capture.log"
            for peak in (21, 0):
                log.write_text("SYNC refresh=0 frame=0 pixels=40 peakAlpha=255\n"
                               "SYNC refresh=0.017 frame=-1 pixels=0 peakAlpha=21\n"
                               f"SYNC refresh=0.033 frame=0.033 pixels=0 peakAlpha={peak}\n"
                               "SYNC refresh=0.05 frame=-1 pixels=40 peakAlpha=255\n")
                with contextlib.redirect_stdout(io.StringIO()) as report:
                    self.assertNotEqual(PROBE.continuity(log), 0)
                self.assertIn(f"min_peak_alpha={peak} ", report.getvalue())

    def test_partial_occlusion_requires_agreement_across_uncovered_scanlines(self):
        class Capture:
            def getpixel(self, xy):
                x, y = xy
                start = 64 if y < 228 else 192
                return (255, 255, 255) if start <= x < start + (48 if y < 228 or self.conflict else 170) else (0, 0, 0)

        capture = Capture()
        capture.conflict = False
        self.assertEqual(PROBE.read_box(capture, video=True), 1)
        capture.conflict = True
        self.assertIsNone(PROBE.read_box(capture, video=True))

    def test_bitmap_and_text_witnesses_change_between_the_same_variable_rate_pictures(self):
        times = [0, 0.042, 0.122]
        segments = list(PROBE.bitmap_markers(times))
        pictures = [segment for segment in segments if segment[10] == 0x16]
        self.assertEqual([struct.unpack_from(">I", p, 2)[0] for p in pictures], [0, 1890, 7380])
        self.assertEqual([struct.unpack_from(">H", p, -4)[0] for p in pictures], [64, 128, 192])
        with contextlib.redirect_stdout(io.StringIO()) as output:
            PROBE.mark_text(times)
        self.assertIn("00:00:00,021 --> 00:00:00,082\nMMMMMMMM\n", output.getvalue())

    def test_on_picture_witnesses_preserve_exact_packet_boundaries(self):
        times = [0, 0.959, 1.001, 1.043]
        pictures = [s for s in PROBE.bitmap_markers(times, on_picture=True) if s[10] == 0x16]
        self.assertEqual([struct.unpack_from(">I", p, 2)[0] for p in pictures], [0, 86310, 90090, 93870])
        with contextlib.redirect_stdout(io.StringIO()) as output:
            PROBE.mark_text(times, on_picture=True)
        self.assertIn("00:00:01,001 --> 00:00:01,043\nI\n", output.getvalue())
        with self.assertRaisesRegex(ValueError, "millisecond"):
            list(PROBE.bitmap_markers([0, 0.041708], on_picture=True))

    def test_video_marker_requires_one_complete_box_not_a_highlight_or_adjacent_frames(self):
        self.assertEqual(PROBE.box_index([12, 13, *range(128, 176), 830]), 2)
        self.assertEqual(PROBE.box_index(range(1793, 1839)), 28)
        self.assertIsNone(PROBE.box_index([*range(64, 112), *range(128, 176)]))
        self.assertIsNone(PROBE.box_index(range(64, 80)))
        self.assertIsNone(PROBE.box_index(range(1260, 1308)))

    def test_variable_rate_marker_changes_between_pictures_and_keeps_existing_events(self):
        with tempfile.TemporaryDirectory() as directory:
            track = Path(directory) / "input.ass"
            event = "Dialogue: 0,0:00:00.01,0:00:01.00,Default,,0,0,0,,Sign"
            track.write_text("PlayResX: 1920\nPlayResY: 1080\n[Events]\nFormat: Layer, Start, End\n" + event)
            with contextlib.redirect_stdout(io.StringIO()) as output:
                PROBE.mark([0, 0.042, 0.122], track)
            lines = output.getvalue().splitlines()
            self.assertIn(event, lines)
            markers = [line.split(",")[1:3] for line in lines if line.startswith("Dialogue: 999,")]
            self.assertEqual(markers, [["0:00:00.00", "0:00:00.02"], ["0:00:00.02", "0:00:00.08"],
                                       ["0:00:00.08", "0:00:00.16"]])

    def test_shifted_clock_requires_correct_pixels_and_contiguous_native_samples(self):
        with tempfile.TemporaryDirectory() as directory, contextlib.redirect_stdout(io.StringIO()):
            log = Path(directory) / "capture.log"

            def check(samples):
                log.write_text("".join(f"SYNC frame={time} source=0 pixels=30 marker={x}\n" for time, x in samples))
                return PROBE.compare([0, 0.042, 0.122], log, 1)

            self.assertEqual(check([(1, 8), (-1, 8), (1.042, 16), (1.122, 24)]), 0)
            self.assertNotEqual(check([(1, 8), (1.042, 8), (1.122, 24)]), 0)
            self.assertNotEqual(check([(1, 8), (1.122, 24)]), 0)
            with self.assertRaises(ValueError):
                check([(-1, 8)])
