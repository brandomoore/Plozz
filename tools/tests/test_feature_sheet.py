import tempfile
import unittest
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw

from tools.lib.feature_sheet import render_sheet


class FeatureSheetTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory(dir=".")
        self.addCleanup(scratch.cleanup)
        self.directory = Path(scratch.name).resolve()

    def capture(self, name, size, color):
        path = self.directory / f"{name}.jpg"
        image = Image.new("RGB", size, "white")
        ImageDraw.Draw(image).rectangle((0, 0, size[0] - 1, size[1] - 1), outline=color, width=12)
        image.save(path, quality=95, subsampling=0)
        return path

    def frame(self, sheet, color):
        delta = ImageChops.difference(sheet, Image.new("RGB", sheet.size, color))
        r, g, b = delta.split()
        mask = ImageChops.lighter(ImageChops.lighter(r, g), b).point(lambda v: 255 if v < 45 else 0)
        bounds = mask.getbbox()
        self.assertIsNotNone(bounds, color)
        left, top, right, bottom = bounds
        for x in (left + 2, right - 3):
            for y in (top + 2, bottom - 3):
                self.assertTrue(mask.getpixel((x, y)), f"Missing {color} corner at {(x, y)}")
        return bounds

    def test_mixed_frames_keep_all_edges_aspect_and_originals(self):
        fixtures = {
            "iphone": ((360, 780), "red"),
            "mac": ((960, 600), "blue"),
            "duo": ((540, 600), "magenta"),
            "tv": ((1920, 1080), "lime"),
            "ipad": ((600, 800), "yellow"),
        }
        captures = {key: self.capture(key, *spec) for key, spec in fixtures.items()}
        originals = {path: path.read_bytes() for path in captures.values()}
        result = render_sheet(self.directory, "Playback", [("Paused", captures)])
        self.assertEqual(result, self.directory / "comparison.jpg")
        with Image.open(result) as sheet:
            self.assertEqual(sheet.format, "JPEG")
            for key, ((width, height), color) in fixtures.items():
                with self.subTest(platform=key):
                    left, top, right, bottom = self.frame(sheet, color)
                    self.assertAlmostEqual((right - left) / (bottom - top), width / height, delta=0.015)
                    self.assertGreater(right - left, 300)
        for path, original in originals.items():
            self.assertEqual(path.read_bytes(), original)

    def test_partial_scenes_show_only_their_own_captures_in_order(self):
        phone = self.capture("phone", (320, 650), "red")
        tv = self.capture("tv", (640, 360), "blue")
        rows = [("First", {"iphone": phone}), ("Missing", {}), ("Last", {"tv": tv})]
        result = render_sheet(self.directory, "Scene comparison", rows)
        with Image.open(result) as sheet:
            self.assertLess(self.frame(sheet, "red")[3], self.frame(sheet, "blue")[1])

    def test_rejects_missing_empty_and_damaged_inputs_without_publishing(self):
        source = self.capture("good", (480, 320), "red")
        broken = self.directory / "bad.jpg"
        for content in (None, b"", b"not a JPEG", source.read_bytes()[:-100]):
            with self.subTest(length=None if content is None else len(content)):
                if content is not None:
                    broken.write_bytes(content)
                with self.assertRaises(OSError):
                    render_sheet(self.directory, "Feature", [("Scene", {"tv": source, "ipad": broken})])
                self.assertFalse((self.directory / "comparison.jpg").exists())

    def test_rejects_overwriting_a_source(self):
        source = self.capture("comparison", (320, 240), "red")
        original = source.read_bytes()
        with self.assertRaises(ValueError):
            render_sheet(self.directory, "Feature", [("Scene", {"ipad": source})])
        self.assertEqual(source.read_bytes(), original)
