"""Create a strictly private-local-only tarball of the 11 approved original
Windows `480x200` `splash-115.png` bitmaps for personal macOS trial builds.

Pure Python stdlib (zero Pillow required). Validates PNG signatures, exact
`480x200` IHDR dimensions, rose baseline size/SHA-256, and re-verifies every
member hash inside the resulting tar.gz archive.

IMPORTANT:
- These PNGs contain original project third-party marks (`Enhanced with Epson
  Easy Photo Fix`, Digital ICE badge) and are strictly `private-local-only`.
- NEVER copy this archive or its PNGs into `macos/assets/`, public source
  tarballs, `releases/`, or Git public branches.
"""

from __future__ import annotations

import argparse
from hashlib import sha256
import io
import json
from pathlib import Path
import struct
import tarfile


PROJECT = Path(__file__).resolve().parents[2]
BRANDING_ROOT = PROJECT / "assets" / "branding-review" / "2026-11-20"
VERSION = "0.9.0"
ARCHIVE_NAME = "misaka-scan-approved-splash-115-PRIVATE-LOCAL.tar.gz"
ROOT_FOLDER = "misaka-scan-approved-splash-115-PRIVATE-LOCAL"

FLOWER_THEMES = (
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

EXPECTED_DIMENSIONS = (480, 200)
ROSE_EXPECTED_BYTES = 93011
ROSE_EXPECTED_SHA256 = "5f400af43cc0cd197797b4a6d645b716b699eacdef7fe26c3de79b05285bca4b"


def sha256_bytes(data: bytes) -> str:
    return sha256(data).hexdigest()


def read_png_dimensions(raw: bytes, label: str) -> tuple[int, int]:
    if len(raw) < 24 or raw[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError(f"Not a valid PNG signature: {label}")
    length, chunk_type = struct.unpack_from(">I4s", raw, 8)
    if chunk_type != b"IHDR" or length < 8:
        raise ValueError(f"Missing PNG IHDR header: {label}")
    return struct.unpack_from(">II", raw, 16)


def collect_splash_entries(source_root: Path) -> list[dict]:
    entries: list[dict] = []
    for slug in FLOWER_THEMES:
        src = source_root / slug / "splash-115.png"
        if not src.is_file():
            raise FileNotFoundError(f"Missing approved original splash: {src}")
        raw = src.read_bytes()
        dims = read_png_dimensions(raw, str(src))
        if dims != EXPECTED_DIMENSIONS:
            raise ValueError(f"Unexpected dimensions for {src}: {dims}, expected {EXPECTED_DIMENSIONS}")
        digest = sha256_bytes(raw)
        if slug == "01-rose":
            if len(raw) != ROSE_EXPECTED_BYTES:
                raise ValueError(f"Rose splash byte size mismatch: got {len(raw)}, expected {ROSE_EXPECTED_BYTES}")
            if digest != ROSE_EXPECTED_SHA256:
                raise ValueError(f"Rose splash SHA-256 mismatch: got {digest}, expected {ROSE_EXPECTED_SHA256}")
        entries.append({
            "slug": slug,
            "source_rel": src.relative_to(PROJECT).as_posix() if src.is_relative_to(PROJECT) else src.name,
            "bundle_filename": f"{slug}-splash-115.png",
            "archive_rel": f"OriginalSplash/{slug}-splash-115.png",
            "width": dims[0],
            "height": dims[1],
            "bytes": len(raw),
            "sha256": digest,
            "raw": raw,
        })
    return entries


def build_private_splash_package(output_dir: Path, source_root: Path = BRANDING_ROOT) -> dict:
    output_dir.mkdir(parents=True, exist_ok=True)
    items = collect_splash_entries(source_root)
    archive_path = output_dir / ARCHIVE_NAME

    expected_member_hashes: dict[str, str] = {}
    manifest_files: list[dict] = []

    with tarfile.open(archive_path, mode="w:gz", format=tarfile.PAX_FORMAT) as tf:
        for item in items:
            raw: bytes = item["raw"]
            arcname = f"{ROOT_FOLDER}/{item['archive_rel']}"
            info = tarfile.TarInfo(name=arcname)
            info.size = len(raw)
            info.mtime = 0
            info.uid = 0
            info.gid = 0
            info.uname = "misaka"
            info.gname = "misaka"
            info.mode = 0o644
            tf.addfile(info, io.BytesIO(raw))

            expected_member_hashes[arcname] = item["sha256"]
            manifest_files.append({
                "slug": item["slug"],
                "source_rel": item["source_rel"],
                "bundle_filename": item["bundle_filename"],
                "archive_rel": item["archive_rel"],
                "width": item["width"],
                "height": item["height"],
                "bytes": item["bytes"],
                "sha256": item["sha256"],
            })

    # Re-read every archive member and verify exact byte-for-byte SHA-256.
    with tarfile.open(archive_path, mode="r:gz") as tf:
        seen: dict[str, str] = {}
        for member in tf.getmembers():
            assert member.isfile(), f"Unexpected non-file member: {member.name}"
            extracted = tf.extractfile(member)
            assert extracted is not None
            seen[member.name] = sha256_bytes(extracted.read())
        if seen != expected_member_hashes:
            raise RuntimeError("Private splash archive self-verification SHA-256 mismatch")

    archive_bytes = archive_path.read_bytes()
    archive_sha256 = sha256_bytes(archive_bytes)

    manifest = {
        "schema": "misaka-private-original-splash-manifest-v1",
        "version": VERSION,
        "distribution": "private-local-only",
        "do_not_commit_or_distribute": True,
        "archive": ARCHIVE_NAME,
        "archive_size": len(archive_bytes),
        "archive_sha256": archive_sha256,
        "file_count": len(manifest_files),
        "expected_dimensions": list(EXPECTED_DIMENSIONS),
        "rose_baseline_bytes": ROSE_EXPECTED_BYTES,
        "rose_baseline_sha256": ROSE_EXPECTED_SHA256,
        "note": (
            "Unmodified pre-approved Windows 480x200 splash-115.png assets (11 flower themes) "
            "for user's private local macOS alpha.8 trial ONLY. Contains original project "
            "third-party marks; no public redistribution right is claimed. NEVER copy into "
            "macos/assets/, public source tarballs, releases/, or Git public branches."
        ),
        "files": manifest_files,
    }
    manifest_path = output_dir / "ORIGINAL-SPLASH-MANIFEST.json"
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")

    sha_lines = [
        f"{archive_sha256}  {ARCHIVE_NAME}",
        f"{sha256_bytes(manifest_path.read_bytes())}  ORIGINAL-SPLASH-MANIFEST.json",
    ]
    sums_path = output_dir / "SHA256SUMS.txt"
    sums_path.write_text("\n".join(sha_lines) + "\n", encoding="utf-8")

    readme_text = (
        f"MISAKA Scan - PRIVATE-LOCAL Approved Original Splash Assets ({VERSION})\n"
        f"=====================================================================\n\n"
        f"DISTRIBUTION: PRIVATE-LOCAL-ONLY (DO NOT DISTRIBUTE OR COMMIT)\n\n"
        f"Archive : {ARCHIVE_NAME}\n"
        f"SHA-256 : {archive_sha256}\n"
        f"Files   : {len(manifest_files)} unmodified 480x200 splash-115.png PNGs\n"
        f"Rose    : {ROSE_EXPECTED_BYTES} B, SHA-256 {ROSE_EXPECTED_SHA256}\n\n"
        f"Usage on macOS (ARRAY-V-BASALT, offscreen splash-only check, NO GUI/NO scan):\n"
        f"  shasum -a 256 -c SHA256SUMS.txt\n"
        f"  tar -xzf {ARCHIVE_NAME}\n"
        f"  export PRIVATE_SPLASH_DIR=\"$(pwd)/{ROOT_FOLDER}/OriginalSplash\"\n"
        f"  ./macos/scripts/verify-macos-on-mac.sh --private-splash-dir \"$PRIVATE_SPLASH_DIR\"\n\n"
        f"WARNING: Original splash-115.png images carry original project third-party\n"
        f"marks and are ONLY authorized for personal local trial. Never copy them into\n"
        f"macos/assets/, public source packages, releases/, or Git.\n"
    )
    (output_dir / "README-PRIVATE-LOCAL-SPLASH.txt").write_text(readme_text, encoding="utf-8")
    return manifest


def main() -> None:
    parser = argparse.ArgumentParser(description="Package 11 approved original splash-115.png files (private-local-only)")
    parser.add_argument(
        "--source-dir",
        type=Path,
        default=BRANDING_ROOT,
        help="Path to assets/branding-review/2026-11-20",
    )
    parser.add_argument(
        "--output",
        type=Path,
        default=PROJECT / ".agent-work" / "private-splash-package",
        help="Output directory for private-local splash tarball, manifest, and SHA256SUMS.txt",
    )
    args = parser.parse_args()
    manifest = build_private_splash_package(args.output, source_root=args.source_dir)
    print(
        f"Packaged {manifest['file_count']} original splash PNGs -> {args.output / ARCHIVE_NAME} "
        f"({manifest['archive_size']} B, sha256={manifest['archive_sha256']})"
    )


if __name__ == "__main__":
    main()
