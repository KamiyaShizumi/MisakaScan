from pathlib import Path
import sys
import unittest

import numpy as np
from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from scan_mosaic import ScanTile, epson_scan_size_limit, plan_capture_tiles, stitch_grid, stitch_pair


class MosaicTests(unittest.TestCase):
    def test_plans_full_bed_48_bit_without_exceeding_axis_limits(self):
        size = (20_400, 28_080)
        limit = epson_scan_size_limit(48)
        self.assertEqual(epson_scan_size_limit(48, rotated=True), (30_000, 10_500))
        self.assertEqual(epson_scan_size_limit(24), (21_000, 30_000))
        first, second = plan_capture_tiles((0, 0, *size), limit, (240, 240))
        self.assertEqual(first, (0, 0, 10_320, 28_080))
        self.assertEqual(second, (10_080, 0, 10_320, 28_080))
        smaller = plan_capture_tiles((0, 0, *size), (8_000, 8_000), (240, 240))
        self.assertEqual(len(smaller), 12)
        self.assertLessEqual(max(w * h * 6 for _, _, w, h in smaller), 384_000_000)

    def test_plans_rows_and_columns_with_exact_coverage(self):
        tiles = plan_capture_tiles((4, 5, 11, 9), (7, 6), (2, 1))
        self.assertEqual(tiles, ((4, 5, 6, 5), (8, 5, 7, 5), (4, 9, 6, 5), (8, 9, 7, 5)))
        self.assertEqual(plan_capture_tiles((4, 5, 11, 9), (11, 9), (2, 1)), ((4, 5, 11, 9),))
        with self.assertRaises(ValueError):
            plan_capture_tiles((4, 5, 11, 9), (7, 6), (7, 1))

    def test_registers_and_recovers_pixels(self):
        rng = np.random.default_rng(8)
        expected = Image.fromarray(rng.integers(0, 256, (120, 220, 3), dtype=np.uint8))
        a = ScanTile(expected.crop((0, 0, 140, 120)), (0, 0, 140, 120), 600)
        b = ScanTile(expected.crop((80, 0, 220, 120)), (75, 2, 140, 120), 600)
        image, report = stitch_pair(a, b, 600, search=7)
        self.assertEqual(report["offset"], (5, -2))
        self.assertEqual(report["bounds"], (0, 0, 220, 120))
        self.assertGreater(report["score"], .99)
        self.assertEqual(image.tobytes(), expected.tobytes())

    def test_mixed_dpi_and_low_confidence(self):
        a = ScanTile(Image.new("RGB", (80, 70), (20, 40, 60)), (0, 0, 80, 70), 300)
        b = ScanTile(Image.new("RGB", (160, 140), (80, 90, 100)), (80, 0, 160, 140), 600)
        with self.assertRaisesRegex(ValueError, "too little detail"):
            stitch_pair(a, b, 600)
        for blend in ("midpoint", "higher-dpi", "linear"):
            image, report = stitch_pair(a, b, 600, manual_offset=(0, 0), blend=blend)
            self.assertEqual(report["blend"], blend)
            self.assertEqual(image.size, (240, 140))
            self.assertEqual(image.getpixel((0, 0)), (20, 40, 60))
            self.assertEqual(image.getpixel((239, 139)), (80, 90, 100))
            self.assertEqual(image.info["dpi"], (600, 600))

    def test_four_way_alignment_recovers_original_and_common_crop(self):
        rng = np.random.default_rng(11)
        expected = Image.fromarray(rng.integers(0, 256, (210, 240, 3), dtype=np.uint8))
        nominal = ((0, 0, 145, 130), (95, 0, 145, 130), (0, 80, 145, 130), (95, 80, 145, 130))
        shifts = ((0, 0), (-3, 2), (4, -1), (-2, 3))
        tiles = []
        for (x, y, w, h), (dx, dy) in zip(nominal, shifts):
            bounds = (x + dx, y + dy, x + dx + w, y + dy + h)
            # Use generated border pixels outside the original scan for edge coverage.
            patch = expected.crop(bounds)
            tiles.append(ScanTile(patch, (x, y, w, h), 600))
        result, report = stitch_grid(tiles, 600, search=6, strict=True)
        self.assertEqual(report["offsets"], dict(enumerate(shifts)))
        self.assertEqual(result.tobytes(), expected.crop(report["bounds"]).tobytes())

    def test_requires_coverage_and_consistent_profiles(self):
        a = ScanTile(Image.new("RGB", (80, 70)), (0, 0, 80, 70), 600)
        b = ScanTile(Image.new("RGB", (80, 70)), (60, 0, 80, 70), 600)
        with self.assertRaisesRegex(ValueError, "manual offset"):
            stitch_grid([a, b], 600, strict=True)
        image, report = stitch_grid([a, b], 600, overrides={1: (0, 0)})
        self.assertEqual(image.size, (140, 70))
        self.assertEqual(report["placement"][1], "manual")
        with self.assertRaisesRegex(ValueError, "Missing scan coverage"):
            stitch_grid([a, b], 600, overrides={1: (21, 0)})
        b.image.info["icc_profile"] = b"mismatch"
        with self.assertRaisesRegex(ValueError, "ICC"):
            stitch_grid([a, b], 600, search=0)
