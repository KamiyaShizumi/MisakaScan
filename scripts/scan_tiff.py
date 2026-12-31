"""Write one continuous TWAIN RGB scan to a standard TIFF or BigTIFF."""

import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import struct
import subprocess
import tempfile
from threading import Event, Thread
import time
import zlib


SCRIPT_DIR = Path(__file__).resolve().parent
BUNDLED = (SCRIPT_DIR / "MisakaScanLauncher.exe").is_file()
ROOT = (Path(os.environ["LOCALAPPDATA"]) / "Misaka Scan" / "Scans" if BUNDLED else
        SCRIPT_DIR.parent / ".agent-work" / "output")
HEADER = struct.Struct("<4siiii")
ICC_LIMIT = 16 * 1024 * 1024
STRIP_TARGET = 1024 * 1024


def exact(source, length):
    data = source.read(length)
    if len(data) != length:
        raise EOFError("The scan ended before all expected pixels arrived.")
    return data


def offsets(values, big):
    return struct.pack(f"<{len(values)}{'Q' if big else 'I'}", *values)


def _lzw_compress_tiff(data: bytes) -> bytes:
    """Pure-Python TIFF 6.0 MSB-first early-change LZW encoder (mirrors macos/core/src/lzw.rs)."""
    CLEAR_CODE = 256
    EOI_CODE = 257
    MAX_CODE_LIMIT = 4094

    out = bytearray()
    bit_buf = 0
    bit_count = 0

    def write_code(code: int, width: int) -> None:
        nonlocal bit_buf, bit_count
        bit_buf = (bit_buf << width) | code
        bit_count += width
        while bit_count >= 8:
            bit_count -= 8
            out.append((bit_buf >> bit_count) & 0xFF)
            bit_buf &= (1 << bit_count) - 1

    code_width = 9
    table = {(i,): i for i in range(256)}
    next_code = 258
    write_code(CLEAR_CODE, code_width)

    if data:
        table_bytes = {bytes((i,)): i for i in range(256)}
        del table
        prefix = data[0:1]
        for b in data[1:]:
            candidate = prefix + bytes((b,))
            if candidate in table_bytes:
                prefix = candidate
            else:
                write_code(table_bytes[prefix], code_width)
                if next_code < MAX_CODE_LIMIT:
                    table_bytes[candidate] = next_code
                    next_code += 1
                    # TIFF early change: bump width one entry earlier than GIF (after increment).
                    if next_code in (512, 1024, 2048):
                        code_width += 1
                else:
                    write_code(CLEAR_CODE, code_width)
                    table_bytes = {bytes((i,)): i for i in range(256)}
                    next_code = 258
                    code_width = 9
                prefix = bytes((b,))
        write_code(table_bytes[prefix], code_width)

    write_code(EOI_CODE, code_width)
    if bit_count > 0:
        out.append((bit_buf << (8 - bit_count)) & 0xFF)
    return bytes(out)


def _normalize_compression(compress: bool, compression):
    if compression is None:
        return "deflate" if compress else "none"
    comp = str(compression).lower()
    if comp not in ("none", "lzw", "deflate"):
        raise ValueError(f"Unsupported TIFF compression: {compression}")
    return comp


def _compression_tag(comp: str) -> int:
    return {"none": 1, "lzw": 5, "deflate": 8}[comp]


def _encode_strip(strip: bytes, comp: str) -> bytes:
    if comp == "deflate":
        return zlib.compress(strip, level=1)
    if comp == "lzw":
        return _lzw_compress_tiff(strip)
    return strip


def write_tiff(source, output, *, compress=False, compression=None, big=False, icc=b""):
    if len(icc) > ICC_LIMIT:
        raise ValueError("The ICC profile is too large.")
    magic, width, height, dpi, depth = HEADER.unpack(exact(source, HEADER.size))
    if magic != b"MSR1" or not 0 < width <= 100_000 or not 0 < height <= 100_000:
        raise ValueError("Invalid scan row stream.")
    if not 50 <= dpi <= 6400 or depth not in (24, 48):
        raise ValueError("Unsupported scan resolution or RGB depth.")
    stride = width * depth // 8
    rows = max(1, STRIP_TARGET // stride)

    def read_strips():
        for start in range(0, height, rows):
            yield exact(source, min(rows, height - start) * stride)
        if source.read(1):
            raise ValueError("Extra bytes after the last scan row.")

    return write_rgb_strips(read_strips(), output, width, height, dpi, depth, rows,
                            compress=compress, compression=compression, big=big, icc=icc)


def write_rgb_strips(source, output, width, height, dpi, depth, rows, *,
                     compress=False, compression=None, big=False, icc=b""):
    comp = _normalize_compression(compress, compression)
    if (len(icc) > ICC_LIMIT or not 0 < min(width, height, rows) or max(width, height) > 100_000 or
            not 1 <= dpi <= 6400 or depth not in (24, 48)):
        raise ValueError("Invalid TIFF strip parameters.")
    stride = width * depth // 8
    strips = (height + rows - 1) // rows
    maximum_strip = rows * stride
    if comp == "deflate":
        # zlib compressBound(), including wrapper overhead for each strip.
        maximum_strip += (maximum_strip >> 12) + (maximum_strip >> 14) + (maximum_strip >> 25) + 13
    elif comp == "lzw":
        maximum_strip = int(maximum_strip * 1.5) + 64
    big = big or maximum_strip * strips + 16 * strips + len(icc) + 4096 >= (1 << 32)
    output.write(b"II" + (b"+\0\x08\0\0\0" + b"\0" * 8 if big else b"*\0" + b"\0" * 4))
    positions, lengths = [], []
    pixels = sha256()
    for index, strip in enumerate(source):
        if index >= strips or len(strip) != min(rows, height - index * rows) * stride:
            raise ValueError("The TIFF strip has an unexpected byte count.")
        pixels.update(strip)
        strip = _encode_strip(strip, comp)
        positions.append(output.tell())
        lengths.append(len(strip))
        output.write(strip)
    if len(positions) != strips:
        raise EOFError("The TIFF stream ended before its final strip.")

    def uint(tag, value):
        return tag, 4, 1, struct.pack("<I", value)

    def short(tag, value):
        return tag, 3, 1, struct.pack("<H", value)

    entries = [
        uint(256, width), uint(257, height),
        (258, 3, 3, struct.pack("<3H", depth // 3, depth // 3, depth // 3)),
        short(259, _compression_tag(comp)), short(262, 2),
        (273, 16 if big else 4, strips, offsets(positions, big)),
        short(274, 1), short(277, 3), uint(278, rows),
        (279, 16 if big else 4, strips, offsets(lengths, big)),
        (282, 5, 1, struct.pack("<II", dpi, 1)),
        (283, 5, 1, struct.pack("<II", dpi, 1)),
        short(284, 1), short(296, 2),
    ]
    if icc:
        entries.append((34675, 7, len(icc), icc))
    write_directory(output, entries, big)
    return {"width": width, "height": height, "dpi": dpi, "bits_per_pixel": depth,
            "strips": strips, "bigtiff": big, "compression": comp,
            "bytes": output.tell(), "pixel_sha256": pixels.hexdigest()}


def write_gray_strips(source, output, width, height, dpi, bits_per_sample, rows, *,
                      compression="none", big=False, icc=b""):
    """Write 1-, 8-, or 16-bit grayscale (BlackIsZero, spp=1) TIFF or BigTIFF strips."""
    comp = _normalize_compression(False, compression)
    if (len(icc) > ICC_LIMIT or not 0 < min(width, height, rows) or max(width, height) > 100_000 or
            not 1 <= dpi <= 6400 or bits_per_sample not in (1, 8, 16)):
        raise ValueError("Invalid grayscale TIFF strip parameters.")
    stride = (width * bits_per_sample + 7) // 8
    strips = (height + rows - 1) // rows
    maximum_strip = rows * stride
    if comp == "deflate":
        maximum_strip += (maximum_strip >> 12) + (maximum_strip >> 14) + (maximum_strip >> 25) + 13
    elif comp == "lzw":
        maximum_strip = int(maximum_strip * 1.5) + 64
    big = big or maximum_strip * strips + 16 * strips + len(icc) + 4096 >= (1 << 32)
    output.write(b"II" + (b"+\0\x08\0\0\0" + b"\0" * 8 if big else b"*\0" + b"\0" * 4))
    positions, lengths = [], []
    pixels = sha256()
    for index, strip in enumerate(source):
        if index >= strips or len(strip) != min(rows, height - index * rows) * stride:
            raise ValueError("The grayscale TIFF strip has an unexpected byte count.")
        pixels.update(strip)
        strip = _encode_strip(strip, comp)
        positions.append(output.tell())
        lengths.append(len(strip))
        output.write(strip)
    if len(positions) != strips:
        raise EOFError("The grayscale TIFF stream ended before its final strip.")

    def uint(tag, value):
        return tag, 4, 1, struct.pack("<I", value)

    def short(tag, value):
        return tag, 3, 1, struct.pack("<H", value)

    entries = [
        uint(256, width), uint(257, height),
        short(258, bits_per_sample),
        short(259, _compression_tag(comp)), short(262, 1),
        (273, 16 if big else 4, strips, offsets(positions, big)),
        short(274, 1), short(277, 1), uint(278, rows),
        (279, 16 if big else 4, strips, offsets(lengths, big)),
        (282, 5, 1, struct.pack("<II", dpi, 1)),
        (283, 5, 1, struct.pack("<II", dpi, 1)),
        short(284, 1), short(296, 2),
    ]
    if icc:
        entries.append((34675, 7, len(icc), icc))
    write_directory(output, entries, big)
    return {"width": width, "height": height, "dpi": dpi, "bits_per_pixel": bits_per_sample,
            "strips": strips, "bigtiff": big, "compression": comp,
            "bytes": output.tell(), "pixel_sha256": pixels.hexdigest()}


def write_directory(output, entries, big):
    inline_size = 8 if big else 4
    encoded = []
    for tag, field, count, data in entries:
        if len(data) > inline_size:
            align(output, inline_size if big else 2)
            value = offsets((output.tell(),), big)
            output.write(data)
        else:
            value = data.ljust(inline_size, b"\0")
        encoded.append(struct.pack("<HHQ" if big else "<HHI", tag, field, count) + value)
    align(output, inline_size if big else 2)
    directory = output.tell()
    output.write(struct.pack("<Q" if big else "<H", len(entries)))
    for entry in encoded:
        output.write(entry)
    output.write(b"\0" * inline_size)
    end = output.tell()
    output.seek(8 if big else 4)
    output.write(offsets((directory,), big))
    output.seek(end)


def align(output, boundary):
    output.write(b"\0" * (-output.tell() % boundary))


def drain_errors(stream, tail):
    while chunk := stream.read1(4096):
        tail[:] = (tail + chunk)[-8192:]


CANCEL_GRACE_SECONDS = 10


def stop_capture(child):
    child.stdin.close()  # EOF requests cancellation and lets TWAIN release the device.
    try:
        child.wait(timeout=CANCEL_GRACE_SECONDS)
    except subprocess.TimeoutExpired:
        child.kill()
        child.wait()


def publish_scan(destination, geometry, *, compress=False, compression=None, big=False, icc=b"", cancel=None):
    root = ROOT.resolve(strict=True)
    folder = destination.parent.resolve(strict=True)
    target = folder / destination.name
    if not folder.is_relative_to(root) or target.suffix.lower() not in (".tif", ".tiff"):
        raise ValueError("Select a TIFF destination inside the project output folder.")
    if target.exists() or target.is_symlink():
        raise FileExistsError(target)
    worker = (SCRIPT_DIR if BUNDLED else root) / "TwainV550.exe"
    command = [str(worker), "capture", *map(str, geometry)]
    errors = bytearray()
    started = time.perf_counter()
    with tempfile.TemporaryDirectory(dir=folder, prefix="scan-") as scratch:
        partial = Path(scratch) / "scan.tiff"
        with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              creationflags=subprocess.CREATE_NO_WINDOW) as child:
            reader = Thread(target=drain_errors, args=(child.stderr, errors), daemon=True)
            reader.start()
            done = Event()

            def request_cancel():
                while not done.wait(.1):
                    if cancel.is_set():
                        stop_capture(child)
                        break

            watcher = Thread(target=request_cancel, daemon=True) if cancel is not None else None
            if watcher is not None:
                watcher.start()
            try:
                with partial.open("xb") as output:
                    report = write_tiff(child.stdout, output, compress=compress, compression=compression, big=big, icc=icc)
                if child.wait() != 0:
                    raise RuntimeError("TWAIN did not close the capture successfully.")
            except (Exception, KeyboardInterrupt) as error:
                child.stdout.close()
                stop_capture(child)
                reader.join()
                if cancel is not None and cancel.is_set():
                    raise InterruptedError("Scan canceled.") from error
                details = errors.decode(errors="replace").strip()
                if details:
                    raise RuntimeError(details) from error
                raise
            finally:
                done.set()
                if watcher is not None:
                    watcher.join()
                reader.join()
        if cancel is not None and cancel.is_set():
            raise InterruptedError("Scan canceled.")
        os.rename(partial, target)  # Windows preserves an existing destination.
    return {**report, "seconds": round(time.perf_counter() - started, 3)}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("dpi", type=int)
    parser.add_argument("depth", type=int, choices=(24, 48))
    parser.add_argument("area", type=float, nargs=4, metavar="INCH")
    parser.add_argument("--deflate", action="store_true")
    parser.add_argument("--compression", choices=("none", "lzw", "deflate"), default=None)
    parser.add_argument("--bigtiff", action="store_true")
    args = parser.parse_args()
    print(json.dumps(publish_scan(args.output, (args.dpi, args.depth, *args.area),
                                  compress=args.deflate, compression=args.compression, big=args.bigtiff)))
