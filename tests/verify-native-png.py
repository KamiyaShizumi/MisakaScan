"""Validate PNG files and source rows produced by NativePngWriter.cs."""

import argparse
from pathlib import Path
import struct
import zlib


def chunks(data):
    assert data[:8] == b"\x89PNG\r\n\x1a\n"
    cursor = 8
    while cursor < len(data):
        length, name = struct.unpack_from(">I4s", data, cursor)
        start = cursor + 8
        end = start + length
        expected_crc, = struct.unpack_from(">I", data, end)
        assert zlib.crc32(data[cursor + 4:end]) == expected_crc, name
        yield name, data[start:end]
        cursor = end + 4
    assert cursor == len(data)


def verify(path, profile, total_bits):
    parts = list(chunks(path.read_bytes()))
    assert parts[0][0] == b"IHDR" and parts[-1] == (b"IEND", b"")
    fields = dict(parts)
    width, height, depth, kind, compression, filtering, interlace = struct.unpack(">IIBBBBB", fields[b"IHDR"])
    channels = 3 if total_bits >= 24 else 1
    assert (width, height, depth, kind) == (319, 143, total_bits // channels, 2 if channels == 3 else 0)
    assert (compression, filtering, interlace) == (0, 0, 0)
    assert struct.unpack(">IIB", fields[b"pHYs"]) == (11811, 23622, 1)
    if channels == 3:
        name, encoded = fields[b"iCCP"].split(b"\0", 1)
        assert name == b"ICC" and encoded[0] == 0 and zlib.decompress(encoded[1:]) == profile
    else:
        assert b"iCCP" not in fields

    packed = zlib.decompress(b"".join(payload for name, payload in parts if name == b"IDAT"))
    source = path.with_suffix(".png.raw").read_bytes()
    row_bytes = (width * total_bits + 7) // 8
    pixel_bytes = max(1, total_bits // 8)
    assert len(packed) == height * (row_bytes + 1) and len(source) == height * row_bytes
    for y in range(height):
        start = y * (row_bytes + 1)
        assert packed[start] in (0, 1)
        row = bytearray(packed[start + 1:start + row_bytes + 1])
        if packed[start] == 1:
            for i in range(pixel_bytes, row_bytes):
                row[i] = (row[i] + row[i - pixel_bytes]) & 255
        expected = bytearray(source[y * row_bytes:(y + 1) * row_bytes])
        if depth == 16:
            expected[0::2], expected[1::2] = expected[1::2], expected[0::2]
        if depth == 1:
            expected[-1] &= 0xfe
        assert row == expected, (path.name, y)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("samples", type=Path)
    parser.add_argument("profile", type=Path)
    args = parser.parse_args()
    profile_data = args.profile.read_bytes()
    for bits in (1, 8, 16, 24, 48):
        verify(args.samples / f"png-{bits}-0.png", profile_data, bits)
    print("5 PNG formats passed pixel, DPI, ICC and chunk checksum verification.")
