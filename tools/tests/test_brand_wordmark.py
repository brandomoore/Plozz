import unittest
import xml.etree.ElementTree as ET
from pathlib import Path

import numpy as np
from PIL import Image

from tools import generate_brand_assets as brand


class BrandWordmarkTests(unittest.TestCase):
    def test_mobile_primary_and_previews_keep_the_supplied_composition(self):
        primary = Path(brand.IOS_ICON)
        with Image.open(primary) as tile, Image.open(brand.ART / "launcher-filled.png") as source:
            expected = Image.new("RGB", source.size, (21, 21, 21))
            expected.paste(source.convert("RGB"), mask=source.getchannel("A"))
            np.testing.assert_array_equal(tile, expected)
            self.assertEqual(tile.info["srgb"], source.info["srgb"])
            scaled = source.resize((240, 240), Image.Resampling.LANCZOS)
            for name in ("Default", "Mascot", "Classic"):
                with self.subTest(name=name), Image.open(primary.parent.parent / f"BrandPreview{name}.imageset/art.png") as preview:
                    np.testing.assert_array_equal(preview.getchannel("A"), scaled.getchannel("A"))
                    if name == "Default":
                        np.testing.assert_array_equal(preview, scaled)
                        self.assertEqual(preview.info["srgb"], source.info["srgb"])

    def test_tv_primary_keeps_the_approved_filled_framing(self):
        front = Path(brand.BRAND) / "App Icon.imagestack/Front.imagestacklayer/Content.imageset"
        for scale, bounds in [(1, (99, 73, 301, 166)), (2, (199, 147, 601, 332))]:
            with self.subTest(scale=scale), Image.open(front / f"front@{scale}x.png") as layer:
                self.assertEqual(layer.getchannel("A").getbbox(), bounds)

    def test_default_in_app_wordmark_uses_the_supplied_filled_letters(self):
        source = ET.parse(brand.ART / "wordmark-filled.svg").getroot()
        rendered = brand.render_svg(source, (0, 0, 1024, 1024))
        with Image.open(brand.IN_APP / "BrandWordmarkPastel.imageset/art.png") as art:
            np.testing.assert_array_equal(art, rendered.crop(rendered.getchannel("A").getbbox()))
