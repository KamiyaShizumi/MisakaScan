"""Cross-verification tests for the macOS Apple Silicon Rust core and Swift bridge.

Runs on Windows (ARRAY-V-ALPINE) and macOS (ARRAY-V-BASALT) using only Python 3,
Pillow, and the offline `misaka-scan-core` Rust crate. Never modifies original
Epson inputs or installs drivers.
"""

from hashlib import sha256
import json
import os
from pathlib import Path
import re
import struct
import subprocess
from tempfile import TemporaryDirectory
import unittest

from PIL import Image


PROJECT = Path(__file__).resolve().parents[1]
CORE_DIR = PROJECT / "macos" / "core"
APP_DIR = PROJECT / "macos" / "app"
MACOS_SCRIPTS = PROJECT / "macos" / "scripts"
LOCAL_FIRMWARE = PROJECT / ".agent-work" / "extracted" / "cab" / "ModUsd.cab" / "esfweb.bin"
KNOWN_FW_SHA256 = "112667671c0c00c1b474901c0c945a5d50c26e817cf356698f8ccb361c32ee31"


def build_cli() -> Path:
    exe_name = "misaka-core-cli.exe" if os.name == "nt" else "misaka-core-cli"
    subprocess.run(
        ["cargo", "build", "--offline", "--bin", "misaka-core-cli"],
        cwd=CORE_DIR,
        check=True,
        capture_output=True,
        text=True,
    )
    cli = CORE_DIR / "target" / "debug" / exe_name
    if not cli.is_file():
        raise FileNotFoundError(f"Expected built CLI at {cli}")
    return cli


def make_synthetic_icc(space: bytes) -> bytes:
    assert len(space) == 4
    buf = bytearray(160)
    buf[0:4] = (160).to_bytes(4, "big")
    buf[16:20] = space
    buf[36:40] = b"acsp"
    buf[128:132] = b"desc"
    return bytes(buf)


def run_cli(cli: Path, *args: str) -> dict:
    proc = subprocess.run([str(cli), *args], check=True, capture_output=True, text=True)
    return json.loads(proc.stdout.strip())


class MacosCoreCrossVerificationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.cli = build_cli()

    def test_png_all_five_formats_pillow_roundtrip(self) -> None:
        with TemporaryDirectory(prefix="misaka-mac-png-") as tmp:
            root = Path(tmp)
            icc_rgb = root / "rgb.icc"
            icc_gray = root / "gray.icc"
            icc_rgb_bytes = make_synthetic_icc(b"RGB ")
            icc_gray_bytes = make_synthetic_icc(b"GRAY")
            icc_rgb.write_bytes(icc_rgb_bytes)
            icc_gray.write_bytes(icc_gray_bytes)

            # 1-bit grayscale (non-multiple-of-8 width 37x19), normal & inverted
            w, h = 37, 19
            rb = (w + 7) // 8
            raw1 = bytearray(rb * h)
            for y in range(h):
                for x in range(w):
                    if ((x * 3 + y * 5) % 7) < 3:
                        raw1[y * rb + x // 8] |= 0x80 >> (x & 7)
            p1_in = root / "g1.raw"
            p1_in.write_bytes(raw1)
            for invert in (False, True):
                out = root / f"g1-{'inv' if invert else 'norm'}.png"
                extra = ["--invert"] if invert else []
                info = run_cli(
                    self.cli, "encode-png",
                    "--input", str(p1_in), "--out", str(out),
                    "--width", str(w), "--height", str(h),
                    "--dpi-x", "300", "--dpi-y", "600",
                    "--format", "gray1", "--icc-file", str(icc_gray), *extra,
                )
                self.assertTrue(info["phys_written"])
                self.assertTrue(info["icc_embedded"])
                with Image.open(out) as img:
                    self.assertEqual(img.mode, "1")
                    self.assertEqual(img.size, (w, h))
                    self.assertEqual(img.info.get("icc_profile"), icc_gray_bytes)
                    dpi = img.info.get("dpi")
                    self.assertIsNotNone(dpi)
                    self.assertAlmostEqual(dpi[0], 300, delta=1.5)
                    self.assertAlmostEqual(dpi[1], 600, delta=1.5)
                    for y in range(h):
                        for x in range(w):
                            bit = (raw1[y * rb + x // 8] >> (7 - (x & 7))) & 1
                            if invert:
                                bit ^= 1
                            self.assertEqual(img.getpixel((x, y)), 255 if bit else 0)

            # 8-bit grayscale
            w8, h8 = 64, 48
            raw8 = bytes(((x * 7 + y * 13) & 0xFF) for y in range(h8) for x in range(w8))
            p8_in = root / "g8.raw"
            p8_in.write_bytes(raw8)
            out8 = root / "g8.png"
            run_cli(
                self.cli, "encode-png",
                "--input", str(p8_in), "--out", str(out8),
                "--width", str(w8), "--height", str(h8),
                "--dpi-x", "300", "--dpi-y", "300",
                "--format", "gray8", "--icc-file", str(icc_gray),
            )
            with Image.open(out8) as img:
                self.assertEqual(img.mode, "L")
                self.assertEqual(img.tobytes(), raw8)
                self.assertEqual(img.info.get("icc_profile"), icc_gray_bytes)

            # 24-bit RGB
            raw_rgb = bytearray()
            for y in range(h8):
                for x in range(w8):
                    raw_rgb.extend([(x * 4) & 0xFF, (y * 5) & 0xFF, ((x ^ y) * 3) & 0xFF])
            prgb_in = root / "rgb8.raw"
            prgb_in.write_bytes(raw_rgb)
            outrgb = root / "rgb8.png"
            run_cli(
                self.cli, "encode-png",
                "--input", str(prgb_in), "--out", str(outrgb),
                "--width", str(w8), "--height", str(h8),
                "--dpi-x", "600", "--dpi-y", "600",
                "--format", "rgb8", "--icc-file", str(icc_rgb),
            )
            with Image.open(outrgb) as img:
                self.assertEqual(img.mode, "RGB")
                self.assertEqual(img.tobytes(), bytes(raw_rgb))
                self.assertEqual(img.info.get("icc_profile"), icc_rgb_bytes)

            # 16-bit grayscale (LE input -> BE PNG)
            raw16 = bytearray()
            for y in range(20):
                for x in range(24):
                    raw16.extend(struct.pack("<H", (x * 1700 + y * 900) & 0xFFFF))
            p16_in = root / "g16.raw"
            p16_in.write_bytes(raw16)
            out16 = root / "g16.png"
            run_cli(
                self.cli, "encode-png",
                "--input", str(p16_in), "--out", str(out16),
                "--width", "24", "--height", "20",
                "--dpi-x", "300", "--dpi-y", "300",
                "--format", "gray16", "--input-le", "--icc-file", str(icc_gray),
            )
            with Image.open(out16) as img:
                self.assertEqual(img.size, (24, 20))
                self.assertEqual(img.info.get("icc_profile"), icc_gray_bytes)
                for y in range(20):
                    for x in range(24):
                        expected = struct.unpack_from("<H", raw16, (y * 24 + x) * 2)[0]
                        self.assertEqual(img.getpixel((x, y)), expected)

            # 48-bit RGB (LE input -> BE PNG, verify chunk integrity & IHDR bit depth 16, color type 2)
            raw48 = bytearray()
            for y in range(16):
                for x in range(16):
                    raw48.extend(struct.pack("<HHH", (x * 3000) & 0xFFFF, (y * 3500) & 0xFFFF, ((x + y) * 1800) & 0xFFFF))
            p48_in = root / "rgb16.raw"
            p48_in.write_bytes(raw48)
            out48 = root / "rgb16.png"
            info48 = run_cli(
                self.cli, "encode-png",
                "--input", str(p48_in), "--out", str(out48),
                "--width", "16", "--height", "16",
                "--dpi-x", "300", "--dpi-y", "300",
                "--format", "rgb16", "--input-le", "--icc-file", str(icc_rgb),
            )
            self.assertTrue(info48["icc_embedded"])
            png_bytes = out48.read_bytes()
            self.assertEqual(png_bytes[:8], b"\x89PNG\r\n\x1a\n")
            self.assertEqual(png_bytes[24], 16)  # bit depth
            self.assertEqual(png_bytes[25], 2)   # RGB color type
            with Image.open(out48) as img:
                img.verify()

    def test_tiff_classic_lzw_deflate_and_bigtiff(self) -> None:
        with TemporaryDirectory(prefix="misaka-mac-tiff-") as tmp:
            root = Path(tmp)
            w, h = 96, 64
            rgb = bytearray()
            for y in range(h):
                for x in range(w):
                    rgb.extend([(x * 3) & 0xFF, (y * 4) & 0xFF, ((x + y) * 2) & 0xFF])
            raw_in = root / "rgb.raw"
            raw_in.write_bytes(rgb)
            expected_sha = sha256(rgb).hexdigest()

            icc_path = root / "rgb.icc"
            icc_bytes = make_synthetic_icc(b"RGB ")
            icc_path.write_bytes(icc_bytes)

            for comp, expected_tag in (("uncompressed", 1), ("lzw", 5), ("deflate", 8)):
                out = root / f"sample-{comp}.tif"
                info = run_cli(
                    self.cli, "encode-tiff",
                    "--input", str(raw_in), "--out", str(out),
                    "--width", str(w), "--height", str(h),
                    "--dpi-x", "300", "--dpi-y", "300",
                    "--bps", "8", "--spp", "3",
                    "--compression", comp, "--icc-file", str(icc_path),
                )
                self.assertEqual(info["compression"], expected_tag)
                self.assertEqual(info["pixel_sha256"], expected_sha)
                self.assertFalse(info["bigtiff"])
                self.assertTrue(info["icc_embedded"])
                with Image.open(out) as img:
                    self.assertEqual(img.mode, "RGB")
                    self.assertEqual(img.tobytes(), bytes(rgb))
                    self.assertEqual(img.tag_v2.get(259), expected_tag)
                    self.assertEqual(img.info.get("icc_profile"), icc_bytes)

            # Forced BigTIFF header verification
            big_out = root / "sample-big.tif"
            big_info = run_cli(
                self.cli, "encode-tiff",
                "--input", str(raw_in), "--out", str(big_out),
                "--width", str(w), "--height", str(h),
                "--dpi-x", "300", "--dpi-y", "300",
                "--bps", "8", "--spp", "3",
                "--compression", "lzw", "--bigtiff",
            )
            self.assertTrue(big_info["bigtiff"])
            hdr = big_out.read_bytes()[:16]
            self.assertEqual(hdr[:2], b"II")
            self.assertEqual(struct.unpack_from("<HH", hdr, 2), (43, 8))

            # 1-bit asymmetric TIFF verification (13x7 non-multiple-of-8 width)
            bw_w, bw_h = 13, 7
            bw_rb = (bw_w + 7) // 8
            bw_raw = bytearray(bw_rb * bw_h)
            for y in range(bw_h):
                for x in range(bw_w):
                    if (x + y * 2) % 3 == 0:
                        bw_raw[y * bw_rb + (x >> 3)] |= 0x80 >> (x & 7)
            bw_in = root / "bw1.raw"
            bw_in.write_bytes(bw_raw)
            bw_out = root / "bw1.tif"
            run_cli(
                self.cli, "encode-tiff",
                "--input", str(bw_in), "--out", str(bw_out),
                "--width", str(bw_w), "--height", str(bw_h),
                "--dpi-x", "150", "--dpi-y", "150",
                "--bps", "1", "--spp", "1", "--compression", "uncompressed",
            )
            with Image.open(bw_out) as img:
                self.assertEqual(img.mode, "1")
                self.assertEqual(img.size, (bw_w, bw_h))
                self.assertEqual(img.tag_v2.get(258), (1,))
                self.assertEqual(img.tag_v2.get(262), 1)
                self.assertEqual(img.tag_v2.get(277), 1)
                for y in range(bw_h):
                    for x in range(bw_w):
                        expected = (bw_raw[y * bw_rb + (x >> 3)] >> (7 - (x & 7))) & 1
                        self.assertEqual(1 if img.getpixel((x, y)) else 0, expected)

    def test_bmp_pillow_roundtrip(self) -> None:
        with TemporaryDirectory(prefix="misaka-mac-bmp-") as tmp:
            root = Path(tmp)
            w, h = 50, 30
            flat = bytearray()
            for y in range(h):
                for x in range(w):
                    flat.extend(((x * 5) & 0xFF, (y * 8) & 0xFF, ((x ^ y) * 7) & 0xFF))
            flat = bytes(flat)
            p_in = root / "rgb.raw"
            p_in.write_bytes(flat)
            out = root / "out.bmp"
            run_cli(
                self.cli, "encode-bmp",
                "--input", str(p_in), "--out", str(out),
                "--width", str(w), "--height", str(h),
                "--dpi-x", "300", "--dpi-y", "300",
                "--format", "rgb8",
            )
            with Image.open(out) as img:
                self.assertEqual(img.mode, "RGB")
                self.assertEqual(img.size, (w, h))
                self.assertEqual(img.tobytes(), flat)

    def test_bounds_and_stitch_demo(self) -> None:
        import math
        with TemporaryDirectory(prefix="misaka-mac-geom-") as tmp:
            root = Path(tmp)
            w, h = 240, 240
            ang = math.radians(5.0)
            ca, sa = math.cos(ang), math.sin(ang)
            buf = bytearray([240] * (w * h * 3))
            for y in range(h):
                for x in range(w):
                    dx, dy = x - 120.0, y - 120.0
                    rx = dx * ca + dy * sa
                    ry = -dx * sa + dy * ca
                    if abs(rx) <= 55 and abs(ry) <= 38:
                        i = (y * w + x) * 3
                        buf[i:i + 3] = bytes((35, 70, 150))
            in_raw = root / "card.raw"
            in_raw.write_bytes(buf)
            deskew_out = root / "deskew.png"
            info = run_cli(
                self.cli, "detect-bounds",
                "--input", str(in_raw), "--width", str(w), "--height", str(h),
                "--dpi-x", "150", "--dpi-y", "150", "--margin-mm", "3.0",
                "--deskew-out", str(deskew_out),
            )
            self.assertTrue(info["found"])
            self.assertAlmostEqual(info["angle_deg"], 5.0, delta=2.0)
            self.assertAlmostEqual(info["actual_margin_mm"], 3.0, delta=0.1)
            self.assertTrue(deskew_out.is_file())

            stitch_out = root / "stitched.tif"
            sinfo = run_cli(self.cli, "stitch-demo", "--out", str(stitch_out))
            self.assertTrue(sinfo["aligned"])
            self.assertEqual((sinfo["dx"], sinfo["dy"]), (3, 0))
            self.assertGreaterEqual(sinfo["peak_ncc"], 0.99)
            with Image.open(stitch_out) as img:
                self.assertEqual(img.size, (200, 120))

    def test_v550_protocol_replay_and_optional_local_firmware(self) -> None:
        replay = run_cli(self.cli, "protocol-replay")
        self.assertTrue(replay["ok"])
        self.assertFalse(replay["before_loaded"])
        self.assertTrue(replay["uploaded"])
        self.assertTrue(replay["after_loaded"])
        # 2 polls in run_safe_diagnostics (busy + ready) + 1 in soft_reset + 1 in abort_active_scan = 4
        self.assertEqual(replay["busy_polls"], 4)
        self.assertEqual(replay["identity_ascii"], "PerfectionV550")
        self.assertEqual(replay["status_9f"], 1)
        self.assertEqual(replay["param_53_len"], 42)
        self.assertFalse(replay["fault_65_fatal"])
        self.assertEqual(replay["button_a1"], 0x11)
        self.assertEqual(replay["rtc_reply"], 0)
        self.assertTrue(replay["reset_loaded"])
        self.assertEqual(replay["abort_wait_ms"], 2000)
        self.assertEqual(replay["abort_reply"], 0)
        self.assertTrue(replay["gate_ok"])
        self.assertTrue(replay["nak_rejected"])
        self.assertTrue(replay["capture_completed"])
        self.assertTrue(replay["rs_prefix_verified"])

        if LOCAL_FIRMWARE.is_file():
            fw = run_cli(self.cli, "verify-firmware", str(LOCAL_FIRMWARE))
            self.assertEqual(fw["total_len"], 65793)
            self.assertEqual(fw["payload_len"], 65537)
            self.assertTrue(fw["magic_ok"])
            self.assertTrue(fw["matches_known_v550_hash"])
            self.assertEqual(fw["sha256"], KNOWN_FW_SHA256)
            self.assertEqual(fw["embedded_last_byte"], 0x65)

    def test_stage_assets_excludes_proprietary_files_and_writes_icns(self) -> None:
        with TemporaryDirectory(prefix="misaka-mac-stage-") as tmp:
            out = Path(tmp) / "staged"
            subprocess.run(
                ["python", "-B", str(MACOS_SCRIPTS / "stage-assets.py"), "--output", str(out)],
                check=True,
                capture_output=True,
            )
            manifest = json.loads((out / "manifest.json").read_text(encoding="utf-8"))
            self.assertEqual(len(manifest["flowers"]), 22)
            self.assertEqual(len(manifest["app_icon"]), 10)
            self.assertEqual(len(manifest["toolbar"]), 3)
            self.assertIsNotNone(manifest["app_icon_128"])
            icns = out / manifest["icns"]["file"]
            raw_icns = icns.read_bytes()
            self.assertEqual(raw_icns[:4], b"icns")
            self.assertEqual(struct.unpack_from(">I", raw_icns, 4)[0], len(raw_icns))
            for row in manifest["flowers"]:
                p = out / row["file"]
                with Image.open(p) as img:
                    self.assertEqual(img.size, (row["width"], row["height"]))
            for row in manifest["app_icon"]:
                p = out / row["file"]
                with Image.open(p) as img:
                    self.assertEqual(img.size, (row["size"], row["size"]))
            all_names = {p.name.lower() for p in out.rglob("*")}
            for forbidden in ("esfweb.bin", "digital-ice-original-badge.bmp", "perv550r.icc", "perv550f.icc"):
                self.assertNotIn(forbidden, all_names)

    def test_bundled_macos_assets_provenance_and_zero_pillow_staging(self) -> None:
        bundled = PROJECT / "macos" / "assets"
        prov_path = bundled / "ASSET-PROVENANCE.json"
        self.assertTrue(prov_path.is_file())
        prov = json.loads(prov_path.read_text(encoding="utf-8"))
        self.assertEqual(len(prov["flowers"]), 22)
        self.assertEqual(len(prov["toolbar"]), 3)
        for row in prov["flowers"]:
            p = bundled / row["file"]
            self.assertTrue(p.is_file(), f"Missing {p}")
            self.assertEqual(sha256(p.read_bytes()).hexdigest(), row["sha256"])
            expected = (144, 112) if "-header-" in row["file"] else (320, 254)
            with Image.open(p) as img:
                self.assertEqual(img.size, expected)
        for row in prov["toolbar"]:
            p = bundled / row["file"]
            self.assertTrue(p.is_file())
            self.assertEqual(sha256(p.read_bytes()).hexdigest(), row["sha256"])
            with Image.open(p) as img:
                self.assertEqual(img.size, (22, 22))
        icns = bundled / prov["icns"]["file"]
        self.assertEqual(sha256(icns.read_bytes()).hexdigest(), prov["icns"]["sha256"])
        icon128 = bundled / prov["app_icon_128"]["file"]
        self.assertEqual(sha256(icon128.read_bytes()).hexdigest(), prov["app_icon_128"]["sha256"])
        with Image.open(icon128) as img:
            self.assertEqual(img.size, (128, 128))
        # Verify zero-Pillow copy path directly
        import sys
        with TemporaryDirectory(prefix="misaka-mac-bundled-copy-") as tmp:
            out = Path(tmp) / "staged"
            code = (
                "import importlib.util; from pathlib import Path; "
                f"spec = importlib.util.spec_from_file_location('stage_mod', {str(MACOS_SCRIPTS / 'stage-assets.py')!r}); "
                "mod = importlib.util.module_from_spec(spec); spec.loader.exec_module(mod); "
                f"m = mod.stage_from_bundled_assets(Path({str(out)!r}), Path({str(bundled)!r})); "
                "assert len(m['flowers']) == 22 and len(m['toolbar']) == 3 and m['fallback_icon_used'] is False"
            )
            subprocess.run([sys.executable, "-B", "-c", code], check=True, capture_output=True, text=True)
            self.assertTrue((out / "AppIcon.icns").is_file())
            self.assertTrue((out / "AppIcon-128.png").is_file())
            self.assertEqual(len(list((out / "Flowers").glob("*.png"))), 22)
            self.assertEqual(len(list((out / "Toolbar").glob("*.png"))), 3)

    def test_source_packager_produces_clean_tarball(self) -> None:
        import tarfile
        with TemporaryDirectory(prefix="misaka-mac-pkg-") as tmp:
            out = Path(tmp) / "pkg"
            subprocess.run(
                ["python", "-B", str(MACOS_SCRIPTS / "package-source.py"), "--output", str(out)],
                check=True,
                capture_output=True,
            )
            manifest = json.loads((out / "PACKAGE-MANIFEST.json").read_text(encoding="utf-8"))
            archive = out / manifest["archive"]
            self.assertTrue(archive.is_file())
            self.assertEqual(sha256(archive.read_bytes()).hexdigest(), manifest["archive_sha256"])
            self.assertTrue((out / "SHA256SUMS.txt").is_file())
            self.assertTrue((out / "README-TRANSFER.txt").is_file())
            with tarfile.open(archive, mode="r:gz") as tf:
                names = [m.name.lower() for m in tf.getmembers()]
                for forbidden in ("esfweb", "v550_escan", "digital-ice", "splash-115", "originalsplash", "00-current", "slides/", ".dll", ".exe", ".cab", ".icc", "/target/", "/.git/"):
                    self.assertFalse(any(forbidden in n for n in names), f"Forbidden entry matching {forbidden}")
                for required in (
                    "macos/scripts/fallback_source_icon.py",
                    "macos/scripts/build-macos-installer.sh",
                    "macos/scripts/compare-visual-baseline.py",
                    "macos/scripts/package-private-splash.py",
                    "macos/assets/asset-provenance.json",
                    "macos/assets/appicon.icns",
                    "macos/assets/appicon-128.png",
                    "macos/assets/flowers/01-rose-header-flower.png",
                    "macos/assets/flowers/01-rose-splash-flower.png",
                    "macos/assets/toolbar/progressive.png",
                    "macos/app/sources/misakascanapp/previewpaneview.swift",
                    "macos/app/sources/misakascanapp/startupsplashview.swift",
                    "macos/app/sources/misakascanapp/visualcapturerunner.swift",
                    "macos/app/sources/misakascannerkit/icabandassembler.swift",
                    "macos/app/sources/misakascannerkit/icafiledecoder.swift",
                    "macos/app/sources/misakascannerkit/icasessioncoordinator.swift",
                    "macos/app/sources/misakascannerkit/installerengine.swift",
                    "macos/app/sources/misakascaninstaller/misakascaninstallerapp.swift",
                    "macos/core/src/band_layout.rs",
                    "macos/core/src/installer_plan.rs",
                ):
                    self.assertTrue(any(n.endswith(required) for n in names), f"Missing required entry {required}")

    def test_ffi_contract_parity_clt_safety_and_ui_hygiene(self) -> None:
        header_path = CORE_DIR / "include" / "misaka_scan_core.h"
        mirror_header_path = APP_DIR / "Sources" / "CMisakaScanCore" / "misaka_scan_core.h"
        header = header_path.read_text(encoding="utf-8")
        self.assertEqual(header, mirror_header_path.read_text(encoding="utf-8"), "C header mirror out of sync")

        ffi_rs = (CORE_DIR / "src" / "ffi.rs").read_text(encoding="utf-8")
        swift_files = list((APP_DIR / "Sources").rglob("*.swift"))
        swift_src = "\n".join(p.read_text(encoding="utf-8") for p in swift_files)

        rust_exports = set(re.findall(r'pub (?:unsafe )?extern "C" fn (misaka_\w+)\s*\(', ffi_rs))
        header_decls = set(re.findall(r'\b(misaka_\w+)\s*\(', header))
        swift_calls = set(re.findall(r'\b(misaka_\w+)\s*\(', swift_src))

        self.assertTrue(rust_exports, "no Rust FFI exports found")
        self.assertEqual(rust_exports, header_decls, f"Rust/Header mismatch: {rust_exports ^ header_decls}")
        usb_header = (APP_DIR / "Sources" / "CIOKitUSB" / "include" / "CIOKitUSB.h").read_text(encoding="utf-8")
        usb_decls = set(re.findall(r'\b(misaka_\w+)\s*\(', usb_header))
        missing = swift_calls - (header_decls | usb_decls)
        self.assertEqual(missing, set(), f"Swift calls undeclared C symbols: {missing}")

        # CLT-only SwiftPM & source regression checks
        pkg_swift = (APP_DIR / "Package.swift").read_text(encoding="utf-8")
        self.assertNotIn('path: "../', pkg_swift)
        self.assertNotIn('path: "../../', pkg_swift)
        self.assertIn("import Combine", (APP_DIR / "Sources" / "MisakaScannerKit" / "ScannerBackend.swift").read_text(encoding="utf-8"))
        self.assertIn("import CoreGraphics", (APP_DIR / "Sources" / "MisakaScannerKit" / "CoreBridge.swift").read_text(encoding="utf-8"))
        self.assertIn("import CoreGraphics", (APP_DIR / "Sources" / "MisakaScanApp" / "MisakaScanApp.swift").read_text(encoding="utf-8"))
        iokit_c = (APP_DIR / "Sources" / "CIOKitUSB" / "CIOKitUSB.c").read_text(encoding="utf-8")
        self.assertNotIn("USBInterfaceOpenSeize", iokit_c)

        # Ensure Phase 1 ESC->RS prefix bugs cannot regress
        for p in [*swift_files, *(CORE_DIR / "src").rglob("*.rs")]:
            txt = p.read_text(encoding="utf-8")
            self.assertNotIn("[0x1B, 0x9F]", txt, f"Wrong ESC prefix for 0x9F in {p}")
            self.assertNotIn("[0x1B, 0xE1]", txt, f"Wrong ESC prefix for 0xE1 in {p}")

        # CLT 27.x safety: zero bare `@State ` in MisakaScanApp or MisakaScanInstaller (must use @MisakaViewState)
        for target_dir in ("MisakaScanApp", "MisakaScanInstaller"):
            for p in (APP_DIR / "Sources" / target_dir).rglob("*.swift"):
                txt = p.read_text(encoding="utf-8")
                self.assertIsNone(re.search(r'@State\b', txt), f"Bare @State found in {p}; use @MisakaViewState")
        self.assertIn('name: "MisakaScanInstaller"', pkg_swift)
        self.assertIn('path: "Sources/MisakaScanInstaller"', pkg_swift)

        # ImageCaptureCore SDK safety: never reference nonexistent .initializing on ICScannerFunctionalUnitState
        for p in swift_files:
            txt = p.read_text(encoding="utf-8")
            self.assertNotIn(".initializing", txt, f"Invalid ICScannerFunctionalUnitState.initializing in {p}")

        # Export path must NEVER use theoretical marquee dimensions
        main_ws = (APP_DIR / "Sources" / "MisakaScanApp" / "MainWorkspaceView.swift").read_text(encoding="utf-8")
        export_idx = main_ws.find("NativeImageExporter.export(")
        self.assertGreater(export_idx, 0)
        export_block = main_ws[export_idx:export_idx + 600]
        self.assertNotIn("pixelDimensions", export_block, "Formal export must use CapturedImage actual dimensions")

        # Basalt c031a54 CLT 27.3 & hardening regression checks
        ica_backend = (APP_DIR / "Sources" / "MisakaScannerKit" / "ImageCaptureBackend.swift").read_text(encoding="utf-8")
        self.assertIn("didEncounterError error: Error?", ica_backend)
        self.assertIn("guard let error else { return }", ica_backend)
        self.assertIn("CGFloat(capture.width)", main_ws)
        self.assertIn("CGFloat(capture.height)", main_ws)
        self.assertIn(".disabled(scanner.isBusy)", main_ws)
        scanner_backend = (APP_DIR / "Sources" / "MisakaScannerKit" / "ScannerBackend.swift").read_text(encoding="utf-8")
        self.assertIn("selectedBackendKind: BackendKind = .imageCapture", scanner_backend)
        self.assertIn("automaticallyDiscoverDevices: Bool = true", scanner_backend)
        self.assertIn("func shutdown()", scanner_backend)
        self.assertIn("func stopDiscovery()", ica_backend)
        self.assertIn("deinit", ica_backend)
        selftest_swift = (APP_DIR / "Sources" / "MisakaMacSelftest" / "main.swift").read_text(encoding="utf-8")
        self.assertIn("ScannerManager(automaticallyDiscoverDevices: false)", selftest_swift)
        self.assertIn("onScanDispatched", selftest_swift)
        self.assertIn("ica_coordinator_cancel_close_retry_cross_session_stale_complete", selftest_swift)
        self.assertIn("ica_coordinator_cancel_close_retry_cross_session_stale_memory_band", selftest_swift)
        self.assertIn("installer_uninstall_preserves_shared_official_ica_driver", selftest_swift)
        file_decoder = (APP_DIR / "Sources" / "MisakaScannerKit" / "ICAFileDecoder.swift").read_text(encoding="utf-8")
        self.assertIn("kCGImagePropertyDepth", file_decoder)
        self.assertIn("inspectContainerMonochromeInfo", file_decoder)
        coord_swift = (APP_DIR / "Sources" / "MisakaScannerKit" / "ICASessionCoordinator.swift").read_text(encoding="utf-8")
        self.assertIn("drainingPreviousScan", coord_swift)
        self.assertIn("recyclingSessionClose", coord_swift)
        self.assertIn("activeTempDirCanonicalPrefix", coord_swift)
        self.assertIn("pendingStaleCompletionCount", coord_swift)
        self.assertIn("sessionEpoch", coord_swift)
        self.assertIn("idleStaleCallbacksSinceLastScan", coord_swift)

        # ART-GUIDELINE G09: no U+00B7 middle dot in Swift UI files
        for p in swift_files:
            txt = p.read_text(encoding="utf-8")
            self.assertNotIn("\u00b7", txt, f"U+00B7 found in {p}")

        # 0.9.0-alpha.6 visual parity regressions (Windows 0.8.6 compact layout)
        self.assertNotIn("NavigationSplitView", main_ws, "MainWorkspaceView must use classic HStack layout, not NavigationSplitView")
        theme_swift = (APP_DIR / "Sources" / "MisakaScanApp" / "ThemeAndAssets.swift").read_text(encoding="utf-8")
        self.assertIn("struct MisakaHeaderBannerView", theme_swift)
        self.assertIn("struct MisakaSplashGraphicView", theme_swift)
        hdr_idx = theme_swift.find("struct MisakaHeaderBannerView")
        spl_idx = theme_swift.find("struct MisakaSplashGraphicView")
        self.assertGreater(hdr_idx, 0)
        self.assertGreater(spl_idx, hdr_idx)
        self.assertNotIn("camera.macro", theme_swift[hdr_idx:spl_idx])
        for rel in (
            "MisakaScanApp/MisakaScanApp.swift",
            "MisakaScanApp/MainWorkspaceView.swift",
            "MisakaScanApp/SplashView.swift",
            "MisakaScanApp/Sheets.swift",
            "MisakaScanInstaller/MisakaScanInstallerApp.swift",
        ):
            self.assertIn(".preferredColorScheme(.light)", (APP_DIR / "Sources" / rel).read_text(encoding="utf-8"), f"Missing forced light mode in {rel}")
        # Ensure no Epson Easy Photo Fix text or Digital ICE badge reference leaks into macOS Swift UI
        for p in swift_files:
            txt = p.read_text(encoding="utf-8")
            self.assertNotIn("Easy Photo Fix", txt, f"Third-party trademark text in {p}")
            self.assertNotIn("digital-ice-original-badge", txt, f"Proprietary badge reference in {p}")

        # 0.9.0-alpha.7 splash/header seam & persistent async CLI exit-gate regressions
        self.assertNotIn("startX: CGFloat = 115", theme_swift, "Abrupt splash scanline startX=115 seam must be removed")
        self.assertNotIn("startX: CGFloat = 54", theme_swift, "Abrupt header scanline startX=54 seam must be removed")
        for rel in (
            "MisakaScanApp/MisakaScanApp.swift",
            "MisakaScanInstaller/MisakaScanInstallerApp.swift",
            "MisakaMacSelftest/main.swift",
        ):
            cli_src = (APP_DIR / "Sources" / rel).read_text(encoding="utf-8")
            self.assertNotIn("== .stopped", cli_src, f"One-shot CFRunLoopStop loop found in {rel}")
            self.assertIn("AsyncCLICompletionGate", cli_src, f"Missing AsyncCLICompletionGate in {rel}")
            self.assertIn("fflush(stdout)", cli_src, f"Missing fflush(stdout) in {rel}")
        self.assertIn("async_cli_gate_persistent_done_flag_survives_missed_cfrunloopstop", selftest_swift)
        self.assertIn("async_cli_gate_bounded_timeout_returns_124", selftest_swift)
        for rel in (
            "MisakaScanApp/VisualCaptureRunner.swift",
            "MisakaScanInstaller/MisakaScanInstallerApp.swift",
        ):
            cap_src = (APP_DIR / "Sources" / rel).read_text(encoding="utf-8")
            self.assertIn("window.isReleasedWhenClosed = false", cap_src, f"Missing NSWindow ARC safety in {rel}")

        # 0.9.0-alpha.8 splash-only original 480x200 splash-115.png isolation & fit regressions
        startup_splash = (APP_DIR / "Sources" / "MisakaScanApp" / "StartupSplashView.swift").read_text(encoding="utf-8")
        self.assertIn("OriginalSplashAssetLoader", startup_splash)
        self.assertIn("aspectRatio(", startup_splash)
        self.assertIn("contentMode: .fit", startup_splash)
        self.assertIn("maxWidth: OriginalSplashAssetLoader.canonicalWidth", startup_splash)
        self.assertIn("maxHeight: OriginalSplashAssetLoader.canonicalHeight", startup_splash)
        self.assertNotIn("scaledToFill", startup_splash)
        self.assertIn("StartupSplashView(flower: flower, zhCN: zhCN)", (APP_DIR / "Sources" / "MisakaScanApp" / "SplashView.swift").read_text(encoding="utf-8"))
        self.assertIn("MisakaSplashGraphicView(flower: flower, zhCN: zhCN)", (APP_DIR / "Sources" / "MisakaScanApp" / "Sheets.swift").read_text(encoding="utf-8"))
        installer_sh = (MACOS_SCRIPTS / "build-macos-installer.sh").read_text(encoding="utf-8")
        self.assertIn("OriginalSplash", installer_sh)
        self.assertIn("private_original_splash_bundled", installer_sh)
        self.assertIn('if [[ "$MODE" == "public" ]]; then', installer_sh)

        # Shell scripts must use LF-only line endings
        for sh in MACOS_SCRIPTS.glob("*.sh"):
            raw = sh.read_bytes()
            self.assertNotIn(b"\r\n", raw, f"CRLF found in {sh}")

        # Verify archived releases/0.9.0-alpha.3-macos checksums
        rel_a3 = PROJECT / "releases" / "0.9.0-alpha.3-macos"
        self.assertTrue((rel_a3 / "SHA256SUMS.txt").is_file())
        for line in (rel_a3 / "SHA256SUMS.txt").read_text(encoding="utf-8").splitlines():
            expected, name = line.split("  ", 1)
            self.assertEqual(sha256((rel_a3 / name).read_bytes()).hexdigest(), expected, f"alpha.3 checksum mismatch: {name}")
        manifest_a3 = json.loads((rel_a3 / "manifest.json").read_text(encoding="utf-8"))
        self.assertEqual(manifest_a3["source_commit"], "c031a54")
        self.assertEqual(manifest_a3["archive_sha256"], "b3edb87c3e5ad279a1be671b9bb98585ef473e2db2176a3250df47543835e49d")

        # No Windows/Epson binaries anywhere inside macos/
        for ext in ("*.dll", "*.exe", "*.cab", "esfweb.bin"):
            hits = list((PROJECT / "macos").rglob(ext))
            hits = [h for h in hits if "target" not in h.parts]
            self.assertEqual(hits, [], f"Forbidden file(s) in macos/: {hits}")

    def test_virtual_1275x1755_bounds_and_band_lifecycle_replay(self) -> None:
        vb = run_cli(
            self.cli, "virtual-bounds",
            "--width", "1275", "--height", "1755", "--dpi", "150", "--margin-mm", "3.0",
        )
        self.assertTrue(vb["found"])
        self.assertEqual((vb["width"], vb["height"], vb["dpi"]), (1275, 1755, 150))
        self.assertAlmostEqual(vb["angle_deg"], 3.5, delta=1.5)
        self.assertGreaterEqual(vb["border_contrast"], 20.0)
        self.assertAlmostEqual(vb["actual_margin_mm"], 3.0, delta=0.05)
        self.assertGreater(vb["deskew_width"], 400)
        self.assertGreater(vb["deskew_height"], 400)

        br = run_cli(self.cli, "band-replay")
        for key in (
            "ok", "padded_rgb8_ok", "be16_rgbx_ok", "truncation_rejected",
            "reused_session", "close_ok", "cancel_ok", "timeout_ok", "disconnect_ok",
        ):
            self.assertTrue(br[key], f"band-replay check failed: {key}")

    def test_stage_assets_fallback_without_pillow(self) -> None:
        import sys
        with TemporaryDirectory(prefix="misaka-mac-nopil-") as tmp:
            out = Path(tmp) / "staged"
            # Verify fallback_source_icon works purely on Python stdlib without Pillow.
            direct_code = (
                "import sys; "
                f"sys.path.insert(0, {str(MACOS_SCRIPTS)!r}); "
                "import importlib.util; "
                "spec = importlib.util.spec_from_file_location('stage_mod', " + repr(str(MACOS_SCRIPTS / "stage-assets.py")) + "); "
                "mod = importlib.util.module_from_spec(spec); "
                "spec.loader.exec_module(mod); "
                "from pathlib import Path; "
                f"out = Path({str(out)!r}); "
                "(out / 'AppIcon.iconset').mkdir(parents=True, exist_ok=True); "
                "import fallback_source_icon; "
                "m = fallback_source_icon.stage_source_only(out, mod.ICONSET_SPECS, mod.ICNS_PNG_TYPES); "
                "assert m['fallback_icon_used'] is True"
            )
            subprocess.run([sys.executable, "-B", "-c", direct_code], check=True, capture_output=True, text=True)
            icns = out / "AppIcon.icns"
            self.assertTrue(icns.is_file())
            raw = icns.read_bytes()
            self.assertEqual(raw[:4], b"icns")
            self.assertEqual(struct.unpack_from(">I", raw, 4)[0], len(raw))
            manifest = json.loads((out / "manifest.json").read_text(encoding="utf-8"))
            self.assertEqual(len(manifest["app_icon"]), 10)
            self.assertTrue(manifest["fallback_icon_used"])

    def test_private_splash_packager_byte_for_byte_identical(self) -> None:
        import tarfile
        branding = PROJECT / "assets" / "branding-review" / "2026-11-20"
        with TemporaryDirectory(prefix="misaka-priv-splash-") as tmp:
            out = Path(tmp) / "splash-pkg"
            subprocess.run(
                ["python", "-B", str(MACOS_SCRIPTS / "package-private-splash.py"), "--output", str(out)],
                check=True,
                capture_output=True,
                text=True,
            )
            manifest = json.loads((out / "ORIGINAL-SPLASH-MANIFEST.json").read_text(encoding="utf-8"))
            self.assertEqual(manifest["distribution"], "private-local-only")
            self.assertTrue(manifest["do_not_commit_or_distribute"])
            self.assertEqual(manifest["file_count"], 11)
            self.assertEqual(manifest["rose_baseline_bytes"], 93011)
            self.assertEqual(
                manifest["rose_baseline_sha256"],
                "5f400af43cc0cd197797b4a6d645b716b699eacdef7fe26c3de79b05285bca4b",
            )
            archive = out / manifest["archive"]
            self.assertEqual(sha256(archive.read_bytes()).hexdigest(), manifest["archive_sha256"])
            for line in (out / "SHA256SUMS.txt").read_text(encoding="utf-8").splitlines():
                exp, name = line.split("  ", 1)
                self.assertEqual(sha256((out / name).read_bytes()).hexdigest(), exp)
            with tarfile.open(archive, mode="r:gz") as tf:
                members = {m.name: tf.extractfile(m).read() for m in tf.getmembers()}
                self.assertEqual(len(members), 11)
                for row in manifest["files"]:
                    src_bytes = (branding / row["slug"] / "splash-115.png").read_bytes()
                    member_name = f"misaka-scan-approved-splash-115-PRIVATE-LOCAL/{row['archive_rel']}"
                    self.assertIn(member_name, members)
                    self.assertEqual(members[member_name], src_bytes)
                    self.assertEqual(sha256(members[member_name]).hexdigest(), row["sha256"])
                    self.assertEqual((row["width"], row["height"]), (480, 200))
            # Verify compare-visual-baseline.py enforces --require-original-splash-sha256
            import importlib.util
            spec = importlib.util.spec_from_file_location("cmp_mod", MACOS_SCRIPTS / "compare-visual-baseline.py")
            cmp_mod = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(cmp_mod)
            fake_dir = Path(tmp) / "fake-mac"
            fake_dir.mkdir()
            rose_png = (branding / "01-rose" / "splash-115.png").read_bytes()
            # Build minimal valid 960x400 PNG? Reuse 480x200 to test mismatch & splash_only flag quickly
            (fake_dir / "mac-01-splash-rose.png").write_bytes(rose_png)
            (fake_dir / "visual-capture-manifest.json").write_text(
                json.dumps({
                    "headerFlowerLoaded": True,
                    "splashFlowerLoaded": True,
                    "appIconLoaded": True,
                    "toolbarIconsLoaded": 3,
                    "hardwareScanPerformed": False,
                    "originalSplashLoaded": True,
                    "originalSplashSHA256": "deadbeef",
                }),
                encoding="utf-8",
            )
            bad = cmp_mod.verify_captures(
                fake_dir,
                splash_only=True,
                require_original_splash_sha256=manifest["rose_baseline_sha256"],
            )
            self.assertFalse(bad["ok"])
            self.assertTrue(any("originalSplashSHA256 mismatch" in e for e in bad["errors"]))


if __name__ == "__main__":
    unittest.main()
