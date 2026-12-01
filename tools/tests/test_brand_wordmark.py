import unittest
import xml.etree.ElementTree as ET
from pathlib import Path

import numpy as np
from PIL import Image

from tools import generate_brand_assets as brand


class BrandWordmarkTests(unittest.TestCase):
    def test_mobile_wordmarks_keep_the_supplied_composition_and_profile(self):
        primary = Path(brand.IOS_ICON)
        for name, export in (("AppIcon", "launcher.png"), ("Legible", "launcher-legible.png"),
                             ("Filled", "launcher-filled.png")):
            path = primary.parent.with_name(name + ".appiconset") / primary.name
            with self.subTest(name=name), Image.open(path) as tile, Image.open(brand.ART / export) as source:
                self.assertEqual(tile.mode, "RGB")
                self.assertEqual(tile.size, source.size)
                color_key = "icc_profile" if "icc_profile" in source.info else "srgb"
                self.assertEqual(tile.info[color_key], source.info[color_key])
                opaque = np.asarray(source.getchannel("A")) == 255
                np.testing.assert_array_equal(np.asarray(tile)[opaque], np.asarray(source.convert("RGB"))[opaque])
                self.assertEqual(tile.getpixel((0, 0)), (21, 21, 21))
                label = "Default" if name == "AppIcon" else name
                with Image.open(primary.parent.parent / f"BrandPreview{label}.imageset/art.png") as preview:
                    np.testing.assert_array_equal(preview, source.resize((240, 240), Image.Resampling.LANCZOS))
                    self.assertEqual(preview.info[color_key], source.info[color_key])

    def test_mobile_picker_icons_share_the_supplied_launcher_silhouette(self):
        catalog = Path(brand.IOS_ICON).parent.parent
        with Image.open(brand.ART / "launcher.png") as source:
            expected = source.resize((240, 240), Image.Resampling.LANCZOS)
            for name in ("Mascot", "Classic"):
                with self.subTest(name=name), Image.open(catalog / f"BrandPreview{name}.imageset/art.png") as preview:
                    np.testing.assert_array_equal(preview.getchannel("A"), expected.getchannel("A"))

    def test_tall_letter_keeps_the_soft_highlight_from_the_supplied_preview(self):
        source = ET.parse(brand.ART / "wordmark-pastel.svg").getroot()
        rendered = brand.render_svg(source, (0, 0, 1024, 1024))
        # Above the other letters this scanline crosses only the tall stem.
        row = np.asarray(rendered)[400]
        ink = np.flatnonzero(row[:, 3] >= 250)[4:-4]
        with Image.open(brand.ART / "launcher.png") as preview:
            reference = np.asarray(preview.convert("RGB"))[400, ink].astype(int)
        actual = row[ink, :3].astype(int)
        self.assertGreater(np.ptp(actual[:, 0]), 10)
        self.assertLessEqual(abs(np.diff(actual, axis=0)).max(),
                             abs(np.diff(reference, axis=0)).max() + 4)
