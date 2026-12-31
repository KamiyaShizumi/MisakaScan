#!/usr/bin/env bash
set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "error: verify-macos-on-mac.sh must run on macOS." >&2
  exit 1
fi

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

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
REPORT_DIR="$PROJECT_ROOT/.agent-work/macos-verify-$STAMP"
mkdir -p "$REPORT_DIR"

missing=0
for tool in swift python3 codesign cargo rustc; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "error: missing required tool: $tool (do NOT auto-install without explicit user approval)" | tee -a "$REPORT_DIR/environment.txt" >&2
    missing=1
  fi
done
if (( missing != 0 )); then
  exit 1
fi

echo "==> Recording host environment (CLT-only safe)"
{
  echo "timestamp=$STAMP"
  echo "arch=$(uname -m)"
  echo "cpu=$(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo unknown)"
  echo "developer_dir=$(xcode-select -p 2>/dev/null || echo unknown)"
  sw_vers
  rustc --version
  cargo --version
  swift --version
  python3 --version
} | tee "$REPORT_DIR/environment.txt"

echo "==> Running Rust core unit tests"
(cd "$PROJECT_ROOT/macos/core" && cargo test --offline --locked) | tee "$REPORT_DIR/cargo-test.txt"

echo "==> Building release app, installer, USB probe, and CLT-only self-test"
if [[ -n "$PRIVATE_SPLASH_DIR" ]]; then
  "$SCRIPT_DIR/build-macos.sh" --private-splash-dir "$PRIVATE_SPLASH_DIR" | tee "$REPORT_DIR/build.txt"
else
  "$SCRIPT_DIR/build-macos.sh" | tee "$REPORT_DIR/build.txt"
fi

echo "==> Running CLT-only Swift self-test (no XCTest/Xcode required)"
"$PROJECT_ROOT/.agent-work/macos-build/misaka-mac-selftest" | tee "$REPORT_DIR/selftest.json"

if [[ -n "$PRIVATE_SPLASH_DIR" ]]; then
  echo "==> Private-local splash-only offscreen verification (NO public installer, NO GUI, NO --ica-live)"
  VISUAL_DIR="$REPORT_DIR/visual-captures"
  mkdir -p "$VISUAL_DIR"
  python3 - "$REPORT_DIR" "$VISUAL_DIR" "$PROJECT_ROOT/.agent-work/macos-build/MISAKA Scan.app/Contents/MacOS/MisakaScanApp" <<'PY'
import json, pathlib, subprocess, sys, time

report_dir = pathlib.Path(sys.argv[1])
visual_dir = pathlib.Path(sys.argv[2])
app_bin = sys.argv[3]

cmd = [app_bin, "--visual-capture-dir", str(visual_dir), "--flower", "01-rose"]
t0 = time.monotonic()
proc = subprocess.run(cmd, capture_output=True, text=True, timeout=45)
elapsed = round(time.monotonic() - t0, 3)
if proc.returncode != 0:
    raise SystemExit(f"error: app_visual_capture exited with {proc.returncode} in {elapsed}s:\n{proc.stderr}")
stdout = proc.stdout.strip()
if not stdout:
    raise SystemExit("error: app_visual_capture produced empty stdout")
data = json.loads(stdout)
if data.get("originalSplashLoaded") is not True:
    raise SystemExit(f"error: expected originalSplashLoaded=true, got {data.get('originalSplashLoaded')!r}")
if data.get("originalSplashSHA256") != "5f400af43cc0cd197797b4a6d645b716b699eacdef7fe26c3de79b05285bca4b":
    raise SystemExit(f"error: unexpected originalSplashSHA256: {data.get('originalSplashSHA256')!r}")
(report_dir / "visual-capture-app.json").write_text(stdout + "\n", encoding="utf-8")
rec = {"check": "app_visual_capture_splash_only", "returncode": proc.returncode, "elapsed_sec": elapsed, "stdout_bytes": len(proc.stdout.encode("utf-8")), "json_valid": True}
(report_dir / "cli-exit-timing.json").write_text(json.dumps({"ok": True, "timeout_sec": 45, "checks": [rec]}, indent=2) + "\n", encoding="utf-8")
print(f"PASS app_visual_capture_splash_only: exit=0 elapsed={elapsed}s sha256={data['originalSplashSHA256']}")
PY

  python3 "$SCRIPT_DIR/compare-visual-baseline.py" \
    --mac-dir "$VISUAL_DIR" \
    --out "$REPORT_DIR/visual-parity-summary.json" \
    --splash-only \
    --require-original-splash-sha256 "5f400af43cc0cd197797b4a6d645b716b699eacdef7fe26c3de79b05285bca4b" | tee "$REPORT_DIR/visual-parity-stdout.json"

  echo "==> NOTE: Private-local splash-only mode intentionally skips public installer packaging, GUI launch, and physical V550 --ica-live scans."
  echo "==> Verification artifacts written to: $REPORT_DIR"
  exit 0
fi

echo "==> Building public vendor-free single-entry installer"
"$SCRIPT_DIR/build-macos-installer.sh" --mode public --output "$REPORT_DIR/installer-public" | tee "$REPORT_DIR/installer-build.txt"

echo "==> Running bounded-timeout visual capture & async CLI exit checks (virtualV550 only, NO hardware scan)"
VISUAL_DIR="$REPORT_DIR/visual-captures"
mkdir -p "$VISUAL_DIR"
python3 - "$REPORT_DIR" "$VISUAL_DIR" "$PROJECT_ROOT/.agent-work/macos-build/MISAKA Scan.app/Contents/MacOS/MisakaScanApp" "$REPORT_DIR/installer-public/Install MISAKA Scan.app/Contents/MacOS/MisakaScanInstaller" <<'PY'
import json, pathlib, subprocess, sys, time

report_dir = pathlib.Path(sys.argv[1])
visual_dir = pathlib.Path(sys.argv[2])
app_bin = sys.argv[3]
inst_bin = sys.argv[4]

checks = [
    ("app_visual_capture", [app_bin, "--visual-capture-dir", str(visual_dir), "--flower", "01-rose"], "visual-capture-app.json", 45),
    ("installer_visual_capture", [inst_bin, "--visual-capture-dir", str(visual_dir)], "visual-capture-installer.json", 45),
    ("installer_check_cli", [inst_bin, "--check"], "installer-check.json", 45),
]

records = []
for name, cmd, out_name, timeout_sec in checks:
    t0 = time.monotonic()
    proc = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout_sec)
    elapsed = round(time.monotonic() - t0, 3)
    if proc.returncode != 0:
        raise SystemExit(f"error: {name} exited with {proc.returncode} in {elapsed}s:\n{proc.stderr}")
    stdout = proc.stdout.strip()
    if not stdout:
        raise SystemExit(f"error: {name} produced empty stdout (flush check failed)")
    json.loads(stdout)
    (report_dir / out_name).write_text(stdout + "\n", encoding="utf-8")
    rec = {"check": name, "returncode": proc.returncode, "elapsed_sec": elapsed, "stdout_bytes": len(proc.stdout.encode("utf-8")), "json_valid": True}
    records.append(rec)
    print(f"PASS {name}: exit={proc.returncode} elapsed={elapsed}s stdout={rec['stdout_bytes']} B")

(report_dir / "cli-exit-timing.json").write_text(json.dumps({"ok": True, "timeout_sec": 45, "checks": records}, indent=2) + "\n", encoding="utf-8")
PY

echo "==> Verifying rendered PNG captures (zero Pillow required)"
python3 "$SCRIPT_DIR/compare-visual-baseline.py" \
  --mac-dir "$VISUAL_DIR" \
  --out "$REPORT_DIR/visual-parity-summary.json" | tee "$REPORT_DIR/visual-parity-stdout.json"

if xcrun --find xctest >/dev/null 2>&1; then
  echo "==> Running XCTest suite via swift test"
  (cd "$PROJECT_ROOT/macos/app" && swift test) | tee "$REPORT_DIR/swift-test.txt"
else
  echo "==> Skipping swift test (XCTest not present in CLT-only environment; Xcode not required)" | tee "$REPORT_DIR/swift-test.txt"
fi

echo "==> Running safe read-only USB probe (no driver install, no firmware write)"
PROBE_BIN="$PROJECT_ROOT/.agent-work/macos-build/misaka-v550-probe"
"$PROBE_BIN" --json-out "$REPORT_DIR/v550-probe-readonly.json" || true

echo "==> NOTE: Physical V550 --ica-live scan is intentionally OMITTED by default (do NOT repeat mechanical scans without explicit user re-authorization)."
echo "==> Verification artifacts written to: $REPORT_DIR"
