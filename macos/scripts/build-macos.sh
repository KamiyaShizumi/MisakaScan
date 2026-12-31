#!/usr/bin/env bash
set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "error: build-macos.sh must run on macOS (detected $(uname -s))." >&2
  exit 1
fi

ARCH="$(uname -m)"
if [[ "$ARCH" != "arm64" ]]; then
  echo "warning: expected arm64 Apple Silicon host, detected $ARCH" >&2
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
CORE_DIR="$PROJECT_ROOT/macos/core"
APP_DIR="$PROJECT_ROOT/macos/app"
STAGED_DIR="$PROJECT_ROOT/macos/.staged-assets"
OUT_DIR="$PROJECT_ROOT/.agent-work/macos-build"
APP_BUNDLE="$OUT_DIR/MISAKA Scan.app"
PRIVATE_SPLASH_DIR=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --private-splash-dir)
      PRIVATE_SPLASH_DIR="$2"
      shift 2
      ;;
    *)
      echo "error: unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

if [[ -n "$PRIVATE_SPLASH_DIR" && ! -d "$PRIVATE_SPLASH_DIR" ]]; then
  echo "error: --private-splash-dir does not exist: $PRIVATE_SPLASH_DIR" >&2
  exit 2
fi

for tool in swift python3 codesign; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "error: missing required macOS/CLT tool: $tool (do not auto-install without user approval)" >&2
    exit 1
  fi
done
for tool in cargo rustc; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "error: missing Rust tool: $tool (required to compile misaka-scan-core; do not auto-install without user approval)" >&2
    exit 1
  fi
done

echo "==> Syncing C header mirror into SwiftPM package"
cp "$CORE_DIR/include/misaka_scan_core.h" "$APP_DIR/Sources/CMisakaScanCore/misaka_scan_core.h"

echo "==> Building misaka-scan-core (Rust staticlib, release, offline)"
(cd "$CORE_DIR" && cargo build --lib --release --locked --offline)

echo "==> Staging self-authored assets (source-only safe, zero Pillow required)"
rm -rf "$STAGED_DIR"
python3 "$SCRIPT_DIR/stage-assets.py" --output "$STAGED_DIR" --allow-missing-assets

echo "==> Building MisakaScanApp, MisakaScanInstaller, misaka-v550-probe, and misaka-mac-selftest (SwiftPM release)"
(cd "$APP_DIR" && swift build -j 2 -c release --arch arm64 -Xlinker "-L$CORE_DIR/target/release")

SWIFT_BIN_DIR="$(cd "$APP_DIR" && swift build -j 2 -c release --arch arm64 -Xlinker "-L$CORE_DIR/target/release" --show-bin-path)"

echo "==> Assembling $APP_BUNDLE"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources/Flowers" "$APP_BUNDLE/Contents/Resources/Toolbar"
cp "$SWIFT_BIN_DIR/MisakaScanApp" "$APP_BUNDLE/Contents/MacOS/MisakaScanApp"
cp "$SWIFT_BIN_DIR/MisakaScanInstaller" "$OUT_DIR/MisakaScanInstaller"
cp "$SWIFT_BIN_DIR/misaka-v550-probe" "$OUT_DIR/misaka-v550-probe"
cp "$SWIFT_BIN_DIR/misaka-mac-selftest" "$OUT_DIR/misaka-mac-selftest"
cp "$STAGED_DIR/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
if [[ -f "$STAGED_DIR/AppIcon-128.png" ]]; then
  cp "$STAGED_DIR/AppIcon-128.png" "$APP_BUNDLE/Contents/Resources/AppIcon-128.png"
fi

shopt -s nullglob
flower_files=("$STAGED_DIR/Flowers/"*.png)
if (( ${#flower_files[@]} > 0 )); then
  cp "${flower_files[@]}" "$APP_BUNDLE/Contents/Resources/Flowers/"
fi
toolbar_files=("$STAGED_DIR/Toolbar/"*.png)
if (( ${#toolbar_files[@]} > 0 )); then
  cp "${toolbar_files[@]}" "$APP_BUNDLE/Contents/Resources/Toolbar/"
fi
shopt -u nullglob

# Optional private-local-only unmodified Windows 480x200 splash-115.png staging.
# Public vendor-free builds leave --private-splash-dir empty so OriginalSplash/ is absent.
if [[ -n "$PRIVATE_SPLASH_DIR" ]]; then
  echo "==> Staging private-local unmodified original 480x200 splash-115.png assets (11 themes)"
  rm -rf "$APP_BUNDLE/Contents/Resources/OriginalSplash"
  mkdir -p "$APP_BUNDLE/Contents/Resources/OriginalSplash"
  python3 - "$PRIVATE_SPLASH_DIR" "$APP_BUNDLE/Contents/Resources/OriginalSplash" <<'PY'
from hashlib import sha256
import pathlib, shutil, struct, sys

src_dir = pathlib.Path(sys.argv[1])
dst_dir = pathlib.Path(sys.argv[2])

expected = {
    "01-rose": (93011, "5f400af43cc0cd197797b4a6d645b716b699eacdef7fe26c3de79b05285bca4b"),
    "02-lily": (93526, "2dcaf4a55b36886b28483d4d65fcde6a8efcd28031d438ab6b726490eb1eb083"),
    "03-tulip": (93844, "02359cd67402b54385696ba1da598c6e67831a64d2630089379b2e6f9fca19a9"),
    "04-sunflower": (95429, "262477aa45046d4215b2db2ab0eba17c6191f9970ce8aac05bc580ba375aa2f6"),
    "05-hydrangea": (95608, "f7bbd37a797114e2f3d67e0f610f1d07da96089875e7c4dba270749e054accb2"),
    "06-orchid": (93920, "99885db9d690f8c192c2aee19db3c0d681d01a4e43d7cda2bc405d32e13091d2"),
    "07-lotus": (94044, "caada917324379ca757f58696c75410099376a73166916ec6bd9a58de4172f65"),
    "08-poppy": (93704, "01900c276d453acacc74d21e0fcc51e56552b24bbfd72011c73abe228c2ade85"),
    "09-dahlia": (95442, "c7dc02120940b39dcaca6d2847d95a89a0a9071d90dfc7ab40ab7677eb6c4627"),
    "10-lily-of-the-valley": (95125, "608099d3eb2f7789ec5c304e428f0104ad77f653a8bbe012943d1baf177550de"),
    "11-cherry-blossom": (95212, "e94b28584ec8f4bf7ed97765633f11d3b81d9ecc04518cdb3ccb01b90b8a5d47"),
}

for slug, (exp_size, exp_sha) in expected.items():
    fname = f"{slug}-splash-115.png"
    src = src_dir / fname
    if not src.is_file():
        src = src_dir / slug / "splash-115.png"
    if not src.is_file():
        raise SystemExit(f"error: missing private original splash for {slug} in {src_dir}")
    raw = src.read_bytes()
    if len(raw) < 24 or raw[:8] != b"\x89PNG\r\n\x1a\n":
        raise SystemExit(f"error: invalid PNG signature for {src}")
    w, h = struct.unpack_from(">II", raw, 16)
    if (w, h) != (480, 200):
        raise SystemExit(f"error: expected 480x200 for {src}, got {w}x{h}")
    digest = sha256(raw).hexdigest()
    if len(raw) != exp_size or digest != exp_sha:
        raise SystemExit(f"error: SHA/size mismatch for {slug}: got {len(raw)} B / {digest}, expected {exp_size} B / {exp_sha}")
    dst = dst_dir / fname
    shutil.copyfile(src, dst)
    dst_sha = sha256(dst.read_bytes()).hexdigest()
    if dst_sha != exp_sha:
        raise SystemExit(f"error: copied splash SHA mismatch for {dst}")

print(f"Verified and copied {len(expected)}/11 unmodified original splash-115.png assets.")
PY
fi

# Fail-fast guard when bundled pre-staged assets exist.
if [[ -d "$PROJECT_ROOT/macos/assets/Flowers" ]]; then
  copied_flowers=( "$APP_BUNDLE/Contents/Resources/Flowers/"*.png )
  copied_toolbar=( "$APP_BUNDLE/Contents/Resources/Toolbar/"*.png )
  if (( ${#copied_flowers[@]} < 22 )); then
    echo "error: expected 22 flower PNGs in app bundle, found ${#copied_flowers[@]}" >&2
    exit 1
  fi
  if (( ${#copied_toolbar[@]} < 3 )); then
    echo "error: expected 3 toolbar PNGs in app bundle, found ${#copied_toolbar[@]}" >&2
    exit 1
  fi
fi

cat > "$APP_BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleExecutable</key>
  <string>MisakaScanApp</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>dev.misakachey.misakascan</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>MISAKA Scan</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.9.0</string>
  <key>CFBundleVersion</key>
  <string>0.9.0.10</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSHumanReadableCopyright</key>
  <string>Copyright 2026 KamiyaShizumi (aka MisakaChey). MIT applies to original code only.</string>
</dict>
</plist>
PLIST

echo "==> Applying local ad-hoc code signature (no SIP/kext changes)"
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --force --sign - "$OUT_DIR/MisakaScanInstaller"
codesign --force --sign - "$OUT_DIR/misaka-v550-probe"
codesign --force --sign - "$OUT_DIR/misaka-mac-selftest"

echo "==> SHA-256 summary"
shasum -a 256 "$APP_BUNDLE/Contents/MacOS/MisakaScanApp" "$OUT_DIR/MisakaScanInstaller" "$OUT_DIR/misaka-v550-probe" "$OUT_DIR/misaka-mac-selftest"
echo "Done: $APP_BUNDLE"
