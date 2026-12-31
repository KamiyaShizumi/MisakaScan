"""Stage pure self-authored assets for the macOS Apple Silicon app bundle.

Explicitly stages ONLY:
- `AppIcon.iconset` PNGs + pure-Python `AppIcon.icns` (16..512 px chunks) + `AppIcon-128.png`
  (derived from `assets/misaka-scan-setup-icon.png` when present, or copied from
  pre-staged `macos/assets/` on zero-Pillow hosts like Basalt)
- Pure Retina flower motif PNGs (`144x112` header @2x, `320x254` splash @2x) resized from
  the 11 approved pure flower `left-edit.png` files in `assets/branding-review/2026-11-20/`
  (ZERO Epson typography, ZERO Digital ICE badge)
- Self-authored toolbar PNGs (`progressive.png`, `extra-exposure.png`, `multi-exposure.png`)

NEVER copies or stages Epson original splash backgrounds, `digital-ice-original-badge.bmp`,
`00-current/*`, `slides/*`, `V550_EScan_3924_AM.exe`, `ESICA_5.8.23.dmg`, `esfweb.bin`,
ICC profiles, DLLs, CABs, or EXEs.
"""

from __future__ import annotations

import argparse
from hashlib import sha256
from io import BytesIO
import json
from pathlib import Path
import shutil
import struct

try:
    from PIL import Image, ImageDraw, ImageOps
except ModuleNotFoundError as exc:
    if exc.name != "PIL":
        raise
    Image = ImageDraw = ImageOps = None


PROJECT = Path(__file__).resolve().parents[2]
REVIEW_ROOT = PROJECT / "assets" / "branding-review" / "2026-11-20"
ICON_SRC = PROJECT / "assets" / "misaka-scan-setup-icon.png"
BUNDLED_ASSETS = PROJECT / "macos" / "assets"
BUNDLED_PROVENANCE = BUNDLED_ASSETS / "ASSET-PROVENANCE.json"
TOOLBAR_ICONS = ("extra-exposure.png", "multi-exposure.png", "progressive.png")

THEMES = (
    "01-rose",
    "02-lily",
    "03-tulip",
    "04-sunflower",
    "05-hydrangea",
    "06-orchid",
    "07-lotus",
    "08-poppy",
    "09-dahlia",
    "10-lily-of-the-valley",
    "11-cherry-blossom",
)
# Retina @2x logical targets:
#   header motif: 72 x 56 pt -> 144 x 112 px
#   splash motif: 160 x 127 pt -> 320 x 254 px
HEADER_RETINA_SIZE = (144, 112)
SPLASH_RETINA_SIZE = (320, 254)
SPLASH_BOX = (2, 39, 162, 166)   # fallback crop if left-edit.png absent
HEADER_BOX = (0, 0, 50, 40)      # fallback crop if left-edit.png absent

ICONSET_SPECS = (
    ("icon_16x16.png", 16, "1x"),
    ("icon_16x16@2x.png", 32, "2x"),
    ("icon_32x32.png", 32, "1x"),
    ("icon_32x32@2x.png", 64, "2x"),
    ("icon_128x128.png", 128, "1x"),
    ("icon_128x128@2x.png", 256, "2x"),
    ("icon_256x256.png", 256, "1x"),
    ("icon_256x256@2x.png", 512, "2x"),
    ("icon_512x512.png", 512, "1x"),
    ("icon_512x512@2x.png", 1024, "2x"),
)
# Standard macOS ICNS chunk types carrying PNG payloads (16..512 px keeps bundle compact ~170 KiB)
ICNS_PNG_TYPES = (
    (b"icp4", 16),
    (b"icp5", 32),
    (b"icp6", 64),
    (b"ic07", 128),
    (b"ic08", 256),
    (b"ic09", 512),
)
FALLBACK_ICNS_PNG_TYPES = ICNS_PNG_TYPES + ((b"ic10", 1024),)

EXCLUDED_PROPRIETARY = [
    "V550_EScan_3924_AM.exe",
    "ESICA_5.8.23.dmg",
    "esfweb.bin",
    "digital-ice-original-badge.bmp",
    "00-current/*",
    "Enhanced with Epson Easy Photo Fix text",
    "PERV550R.ICC",
    "PERV550F.ICC",
    "slides/slide1.png",
]


def file_sha256(path: Path) -> str:
    return sha256(path.read_bytes()).hexdigest()


def make_fallback_icon(size: int = 1024) -> Image.Image:
    """Original programmatic cobalt scanner glyph for source-only builds without `assets/`."""
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    pad = int(size * 0.10)
    r = int(size * 0.18)
    d.rounded_rectangle((pad, pad, size - pad, size - pad), radius=r, fill=(0x17, 0x17, 0x94, 255))
    bed_l, bed_r = int(size * 0.24), int(size * 0.76)
    bed_t, bed_b = int(size * 0.38), int(size * 0.74)
    d.rounded_rectangle((bed_l, bed_t, bed_r, bed_b), radius=int(size * 0.04), fill=(0xE8, 0xEE, 0xFF, 255))
    lid_t = int(size * 0.22)
    d.rounded_rectangle((bed_l, lid_t, bed_r, int(size * 0.34)), radius=int(size * 0.03), fill=(0x4A, 0x56, 0xC8, 255))
    bar_y = int(size * 0.56)
    d.rectangle(
        (bed_l + int(size * 0.04), bar_y - int(size * 0.02), bed_r - int(size * 0.04), bar_y + int(size * 0.02)),
        fill=(0x17, 0x17, 0x94, 255),
    )
    led_x = int(size * 0.69)
    led_y = int(size * 0.79)
    led_r = max(2, int(size * 0.025))
    d.ellipse((led_x - led_r, led_y - led_r, led_x + led_r, led_y + led_r), fill=(0xF6, 0xC9, 0x45, 255))
    return img


def write_icns(base_rgba: Image.Image, out_path: Path, icns_specs=ICNS_PNG_TYPES) -> None:
    chunks = bytearray()
    for chunk_type, px in icns_specs:
        inner = max(1, int(round(px * 0.86)))
        fitted = ImageOps.contain(base_rgba, (inner, inner), Image.Resampling.LANCZOS)
        canvas = Image.new("RGBA", (px, px), (0, 0, 0, 0))
        canvas.paste(fitted, ((px - fitted.width) // 2, (px - fitted.height) // 2), fitted)
        bio = BytesIO()
        canvas.save(bio, format="PNG", optimize=True)
        payload = bio.getvalue()
        chunks.extend(chunk_type)
        chunks.extend(struct.pack(">I", 8 + len(payload)))
        chunks.extend(payload)
    total_len = 8 + len(chunks)
    header = b"icns" + struct.pack(">I", total_len)
    out_path.write_bytes(header + bytes(chunks))


def _fit_rgba_square(base_rgba: Image.Image, px: int) -> Image.Image:
    inner = max(1, int(round(px * 0.86)))
    fitted = ImageOps.contain(base_rgba, (inner, inner), Image.Resampling.LANCZOS)
    canvas = Image.new("RGBA", (px, px), (0, 0, 0, 0))
    canvas.paste(fitted, ((px - fitted.width) // 2, (px - fitted.height) // 2), fitted)
    return canvas


def stage_from_bundled_assets(output_dir: Path, bundled_dir: Path = BUNDLED_ASSETS) -> dict:
    """Zero-Pillow staging path: copy & SHA-256 verify pre-staged `macos/assets/`."""
    prov_path = bundled_dir / "ASSET-PROVENANCE.json"
    prov = json.loads(prov_path.read_text(encoding="utf-8"))

    flowers_dir = output_dir / "Flowers"
    toolbar_dir = output_dir / "Toolbar"
    iconset_dir = output_dir / "AppIcon.iconset"
    flowers_dir.mkdir(parents=True, exist_ok=True)
    toolbar_dir.mkdir(parents=True, exist_ok=True)
    iconset_dir.mkdir(parents=True, exist_ok=True)

    staged = {
        "flowers": [],
        "app_icon": [],
        "icns": None,
        "app_icon_128": None,
        "toolbar": [],
        "fallback_icon_used": False,
        "source_mode": "bundled-macos-assets",
    }

    for row in prov["flowers"]:
        rel = row["file"]
        src = bundled_dir / rel
        if not src.is_file():
            raise FileNotFoundError(f"Bundled flower asset missing: {src}")
        actual = file_sha256(src)
        if actual != row["sha256"]:
            raise ValueError(f"SHA-256 mismatch for bundled asset {rel}: {actual} != {row['sha256']}")
        dst = output_dir / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, dst)
        staged["flowers"].append(dict(row))

    for row in prov["toolbar"]:
        rel = row["file"]
        src = bundled_dir / rel
        if not src.is_file():
            raise FileNotFoundError(f"Bundled toolbar asset missing: {src}")
        actual = file_sha256(src)
        if actual != row["sha256"]:
            raise ValueError(f"SHA-256 mismatch for bundled toolbar {rel}: {actual} != {row['sha256']}")
        dst = output_dir / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, dst)
        staged["toolbar"].append(dict(row))

    icns_info = prov["icns"]
    icns_src = bundled_dir / icns_info["file"]
    if not icns_src.is_file() or file_sha256(icns_src) != icns_info["sha256"]:
        raise ValueError("Bundled AppIcon.icns missing or SHA-256 mismatch")
    icns_dst = output_dir / icns_info["file"]
    shutil.copy2(icns_src, icns_dst)
    staged["icns"] = dict(icns_info)

    icon128_info = prov["app_icon_128"]
    icon128_src = bundled_dir / icon128_info["file"]
    if not icon128_src.is_file() or file_sha256(icon128_src) != icon128_info["sha256"]:
        raise ValueError("Bundled AppIcon-128.png missing or SHA-256 mismatch")
    icon128_dst = output_dir / icon128_info["file"]
    shutil.copy2(icon128_src, icon128_dst)
    staged["app_icon_128"] = dict(icon128_info)

    manifest = {
        "schema": "misaka-macos-staged-assets-v3",
        "excluded_proprietary": EXCLUDED_PROPRIETARY,
        **staged,
    }
    (output_dir / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    return manifest


def stage_assets(output_dir: Path, allow_missing_assets: bool = False, write_provenance: bool = False) -> dict:
    output_dir.mkdir(parents=True, exist_ok=True)
    flowers_dir = output_dir / "Flowers"
    iconset_dir = output_dir / "AppIcon.iconset"
    toolbar_dir = output_dir / "Toolbar"

    # Reuse verified Mac assets even when the full checkout contains the source artwork.
    if BUNDLED_PROVENANCE.is_file() and not write_provenance and (
        allow_missing_assets or (not REVIEW_ROOT.is_dir() and not ICON_SRC.is_file())
    ):
        return stage_from_bundled_assets(output_dir, BUNDLED_ASSETS)

    flowers_dir.mkdir(parents=True, exist_ok=True)
    toolbar_dir.mkdir(parents=True, exist_ok=True)
    if not write_provenance:
        iconset_dir.mkdir(parents=True, exist_ok=True)

    staged = {
        "flowers": [],
        "app_icon": [],
        "icns": None,
        "app_icon_128": None,
        "toolbar": [],
        "fallback_icon_used": False,
        "source_mode": "alpine-assets",
    }

    if Image is None:
        if not allow_missing_assets or REVIEW_ROOT.is_dir() or ICON_SRC.is_file():
            raise RuntimeError(
                "Install Pillow separately only if regenerating assets from assets/; "
                "source-only builds use pre-staged macos/assets/ or fallback with zero Pillow."
            )
        from fallback_source_icon import stage_source_only
        return stage_source_only(output_dir, ICONSET_SPECS, FALLBACK_ICNS_PNG_TYPES)

    # 1. Pure Retina flower motifs from left-edit.png (1408x1117, ZERO text/badges)
    if REVIEW_ROOT.is_dir():
        for theme in THEMES:
            left_edit = REVIEW_ROOT / theme / "left-edit.png"
            splash_src = REVIEW_ROOT / theme / "splash-115.png"
            header_src = REVIEW_ROOT / theme / "header.png"
            if left_edit.is_file():
                with Image.open(left_edit) as img:
                    rgb = img.convert("RGB")
                    splash_tile = rgb.resize(SPLASH_RETINA_SIZE, Image.Resampling.LANCZOS)
                    header_tile = rgb.resize(HEADER_RETINA_SIZE, Image.Resampling.LANCZOS)
                    src_label = left_edit.relative_to(PROJECT).as_posix()
            elif splash_src.is_file() and header_src.is_file():
                with Image.open(splash_src) as img:
                    if img.size != (480, 200):
                        raise ValueError(f"Unexpected splash size for {theme}: {img.size}")
                    splash_tile = img.convert("RGB").crop(SPLASH_BOX)
                with Image.open(header_src) as img:
                    if img.size != (380, 48):
                        raise ValueError(f"Unexpected header size for {theme}: {img.size}")
                    header_tile = img.convert("RGB").crop(HEADER_BOX)
                src_label = f"{theme}/splash-115.png + header.png"
            else:
                if allow_missing_assets:
                    continue
                raise FileNotFoundError(f"Missing approved flower asset for {theme}")

            out_splash = flowers_dir / f"{theme}-splash-flower.png"
            splash_tile.save(out_splash, format="PNG", optimize=True)
            staged["flowers"].append({
                "file": out_splash.relative_to(output_dir).as_posix(),
                "source": src_label,
                "width": splash_tile.width,
                "height": splash_tile.height,
                "sha256": file_sha256(out_splash),
                "provenance_class": "project-self-authored-prerelease",
            })

            out_header = flowers_dir / f"{theme}-header-flower.png"
            header_tile.save(out_header, format="PNG", optimize=True)
            staged["flowers"].append({
                "file": out_header.relative_to(output_dir).as_posix(),
                "source": src_label,
                "width": header_tile.width,
                "height": header_tile.height,
                "sha256": file_sha256(out_header),
                "provenance_class": "project-self-authored-prerelease",
            })
    elif not allow_missing_assets:
        raise FileNotFoundError(f"Missing approved flower review directory: {REVIEW_ROOT}")

    # 2. macOS AppIcon.icns (16..512 chunks) + AppIcon-128.png (+ AppIcon.iconset when not syncing compact bundle)
    if ICON_SRC.is_file():
        with Image.open(ICON_SRC) as src:
            rgba = src.convert("RGBA")
            bbox = rgba.getchannel("A").getbbox()
            if bbox is None:
                raise ValueError("Source icon is completely transparent")
            base_icon = rgba.crop(bbox)
        icon_source_label = ICON_SRC.relative_to(PROJECT).as_posix()
    elif allow_missing_assets:
        base_icon = make_fallback_icon(1024)
        staged["fallback_icon_used"] = True
        icon_source_label = "programmatic-fallback"
    else:
        raise FileNotFoundError(f"Missing source icon: {ICON_SRC}")

    if not write_provenance:
        for filename, size, scale in ICONSET_SPECS:
            canvas = _fit_rgba_square(base_icon, size)
            out_icon = iconset_dir / filename
            canvas.save(out_icon, format="PNG", optimize=True)
            staged["app_icon"].append({
                "file": out_icon.relative_to(output_dir).as_posix(),
                "size": size,
                "scale": scale,
                "sha256": file_sha256(out_icon),
            })

    icon128_path = output_dir / "AppIcon-128.png"
    _fit_rgba_square(base_icon, 128).save(icon128_path, format="PNG", optimize=True)
    staged["app_icon_128"] = {
        "file": icon128_path.relative_to(output_dir).as_posix(),
        "source": icon_source_label,
        "width": 128,
        "height": 128,
        "bytes": icon128_path.stat().st_size,
        "sha256": file_sha256(icon128_path),
        "provenance_class": "project-self-authored-prerelease",
    }

    icns_path = output_dir / "AppIcon.icns"
    write_icns(base_icon, icns_path, ICNS_PNG_TYPES)
    staged["icns"] = {
        "file": icns_path.relative_to(output_dir).as_posix(),
        "source": icon_source_label,
        "chunk_sizes": [px for _, px in ICNS_PNG_TYPES],
        "bytes": icns_path.stat().st_size,
        "sha256": file_sha256(icns_path),
        "provenance_class": "project-self-authored-prerelease",
    }

    # 3. Self-authored toolbar glyphs
    for name in TOOLBAR_ICONS:
        src = PROJECT / "assets" / name
        if src.is_file():
            dst = toolbar_dir / name
            dst.write_bytes(src.read_bytes())
            with Image.open(src) as tim:
                tw, th = tim.size
            staged["toolbar"].append({
                "file": dst.relative_to(output_dir).as_posix(),
                "source": src.relative_to(PROJECT).as_posix(),
                "width": tw,
                "height": th,
                "sha256": file_sha256(dst),
                "provenance_class": "project-self-authored-prerelease",
            })

    if write_provenance:
        provenance = {
            "schema": "misaka-macos-asset-provenance-v1",
            "provenance_class": "project-self-authored-prerelease",
            "note": (
                "Pre-staged self-authored Retina flower motifs (from pure left-edit.png), "
                "app icon (from misaka-scan-setup-icon.png), and toolbar glyphs. "
                "Contains ZERO Epson typography, Digital ICE badges, or proprietary binaries."
            ),
            "excluded_proprietary": EXCLUDED_PROPRIETARY,
            "flowers": staged["flowers"],
            "toolbar": staged["toolbar"],
            "icns": staged["icns"],
            "app_icon_128": staged["app_icon_128"],
        }
        (output_dir / "ASSET-PROVENANCE.json").write_text(
            json.dumps(provenance, indent=2) + "\n", encoding="utf-8"
        )
    else:
        manifest = {
            "schema": "misaka-macos-staged-assets-v3",
            "excluded_proprietary": EXCLUDED_PROPRIETARY,
            **staged,
        }
        (output_dir / "manifest.json").write_text(
            json.dumps(manifest, indent=2) + "\n", encoding="utf-8"
        )
    return staged


def main() -> None:
    parser = argparse.ArgumentParser(description="Stage self-authored assets for MISAKA Scan macOS")
    parser.add_argument(
        "--output",
        type=Path,
        default=PROJECT / "macos" / ".staged-assets",
        help="Destination staging directory (default: macos/.staged-assets)",
    )
    parser.add_argument(
        "--allow-missing-assets",
        action="store_true",
        help="Use pre-staged macos/assets/ when assets/ is absent, or cobalt fallback if neither exists",
    )
    parser.add_argument(
        "--sync-bundled",
        action="store_true",
        help="Populate tracked macos/assets/ with Retina flower PNGs, toolbar PNGs, AppIcon.icns, AppIcon-128.png, and ASSET-PROVENANCE.json",
    )
    args = parser.parse_args()
    if args.sync_bundled:
        if BUNDLED_ASSETS.exists():
            shutil.rmtree(BUNDLED_ASSETS)
        staged = stage_assets(BUNDLED_ASSETS, allow_missing_assets=False, write_provenance=True)
        total_bytes = sum(p.stat().st_size for p in BUNDLED_ASSETS.rglob("*") if p.is_file())
        print(
            f"Synced macos/assets/: {len(staged['flowers'])} flowers, "
            f"{len(staged['toolbar'])} toolbar icons, "
            f"AppIcon.icns ({staged['icns']['bytes']} B), "
            f"AppIcon-128.png ({staged['app_icon_128']['bytes']} B), "
            f"total {total_bytes} B"
        )
        return
    manifest = stage_assets(args.output, allow_missing_assets=args.allow_missing_assets)
    print(
        f"Staged {len(manifest['flowers'])} flower crops, "
        f"{len(manifest['app_icon'])} AppIcon PNGs, "
        f"AppIcon.icns ({manifest['icns']['bytes']} B, fallback={manifest['fallback_icon_used']}), "
        f"{len(manifest['toolbar'])} toolbar icons -> {args.output}"
    )


if __name__ == "__main__":
    main()
