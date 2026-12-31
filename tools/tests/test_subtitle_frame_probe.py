import contextlib
import importlib.util
import io
from pathlib import Path
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "subtitle-frame-probe.py"
SPEC = importlib.util.spec_from_file_location("subtitle_frame_probe", SCRIPT)
PROBE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(PROBE)


class SubtitleFrameProbeTests(unittest.TestCase):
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
