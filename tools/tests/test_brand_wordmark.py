import unittest
import xml.etree.ElementTree as ET

import numpy as np
from PIL import Image

from tools import generate_brand_assets as brand


class BrandWordmarkTests(unittest.TestCase):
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
