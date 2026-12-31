"""Verify rendered macOS visual captures without Pillow (pure Python stdlib).

Validates PNG signatures, exact IHDR dimensions, file sizes, SHA-256 digests, and
`visual-capture-manifest.json` asset flags. If Pillow is installed AND
`--windows-baseline-dir` is supplied, also composes side-by-side contact sheets:
- `side-by-side-main.png`
- `side-by-side-splash.png`
"""

from __future__ import annotations

import argparse
from hashlib import sha256
import json
from pathlib import Path
import struct
import sys

try:
    from PIL import Image, ImageDraw
except ModuleNotFoundError as exc:
    if exc.name != "PIL":
        raise
    Image = ImageDraw = None


EXPECTED_CAPTURES = {
    "mac-01-splash-rose.png": (960, 400),
    "mac-02-main-idle.png": (2160, 1480),
    "mac-03-main-preview-virtual.png": (2160, 1480),
    "mac-04-main-busy.png": (2160, 1480),
    "mac-05-save-settings.png": (1000, 840),
    "mac-06-config-dialog.png": (1120, 860),
    "mac-07-about-dialog.png": (960, 720),
    "mac-08-installer.png": (1160, 920),
}


def read_png_dimensions(path: Path) -> tuple[int, int]:
    raw = path.read_bytes()
    if len(raw) < 24 or raw[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError(f"Not a valid PNG signature: {path}")
    length, chunk_type = struct.unpack_from(">I4s", raw, 8)
    if chunk_type != b"IHDR" or length < 8:
        raise ValueError(f"Missing PNG IHDR header: {path}")
    width, height = struct.unpack_from(">II", raw, 16)
    return width, height


def verify_captures(
    mac_dir: Path,
    *,
    splash_only: bool = False,
    require_original_splash_sha256: str | None = None,
) -> dict:
    errors: list[str] = []
    files: dict[str, dict] = {}
    targets = (
        {"mac-01-splash-rose.png": EXPECTED_CAPTURES["mac-01-splash-rose.png"]}
        if splash_only
        else EXPECTED_CAPTURES
    )

    for name, expected_size in targets.items():
        p = mac_dir / name
        if not p.is_file():
            errors.append(f"Missing capture: {name}")
            continue
        size_bytes = p.stat().st_size
        if size_bytes <= 0:
            errors.append(f"Empty capture: {name}")
            continue
        try:
            w, h = read_png_dimensions(p)
        except ValueError as exc:
            errors.append(str(exc))
            continue
        ok_size = (w, h) == expected_size
        if not ok_size:
            errors.append(f"Unexpected dimensions for {name}: got {w}x{h}, expected {expected_size[0]}x{expected_size[1]}")
        files[name] = {
            "width": w,
            "height": h,
            "expected_width": expected_size[0],
            "expected_height": expected_size[1],
            "bytes": size_bytes,
            "sha256": sha256(p.read_bytes()).hexdigest(),
            "dimensions_ok": ok_size,
        }

    manifest_path = mac_dir / "visual-capture-manifest.json"
    manifest = None
    if not manifest_path.is_file():
        errors.append("Missing visual-capture-manifest.json")
    else:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        for key in ("headerFlowerLoaded", "splashFlowerLoaded", "appIconLoaded"):
            if manifest.get(key) is not True:
                errors.append(f"Manifest flag {key} is not true: {manifest.get(key)!r}")
        if int(manifest.get("toolbarIconsLoaded", 0)) < 3:
            errors.append(f"Expected toolbarIconsLoaded >= 3, got {manifest.get('toolbarIconsLoaded')!r}")
        if manifest.get("hardwareScanPerformed") is not False:
            errors.append(f"hardwareScanPerformed must be false, got {manifest.get('hardwareScanPerformed')!r}")
        if require_original_splash_sha256 is not None:
            if manifest.get("originalSplashLoaded") is not True:
                errors.append(f"Expected originalSplashLoaded=true, got {manifest.get('originalSplashLoaded')!r}")
            actual_splash_sha = (manifest.get("originalSplashSHA256") or "").lower()
            if actual_splash_sha != require_original_splash_sha256.lower():
                errors.append(
                    f"originalSplashSHA256 mismatch: got {actual_splash_sha!r}, expected {require_original_splash_sha256.lower()!r}"
                )

    return {
        "schema": "misaka-visual-parity-summary-v1",
        "ok": len(errors) == 0,
        "errors": errors,
        "splash_only": splash_only,
        "capture_count": len(files),
        "expected_count": len(targets),
        "files": files,
        "app_manifest": manifest,
        "side_by_side_generated": [],
    }


def _compose_pair(left_path: Path, right_path: Path, left_label: str, right_label: str, out_path: Path) -> None:
    if Image is None or ImageDraw is None:
        return
    target_h = 740
    with Image.open(left_path) as l_raw, Image.open(right_path) as r_raw:
        l_im = l_raw.convert("RGB")
        r_im = r_raw.convert("RGB")
        l_scale = target_h / max(1, l_im.height)
        r_scale = target_h / max(1, r_im.height)
        l_resized = l_im.resize((max(1, int(round(l_im.width * l_scale))), target_h), Image.Resampling.LANCZOS)
        r_resized = r_im.resize((max(1, int(round(r_im.width * r_scale))), target_h), Image.Resampling.LANCZOS)
    pad = 16
    header_h = 34
    canvas = Image.new("RGB", (l_resized.width + r_resized.width + pad * 3, target_h + header_h + pad * 2), (240, 240, 240))
    draw = ImageDraw.Draw(canvas)
    draw.text((pad, 10), left_label, fill=(26, 26, 26))
    draw.text((pad * 2 + l_resized.width, 10), right_label, fill=(26, 26, 26))
    canvas.paste(l_resized, (pad, header_h + pad))
    canvas.paste(r_resized, (pad * 2 + l_resized.width, header_h + pad))
    canvas.save(out_path, format="PNG", optimize=True)


def main() -> None:
    parser = argparse.ArgumentParser(description="Verify macOS rendered visual captures")
    parser.add_argument("--mac-dir", type=Path, required=True, help="Directory with mac-01..mac-08 PNGs")
    parser.add_argument("--out", type=Path, required=True, help="Output JSON summary path")
    parser.add_argument("--windows-baseline-dir", type=Path, default=None, help="Optional project root containing slides/ and assets/")
    parser.add_argument("--splash-only", action="store_true", help="Verify only mac-01-splash-rose.png (skip mac-02..mac-08)")
    parser.add_argument(
        "--require-original-splash-sha256",
        type=str,
        default=None,
        help="Require manifest originalSplashLoaded=true and matching originalSplashSHA256",
    )
    args = parser.parse_args()

    summary = verify_captures(
        args.mac_dir,
        splash_only=args.splash_only,
        require_original_splash_sha256=args.require_original_splash_sha256,
    )

    if args.windows_baseline_dir and Image is not None:
        win_root = args.windows_baseline_dir
        if not args.splash_only:
            win_main = win_root / "slides" / "slide1.png"
            mac_main = args.mac_dir / "mac-03-main-preview-virtual.png"
            if win_main.is_file() and mac_main.is_file():
                out_main = args.out.parent / "side-by-side-main.png"
                _compose_pair(
                    win_main, mac_main,
                    "Windows MISAKA Scan (Reference slide1.png)",
                    "macOS 0.9.0 (Virtual V550)",
                    out_main,
                )
                summary["side_by_side_generated"].append(out_main.name)

        win_splash = win_root / "assets" / "branding-review" / "2026-11-20" / "01-rose" / "splash-115.png"
        mac_splash = args.mac_dir / "mac-01-splash-rose.png"
        if win_splash.is_file() and mac_splash.is_file():
            out_splash = args.out.parent / "side-by-side-splash.png"
            _compose_pair(
                win_splash, mac_splash,
                "Windows 0.8.6 Rose splash-115.png (480x200)",
                "macOS 0.9.0 Rose Splash (480x200 @2x)",
                out_splash,
            )
            summary["side_by_side_generated"].append(out_splash.name)

    args.out.parent.mkdir(parents=True, exist_ok=True)
    text = json.dumps(summary, indent=2, ensure_ascii=False) + "\n"
    args.out.write_text(text, encoding="utf-8")
    print(text, end="")
    if not summary["ok"]:
        sys.exit(1)


if __name__ == "__main__":
    main()
