#!/usr/bin/env bash
set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "error: build-macos-installer.sh must run on macOS (detected $(uname -s))." >&2
  exit 1
fi

MODE="public"
VENDOR_DMG=""
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
OUT_DIR="$PROJECT_ROOT/.agent-work/macos-installer"
BUILD_DIR="$PROJECT_ROOT/.agent-work/macos-build"
VERSION="0.9.0"
BUNDLE_VERSION="0.9.0.10"
EXPECTED_VENDOR_SHA256="3dee4cd767cb069e2dbe84397f91aebd12061a2181f517a59a28efa52ed0b1e2"
OFFICIAL_DOWNLOAD_URL="https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V550-Photo/s/SPT_B11B210201"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode)
      MODE="$2"
      shift 2
      ;;
    --vendor-ica-dmg)
      VENDOR_DMG="$2"
      shift 2
      ;;
    --output)
      OUT_DIR="$2"
      shift 2
      ;;
    *)
      echo "error: unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

if [[ "$MODE" != "public" && "$MODE" != "private-local" ]]; then
  echo "error: --mode must be 'public' or 'private-local' (got '$MODE')" >&2
  exit 2
fi

if [[ "$MODE" == "public" && -n "$VENDOR_DMG" ]]; then
  echo "error: --vendor-ica-dmg is forbidden in public mode (no Epson binaries in public packages)" >&2
  exit 2
fi

if [[ "$MODE" == "private-local" ]]; then
  if [[ -z "$VENDOR_DMG" || ! -f "$VENDOR_DMG" ]]; then
    echo "error: private-local mode requires an existing --vendor-ica-dmg path" >&2
    exit 2
  fi
  ACTUAL_SHA="$(shasum -a 256 "$VENDOR_DMG" | awk '{print tolower($1)}')"
  if [[ "$ACTUAL_SHA" != "$EXPECTED_VENDOR_SHA256" ]]; then
    echo "error: vendor DMG SHA-256 mismatch (got $ACTUAL_SHA, expected $EXPECTED_VENDOR_SHA256)" >&2
    exit 1
  fi
fi

if [[ ! -d "$BUILD_DIR/MISAKA Scan.app" || ! -f "$BUILD_DIR/MisakaScanInstaller" ]]; then
  "$SCRIPT_DIR/build-macos.sh"
fi

SPLASH_BUNDLED="false"
if [[ -d "$BUILD_DIR/MISAKA Scan.app/Contents/Resources/OriginalSplash" ]]; then
  if [[ "$MODE" == "public" ]]; then
    echo "error: OriginalSplash/ detected inside MISAKA Scan.app/Contents/Resources/ while building --mode public. Original splash-115.png assets are strictly private-local-only." >&2
    exit 1
  fi
  SPLASH_BUNDLED="true"
fi

mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd -P)"
INSTALLER_APP="$OUT_DIR/Install MISAKA Scan.app"
rm -rf "$INSTALLER_APP"
mkdir -p \
  "$INSTALLER_APP/Contents/MacOS" \
  "$INSTALLER_APP/Contents/Resources/Payload" \
  "$INSTALLER_APP/Contents/Resources/Flowers"

cp "$BUILD_DIR/MisakaScanInstaller" "$INSTALLER_APP/Contents/MacOS/MisakaScanInstaller"
cp "$BUILD_DIR/MISAKA Scan.app/Contents/Resources/AppIcon.icns" "$INSTALLER_APP/Contents/Resources/AppIcon.icns"
if [[ -f "$BUILD_DIR/MISAKA Scan.app/Contents/Resources/AppIcon-128.png" ]]; then
  cp "$BUILD_DIR/MISAKA Scan.app/Contents/Resources/AppIcon-128.png" "$INSTALLER_APP/Contents/Resources/AppIcon-128.png"
fi
if [[ -f "$BUILD_DIR/MISAKA Scan.app/Contents/Resources/Flowers/01-rose-header-flower.png" ]]; then
  cp "$BUILD_DIR/MISAKA Scan.app/Contents/Resources/Flowers/01-rose-header-flower.png" "$INSTALLER_APP/Contents/Resources/Flowers/01-rose-header-flower.png"
fi
ditto "$BUILD_DIR/MISAKA Scan.app" "$INSTALLER_APP/Contents/Resources/Payload/MISAKA Scan.app"

if [[ "$MODE" == "private-local" ]]; then
  DIST_LABEL="private-local-only"
  VENDOR_REL="Vendor/ESICA_5.8.23.dmg"
  ZIP_NAME="MISAKA-Scan-${VERSION}-macOS-arm64-Installer-PRIVATE-LOCAL.zip"
  mkdir -p "$INSTALLER_APP/Contents/Resources/Vendor"
  # Copy byte-for-byte unmodified & un-resigned official vendor DMG.
  cp "$VENDOR_DMG" "$INSTALLER_APP/Contents/Resources/$VENDOR_REL"
  VENDOR_JSON_FIELD="\"$VENDOR_REL\""
else
  DIST_LABEL="public"
  ZIP_NAME="MISAKA-Scan-${VERSION}-macOS-arm64-Installer.zip"
  VENDOR_JSON_FIELD="null"
fi

cat > "$INSTALLER_APP/Contents/Resources/InstallerManifest.json" <<JSON
{
  "appVersion": "$VERSION",
  "distributionMode": "$DIST_LABEL",
  "bundledAppRelPath": "Payload/MISAKA Scan.app",
  "vendorDmgRelPath": $VENDOR_JSON_FIELD,
  "expectedVendorDmgSHA256": "$EXPECTED_VENDOR_SHA256",
  "officialDownloadURL": "$OFFICIAL_DOWNLOAD_URL",
  "privateOriginalSplashBundled": $SPLASH_BUNDLED
}
JSON

cat > "$INSTALLER_APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleExecutable</key>
  <string>MisakaScanInstaller</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>dev.misakachey.misakascan.installer</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Install MISAKA Scan</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>$VERSION</string>
  <key>CFBundleVersion</key>
  <string>$BUNDLE_VERSION</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST

# Sign only our outer installer bundle; do NOT re-sign or mutate Vendor/ESICA_5.8.23.dmg.
codesign --force --sign - "$INSTALLER_APP/Contents/Resources/Payload/MISAKA Scan.app"
codesign --force --sign - "$INSTALLER_APP"

if [[ "$MODE" == "private-local" ]]; then
  POST_SHA="$(shasum -a 256 "$INSTALLER_APP/Contents/Resources/Vendor/ESICA_5.8.23.dmg" | awk '{print tolower($1)}')"
  if [[ "$POST_SHA" != "$EXPECTED_VENDOR_SHA256" ]]; then
    echo "error: embedded vendor DMG mutated after signing (got $POST_SHA)" >&2
    exit 1
  fi
fi

ZIP_PATH="$OUT_DIR/$ZIP_NAME"
rm -f "$ZIP_PATH"
(cd "$OUT_DIR" && /usr/bin/ditto -c -k --sequesterRsrc --keepParent "Install MISAKA Scan.app" "$ZIP_PATH")

# Verify single top-level entry inside release ZIP.
python3 - "$ZIP_PATH" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as zf:
    tops = {name.split("/", 1)[0] for name in zf.namelist() if not name.startswith("__MACOSX")}
    assert tops == {"Install MISAKA Scan.app"}, f"Expected single entry, got {tops}"
print(f"Verified single-entry ZIP: {tops}")
PY

ZIP_SHA="$(shasum -a 256 "$ZIP_PATH" | awk '{print tolower($1)}')"
ZIP_BYTES="$(wc -c < "$ZIP_PATH" | tr -d ' ')"

cat > "$OUT_DIR/manifest.json" <<JSON
{
  "release_version": "$VERSION",
  "distribution": "$DIST_LABEL",
  "single_entry": "Install MISAKA Scan.app",
  "archive_filename": "$ZIP_NAME",
  "archive_bytes": $ZIP_BYTES,
  "archive_sha256": "$ZIP_SHA",
  "vendor_ica_dmg_bundled": $( [[ "$MODE" == "private-local" ]] && echo "true" || echo "false" ),
  "vendor_ica_dmg_sha256": $( [[ "$MODE" == "private-local" ]] && echo "\"$EXPECTED_VENDOR_SHA256\"" || echo "null" ),
  "private_original_splash_bundled": $SPLASH_BUNDLED
}
JSON

MANIFEST_SHA="$(shasum -a 256 "$OUT_DIR/manifest.json" | awk '{print tolower($1)}')"
printf "%s  %s\n%s  %s\n" "$ZIP_SHA" "$ZIP_NAME" "$MANIFEST_SHA" "manifest.json" > "$OUT_DIR/SHA256SUMS.txt"
echo "Done: $ZIP_PATH ($ZIP_BYTES B, sha256=$ZIP_SHA, distribution=$DIST_LABEL)"
