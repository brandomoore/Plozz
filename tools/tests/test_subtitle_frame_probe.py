import contextlib
import importlib.util
import io
from pathlib import Path
import struct
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "subtitle-frame-probe.py"
SPEC = importlib.util.spec_from_file_location("subtitle_frame_probe", SCRIPT)
PROBE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(PROBE)


class SubtitleFrameProbeTests(unittest.TestCase):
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
