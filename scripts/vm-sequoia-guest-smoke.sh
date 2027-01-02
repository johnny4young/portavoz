#!/usr/bin/env bash
# Sequoia launch smoke test for a disposable machine: an isolated VMPal clone or
# a hosted macOS 15 runner. Reads smoke/Portavoz.app under the current directory.
# Never touches a real library: launches with -use-temp-store and writes a
# content-free JSON receipt.
set -euo pipefail
umask 077

hold_seconds="${PORTAVOZ_SMOKE_HOLD_SECONDS:-6}"
ready_seconds="${PORTAVOZ_SMOKE_READY_SECONDS:-60}"
expected_commit="${PORTAVOZ_RELEASE_COMMIT:-}"
app="smoke/Portavoz.app"
entitlements="smoke/adhoc.entitlements"
out_dir="smoke/out"
ready_marker="$PWD/$out_dir/services-ready"
if [[ ! -x "$app/Contents/MacOS/portavoz-app" ]]; then
  echo "No packaged app at $PWD/$app." >&2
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

source_commit="$(/usr/libexec/PlistBuddy -c 'Print :PortavozSourceCommit' "$app/Contents/Info.plist" 2>/dev/null || echo unknown)"

if [[ -n "$expected_commit" && "$source_commit" != "$expected_commit" ]]; then
  echo "The app was built from $source_commit, not $expected_commit. Build it again from that commit." >&2
  exit 65
fi

# Library validation rejects the separately ad-hoc-signed Sparkle, so this
# disposable copy takes the exception. An app with a real identity keeps it on.
if grep -q '^Signature=adhoc$' <<<"$(codesign -dv "$app" 2>&1)"; then
  codesign --force --options runtime --sign - --entitlements "$entitlements" "$app"
fi

# Reports are named after the executable (portavoz-app), not the bundle.
count_crash_reports() {
  { find "$HOME/Library/Logs/DiagnosticReports" /Library/Logs/DiagnosticReports \
    -maxdepth 1 -iname 'portavoz*.ips' 2>/dev/null || true; } | wc -l | tr -d ' '
}
before_crashes="$(count_crash_reports)"

rm -f "$ready_marker"
# Without the first option AppKit opens the marker path as a document, with no window.
"$app/Contents/MacOS/portavoz-app" -NSTreatUnknownArgumentsAsOpen NO -ApplePersistenceIgnoreState YES \
  -use-temp-store --services-ready-probe "$ready_marker" >"$out_dir/launch.log" 2>&1 &
app_pid=$!

# The database recovery view also keeps the process alive, so wait for the marker.
services_ready=false
for ((i = 0; i < ready_seconds; i += 1)); do
  if [[ -f "$ready_marker" && "$(cat "$ready_marker")" == "portavoz-services-ready-v1" ]]; then
    services_ready=true
    break
  fi
  kill -0 "$app_pid" 2>/dev/null || break
  sleep 1
done

stayed_alive=true
for ((i = 0; i < hold_seconds; i += 1)); do
  sleep 1
  if ! kill -0 "$app_pid" 2>/dev/null; then
    stayed_alive=false
    break
  fi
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

# ReportCrash writes the report after the process is gone.
sleep 2
after_crashes="$(count_crash_reports)"
new_crashes=$(( after_crashes - before_crashes ))
if (( new_crashes < 0 )); then
  new_crashes=0
fi

status="passed"
if [[ "$services_ready" != "true" || "$stayed_alive" != "true" || "$new_crashes" -gt 0 ]]; then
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
  "sourceCommit": "$source_commit",
  "servicesReady": $services_ready,
  "holdSeconds": $hold_seconds,
  "stayedAlive": $stayed_alive,
  "newCrashReports": $new_crashes
}
EOF

if [[ "$status" != "passed" ]]; then
  echo "Sequoia smoke failed: servicesReady=$services_ready stayedAlive=$stayed_alive newCrashReports=$new_crashes" >&2
  tail -n 60 "$out_dir/launch.log" >&2 || true
  exit 1
fi
