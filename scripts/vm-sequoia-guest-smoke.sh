#!/usr/bin/env bash
# Sequoia launch smoke test executed inside an isolated VMPal clone or on a
# hosted macOS 15 runner. Never touches a real library: launches with
# -use-temp-store and writes a content-free JSON receipt.
set -euo pipefail
umask 077

hold_seconds="${PORTAVOZ_SMOKE_HOLD_SECONDS:-6}"
app="smoke/Portavoz.app"
out_dir="smoke/out"

usage() {
  echo "Usage: scripts/vm-sequoia-guest-smoke.sh [--app <path>] [--out <dir>] [--hold-seconds <n>]" >&2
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
  ''|*[!0-9]*)
    echo "hold-seconds must be a positive integer." >&2
    exit 64
    ;;
esac
if (( hold_seconds < 1 || hold_seconds > 120 )); then
  echo "hold-seconds must be within 1...120." >&2
  exit 64
fi

case "$app" in
  "/Applications/Portavoz.app"|"/Applications/Portavoz.app/"*)
    echo "Refusing to operate on the installed release copy at /Applications/Portavoz.app." >&2
    exit 64
    ;;
esac

if [[ ! -d "$app" ]]; then
  echo "App bundle not found: $app" >&2
  exit 64
fi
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

xattr -dr com.apple.quarantine "$app" 2>/dev/null || true

bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist" 2>/dev/null || echo unknown)"
short_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist" 2>/dev/null || echo unknown)"
bundle_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Contents/Info.plist" 2>/dev/null || echo unknown)"

crash_dir="$HOME/Library/Logs/DiagnosticReports"
before_crashes=0
if [[ -d "$crash_dir" ]]; then
  before_crashes="$(find "$crash_dir" -maxdepth 1 -name 'Portavoz*.ips' | wc -l | tr -d ' ')"
fi

"$app/Contents/MacOS/portavoz-app" -use-temp-store >"$out_dir/launch.log" 2>&1 &
app_pid=$!

stayed_alive=true
for ((i = 0; i < hold_seconds; i += 1)); do
  if ! kill -0 "$app_pid" 2>/dev/null; then
    stayed_alive=false
    break
  fi
  sleep 1
done

if kill -0 "$app_pid" 2>/dev/null; then
  kill -TERM "$app_pid" 2>/dev/null || true
  for _ in {1..50}; do
    kill -0 "$app_pid" 2>/dev/null || break
    sleep 0.1
  done
  if kill -0 "$app_pid" 2>/dev/null; then
    kill -KILL "$app_pid" 2>/dev/null || true
  fi
fi
wait "$app_pid" 2>/dev/null || true

after_crashes=0
if [[ -d "$crash_dir" ]]; then
  after_crashes="$(find "$crash_dir" -maxdepth 1 -name 'Portavoz*.ips' | wc -l | tr -d ' ')"
fi
new_crashes=$(( after_crashes - before_crashes ))
if (( new_crashes < 0 )); then
  new_crashes=0
fi

status="passed"
if [[ "$stayed_alive" != "true" || "$new_crashes" -gt 0 ]]; then
  status="failed"
fi

cat >"$out_dir/smoke-receipt.json" <<EOF
{
  "schemaVersion": 1,
  "kind": "sequoia-vm-smoke-receipt",
  "status": "$status",
  "osVersion": "$os_version",
  "osBuild": "$os_build",
  "arch": "$arch",
  "bundleIdentifier": "$bundle_id",
  "shortVersion": "$short_version",
  "bundleVersion": "$bundle_version",
  "holdSeconds": $hold_seconds,
  "stayedAlive": $stayed_alive,
  "newCrashReports": $new_crashes
}
EOF

if [[ "$status" != "passed" ]]; then
  echo "Sequoia smoke failed: stayedAlive=$stayed_alive newCrashReports=$new_crashes" >&2
  tail -n 60 "$out_dir/launch.log" >&2 || true
  exit 1
fi
