#!/usr/bin/env bash
# Sequoia launch smoke test executed inside an isolated VMPal clone or on a
# hosted macOS 15 runner. Never touches a real library: launches with
# -use-temp-store and writes a content-free JSON receipt.
set -euo pipefail
umask 077

hold_seconds="${PORTAVOZ_SMOKE_HOLD_SECONDS:-6}"
app="smoke/Portavoz.app"
out_dir="smoke/out"
app_pid=""

usage() {
  echo "Usage: scripts/vm-sequoia-guest-smoke.sh [--app <path>] [--out <dir>] [--hold-seconds <n>]" >&2
}

refuse_if_release_app() {
  case "$1" in
    "/Applications/Portavoz.app"|"/Applications/Portavoz.app/"*)
      echo "Refusing to operate on the installed release copy at /Applications/Portavoz.app." >&2
      exit 64
      ;;
  esac
}

count_crash_reports() {
  local dir total=0 count=0
  for dir in "$HOME/Library/Logs/DiagnosticReports" "/Library/Logs/DiagnosticReports"; do
    if [[ -d "$dir" && -r "$dir" ]]; then
      count="$(find "$dir" -maxdepth 1 -iname 'portavoz*.ips' 2>/dev/null | wc -l | tr -d ' ')"
      total=$(( total + count ))
    fi
  done
  printf '%s\n' "$total"
}

terminate_app() {
  if [[ -n "${app_pid:-}" ]] && kill -0 "$app_pid" 2>/dev/null; then
    kill -TERM "$app_pid" 2>/dev/null || true
    for _ in {1..50}; do
      kill -0 "$app_pid" 2>/dev/null || break
      sleep 0.1
    done
    if kill -0 "$app_pid" 2>/dev/null; then
      kill -KILL "$app_pid" 2>/dev/null || true
    fi
  fi
  if [[ -n "${app_pid:-}" ]]; then
    wait "$app_pid" 2>/dev/null || true
  fi
  app_pid=""
}

cleanup() {
  local rc=$?
  terminate_app
  exit "$rc"
}

write_receipt() {
  local target="$1"
  if command -v node >/dev/null 2>&1; then
    node -e '
      const fs = require("node:fs");
      const receipt = {
        schemaVersion: 1,
        kind: "sequoia-vm-smoke-receipt",
        status: process.env.SMOKE_STATUS,
        osVersion: process.env.SMOKE_OS_VERSION,
        osBuild: process.env.SMOKE_OS_BUILD,
        arch: process.env.SMOKE_ARCH,
        bundleIdentifier: process.env.SMOKE_BUNDLE_ID,
        shortVersion: process.env.SMOKE_SHORT_VERSION,
        bundleVersion: process.env.SMOKE_BUNDLE_VERSION,
        holdSeconds: Number(process.env.SMOKE_HOLD_SECONDS),
        stayedAlive: process.env.SMOKE_STAYED_ALIVE === "true",
        newCrashReports: Number(process.env.SMOKE_NEW_CRASHES),
      };
      fs.writeFileSync(process.argv[1], JSON.stringify(receipt, null, 2) + "\n");
    ' "$target"
  elif command -v python3 >/dev/null 2>&1; then
    python3 -c '
import json, os, sys
receipt = {
    "schemaVersion": 1,
    "kind": "sequoia-vm-smoke-receipt",
    "status": os.environ["SMOKE_STATUS"],
    "osVersion": os.environ["SMOKE_OS_VERSION"],
    "osBuild": os.environ["SMOKE_OS_BUILD"],
    "arch": os.environ["SMOKE_ARCH"],
    "bundleIdentifier": os.environ["SMOKE_BUNDLE_ID"],
    "shortVersion": os.environ["SMOKE_SHORT_VERSION"],
    "bundleVersion": os.environ["SMOKE_BUNDLE_VERSION"],
    "holdSeconds": int(os.environ["SMOKE_HOLD_SECONDS"]),
    "stayedAlive": os.environ["SMOKE_STAYED_ALIVE"] == "true",
    "newCrashReports": int(os.environ["SMOKE_NEW_CRASHES"]),
}
with open(sys.argv[1], "w", encoding="utf-8") as fh:
    json.dump(receipt, fh, indent=2)
    fh.write("\n")
' "$target"
  else
    echo "Neither node nor python3 is available to write smoke-receipt.json." >&2
    exit 69
  fi
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app)
      [[ $# -ge 2 && -n "$2" ]] || { usage; exit 64; }
      app="$2"
      shift 2
      ;;
    --out)
      [[ $# -ge 2 && -n "$2" ]] || { usage; exit 64; }
      out_dir="$2"
      shift 2
      ;;
    --hold-seconds)
      [[ $# -ge 2 && -n "$2" ]] || { usage; exit 64; }
      hold_seconds="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      usage
      exit 64
      ;;
  esac
done

case "$hold_seconds" in
  0*|''|*[!0-9]*)
    echo "hold-seconds must be a positive integer without leading zeros." >&2
    exit 64
    ;;
esac
if (( 10#$hold_seconds < 1 || 10#$hold_seconds > 120 )); then
  echo "hold-seconds must be within 1...120." >&2
  exit 64
fi
hold_seconds="$(( 10#$hold_seconds ))"

normalized_app="$(printf '%s' "$app" | sed -E 's#/+#/#g; s#/(\./)+#/#g; s#/\.$##; s#/$##')"
refuse_if_release_app "$normalized_app"

if [[ ! -d "$app" ]]; then
  echo "App bundle not found: $app" >&2
  exit 64
fi
app="$(cd "$app" && pwd -P)"
refuse_if_release_app "$app"

if [[ ! -f "$app/Contents/Info.plist" || ! -x "$app/Contents/MacOS/portavoz-app" ]]; then
  echo "Invalid Portavoz app bundle (missing Info.plist or executable): $app" >&2
  exit 64
fi

mkdir -p "$out_dir"

os_version="$(sw_vers -productVersion)"
os_build="$(sw_vers -buildVersion)"
arch="$(uname -m)"

if [[ "$os_version" != 15.* ]]; then
  echo "Expected macOS 15.x Sequoia guest, found $os_version." >&2
  exit 2
fi

xattr -dr com.apple.quarantine -- "$app" 2>/dev/null || true

bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist" 2>/dev/null || echo unknown)"
short_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist" 2>/dev/null || echo unknown)"
bundle_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Contents/Info.plist" 2>/dev/null || echo unknown)"

before_crashes="$(count_crash_reports)"

trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

env -u PORTAVOZ_UI_TEST_DATABASE_PATH "$app/Contents/MacOS/portavoz-app" -use-temp-store >"$out_dir/launch.log" 2>&1 &
app_pid=$!

stayed_alive=true
for ((i = 0; i < hold_seconds; i += 1)); do
  if ! kill -0 "$app_pid" 2>/dev/null; then
    stayed_alive=false
    break
  fi
  sleep 1
done

terminate_app
# Allow ReportCrash a brief window to flush shutdown .ips reports.
sleep 2

after_crashes="$(count_crash_reports)"
new_crashes=$(( after_crashes - before_crashes ))
if (( new_crashes < 0 )); then
  new_crashes=0
fi

status="passed"
if [[ "$stayed_alive" != "true" || "$new_crashes" -gt 0 ]]; then
  status="failed"
fi

SMOKE_STATUS="$status" \
SMOKE_OS_VERSION="$os_version" \
SMOKE_OS_BUILD="$os_build" \
SMOKE_ARCH="$arch" \
SMOKE_BUNDLE_ID="$bundle_id" \
SMOKE_SHORT_VERSION="$short_version" \
SMOKE_BUNDLE_VERSION="$bundle_version" \
SMOKE_HOLD_SECONDS="$hold_seconds" \
SMOKE_STAYED_ALIVE="$stayed_alive" \
SMOKE_NEW_CRASHES="$new_crashes" \
  write_receipt "$out_dir/smoke-receipt.json"

if [[ "$status" != "passed" ]]; then
  echo "Sequoia smoke failed: stayedAlive=$stayed_alive newCrashReports=$new_crashes" >&2
  tail -n 60 "$out_dir/launch.log" >&2 || true
  exit 1
fi
