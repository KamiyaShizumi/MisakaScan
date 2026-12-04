"""Exercise the streamed TIFF writer without a scanner."""

import io
from pathlib import Path
import hashlib
import struct
import sys
import unittest
import zlib

from PIL import Image, ImageCms

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from scan_tiff import HEADER, write_tiff


class StreamingTiffTests(unittest.TestCase):
    def test_round_trip_strips_dpi_profile_and_exact_16_bit_samples(self):
        width, height = 1024, 400
        profile = ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes()
        for depth in (24, 48):
            sample = struct.pack("<3H", 1, 257, 65024) if depth == 48 else bytes((11, 42, 211))
            data = sample * (width * height)
            for big, compress in ((False, False), (False, True), (True, False), (True, True)):
                with self.subTest(depth=depth, big=big, compress=compress):
                    source = io.BytesIO(HEADER.pack(b"MSR1", width, height, 2400, depth) + data)
                    output = io.BytesIO()
                    report = write_tiff(source, output, big=big, compress=compress, icc=profile)
                    self.assertGreater(report["strips"], 1)
                    self.assertEqual(report["pixel_sha256"], hashlib.sha256(data).hexdigest())
                    with Image.open(output) as image:
                        self.assertEqual(image.size, (width, height))
                        self.assertEqual(image.info["dpi"], (2400, 2400))
                        self.assertEqual(image.info["icc_profile"], profile)
                        self.assertEqual(image.tag_v2[258], (depth // 3,) * 3)
                        self.assertEqual(image.tag_v2[259], 8 if compress else 1)
                        saved = []
                        for offset, count in zip(image.tag_v2[273], image.tag_v2[279]):
                            output.seek(offset)
                            strip = output.read(count)
                            saved.append(zlib.decompress(strip) if compress else strip)
                        self.assertEqual(b"".join(saved), data)
                        if depth == 24:
                            self.assertEqual(image.tobytes(), data)

    def test_rejects_short_or_extended_streams(self):
        header = HEADER.pack(b"MSR1", 2, 2, 300, 24)
        with self.assertRaises(EOFError):
            write_tiff(io.BytesIO(header + b"\0" * 11), io.BytesIO())
        with self.assertRaises(ValueError):
            write_tiff(io.BytesIO(header + b"\0" * 13), io.BytesIO())

