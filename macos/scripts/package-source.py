"""Create a minimal, strictly source-only transfer tarball for macOS (ARRAY-V-BASALT).

Includes ONLY non-proprietary source, headers, scripts, tests, licenses, and macOS docs.
Explicitly excludes Windows executables/DLLs/CABs, firmware (`esfweb.bin`), ICC profiles,
credentials, caches, `.git`, `.agent-work`, `releases`, `slides`, and build outputs.
"""

import argparse
from hashlib import sha256
import io
import json
from pathlib import Path
import subprocess
import tarfile


PROJECT = Path(__file__).resolve().parents[2]
VERSION = "0.9.0"
ARCHIVE_NAME = f"misaka-scan-macos-source-{VERSION}.tar.gz"
ROOT_FOLDER = f"misaka-scan-macos-source-{VERSION}"

EXACT_FILES = (
    "LICENSE",
    "NOTICE.md",
    "NOTICE.en.md",
    "docs/HANDOFF.md",
    "macos/README.md",
    "macos/core/Cargo.toml",
    "macos/core/Cargo.lock",
    "macos/app/Package.swift",
    "macos/scripts/stage-assets.py",
    "macos/scripts/fallback_source_icon.py",
    "macos/scripts/build-macos.sh",
    "macos/scripts/build-macos-installer.sh",
    "macos/scripts/compare-visual-baseline.py",
    "macos/scripts/verify-macos-on-mac.sh",
    "macos/scripts/package-source.py",
    "macos/scripts/package-private-splash.py",
    "tests/test_macos_core.py",
)

GLOB_DIRS = (
    "macos/core/include",
    "macos/core/src",
    "macos/assets",
    "macos/app/Sources",
    "macos/app/Tests",
    "docs/macos",
)

FORBIDDEN_EXTS = {
    ".dll", ".exe", ".cab", ".bin", ".icc", ".icm", ".ds", ".sys",
    ".tmp", ".key", ".pem", ".env", ".enc", ".torrent", ".pyc", ".o", ".a", ".dylib",
}
FORBIDDEN_PARTS = {
    ".git", ".agent-work", "target", ".build", ".swiftpm", ".staged-assets",
    "__pycache__", "releases", "slides",
}
FORBIDDEN_SUBSTRINGS = (
    "v550_escan", "esfweb", "digital-ice", "splash-115", "originalsplash", "credential", "secret", "password", "token",
)


def sha256_bytes(data: bytes) -> str:
    return sha256(data).hexdigest()


def collect_sources() -> list[Path]:
    paths: set[Path] = set()
    for rel in EXACT_FILES:
        p = PROJECT / rel
        if not p.is_file():
            raise FileNotFoundError(f"Required allowlisted file missing: {rel}")
        paths.add(p)
    for rel_dir in GLOB_DIRS:
        base = PROJECT / rel_dir
        if not base.is_dir():
            raise FileNotFoundError(f"Required allowlisted directory missing: {rel_dir}")
        for p in base.rglob("*"):
            if p.is_file():
                paths.add(p)
    return sorted(paths, key=lambda x: x.relative_to(PROJECT).as_posix())


def assert_clean_path(rel_posix: str) -> None:
    lower = rel_posix.lower()
    parts = set(lower.split("/"))
    if parts & FORBIDDEN_PARTS:
        raise ValueError(f"Forbidden directory component in package path: {rel_posix}")
    suffix = Path(lower).suffix
    if suffix in FORBIDDEN_EXTS:
        raise ValueError(f"Forbidden file extension in package path: {rel_posix}")
    for sub in FORBIDDEN_SUBSTRINGS:
        if sub in lower:
            raise ValueError(f"Forbidden substring '{sub}' in package path: {rel_posix}")


def git_info() -> dict:
    repo = str(PROJECT).replace("\\", "/")
    try:
        branch = subprocess.run(
            ["git", "-c", f"safe.directory={repo}", "-C", repo, "rev-parse", "--abbrev-ref", "HEAD"],
            check=True, capture_output=True, text=True,
        ).stdout.strip()
        commit = subprocess.run(
            ["git", "-c", f"safe.directory={repo}", "-C", repo, "rev-parse", "--short", "HEAD"],
            check=True, capture_output=True, text=True,
        ).stdout.strip()
        return {"branch": branch, "commit": commit}
    except Exception:
        return {"branch": "unknown", "commit": "unknown"}


def build_package(output_dir: Path) -> dict:
    output_dir.mkdir(parents=True, exist_ok=True)
    sources = collect_sources()

    archive_path = output_dir / ARCHIVE_NAME
    expected_hashes: dict[str, str] = {}
    file_entries = []

    with tarfile.open(archive_path, mode="w:gz", format=tarfile.PAX_FORMAT) as tf:
        for src in sources:
            rel_posix = src.relative_to(PROJECT).as_posix()
            assert_clean_path(rel_posix)
            raw = src.read_bytes()
            if rel_posix.endswith(".sh"):
                raw = raw.replace(b"\r\n", b"\n")
            arcname = f"{ROOT_FOLDER}/{rel_posix}"
            info = tarfile.TarInfo(name=arcname)
            info.size = len(raw)
            info.mtime = 0
            info.uid = 0
            info.gid = 0
            info.uname = "misaka"
            info.gname = "misaka"
            info.mode = 0o755 if rel_posix.endswith(".sh") else 0o644
            tf.addfile(info, io.BytesIO(raw))

            digest = sha256_bytes(raw)
            expected_hashes[arcname] = digest
            file_entries.append({
                "path": rel_posix,
                "size": len(raw),
                "sha256": digest,
                "mode": oct(info.mode),
            })

    # Verify archive contents by re-reading every member.
    with tarfile.open(archive_path, mode="r:gz") as tf:
        seen = {}
        for member in tf.getmembers():
            assert member.isfile(), f"Unexpected non-file member: {member.name}"
            rel_check = member.name.removeprefix(f"{ROOT_FOLDER}/")
            assert_clean_path(rel_check)
            content = tf.extractfile(member).read()
            seen[member.name] = sha256_bytes(content)
        if seen != expected_hashes:
            raise RuntimeError("Archive self-verification SHA-256 mismatch")

    archive_bytes = archive_path.read_bytes()
    archive_sha256 = sha256_bytes(archive_bytes)
    ginfo = git_info()

    manifest = {
        "schema": "misaka-macos-source-package-v1",
        "version": VERSION,
        "archive": ARCHIVE_NAME,
        "archive_size": len(archive_bytes),
        "archive_sha256": archive_sha256,
        "source_branch": ginfo["branch"],
        "source_base_commit": ginfo["commit"],
        "file_count": len(file_entries),
        "excludes": sorted(FORBIDDEN_PARTS | FORBIDDEN_EXTS | set(FORBIDDEN_SUBSTRINGS)),
        "note": "Minimal source-only package for macOS Apple Silicon CLT-only build/validation. No proprietary binaries, firmware, credentials, caches, or build artifacts.",
        "files": file_entries,
    }
    manifest_path = output_dir / "PACKAGE-MANIFEST.json"
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")

    sha_lines = [
        f"{archive_sha256}  {ARCHIVE_NAME}",
        f"{sha256_bytes(manifest_path.read_bytes())}  PACKAGE-MANIFEST.json",
    ]
    sums_path = output_dir / "SHA256SUMS.txt"
    sums_path.write_text("\n".join(sha_lines) + "\n", encoding="utf-8")

    readme_text = (
        f"MISAKA Scan macOS Apple Silicon - Minimal Source-Only Package ({VERSION})\n"
        f"=====================================================================\n\n"
        f"Archive : {ARCHIVE_NAME}\n"
        f"SHA-256 : {archive_sha256}\n"
        f"Files   : {len(file_entries)}\n"
        f"Branch  : {ginfo['branch']} (base commit {ginfo['commit']})\n\n"
        f"Verify & extract on macOS (ARRAY-V-BASALT, CLT + Swift, no Xcode required):\n"
        f"  shasum -a 256 -c SHA256SUMS.txt\n"
        f"  tar -xzf {ARCHIVE_NAME}\n"
        f"  cd {ROOT_FOLDER}\n"
        f"  ./macos/scripts/verify-macos-on-mac.sh\n\n"
        f"Excluded: Epson proprietary binaries, esfweb.bin firmware, ICC profiles,\n"
        f"original splash bitmaps, credentials, caches, .git, .agent-work, build artifacts.\n"
        f"Note: Does NOT install vendor drivers, modify firmware, reinstall Xcode, or weaken SIP.\n"
    )
    (output_dir / "README-TRANSFER.txt").write_text(readme_text, encoding="utf-8")
    return manifest


def main() -> None:
    parser = argparse.ArgumentParser(description="Build minimal source-only tarball for macOS transfer")
    parser.add_argument(
        "--output",
        type=Path,
        default=PROJECT / ".agent-work" / "macos-source-package",
        help="Output directory for tarball, manifest, and SHA256SUMS.txt",
    )
    args = parser.parse_args()
    manifest = build_package(args.output)
    print(
        f"Packaged {manifest['file_count']} files -> {args.output / ARCHIVE_NAME} "
        f"({manifest['archive_size']} B, sha256={manifest['archive_sha256']})"
    )


if __name__ == "__main__":
    main()
