#!/usr/bin/env bash
# Run a disposable macOS 15 Sequoia app smoke test using an existing VMPal
# golden VM via instant APFS Copy-on-Write clone (zero extra persistent SSD).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
umask 077

app_path="${PORTAVOZ_SEQUOIA_APP:-$ROOT/dist/Portavoz.app}"
vm_name="${PORTAVOZ_SEQUOIA_VM:-macos15-sequoia}"
out_dir="${PORTAVOZ_SEQUOIA_OUT:-$ROOT/dist/sequoia-smoke}"
timeout="${PORTAVOZ_SEQUOIA_TIMEOUT:-5m}"
hold_seconds="${PORTAVOZ_SEQUOIA_HOLD_SECONDS:-6}"
guest_script="$ROOT/scripts/vm-sequoia-guest-smoke.sh"

usage() {
  echo "Usage: scripts/run-vm-sequoia-smoke.sh [--app <path>] [--vm <name>] [--output <dir>] [--timeout <dur>] [--hold-seconds <n>]" >&2
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app)
      [[ $# -ge 2 && -n "$2" ]] || { usage; exit 64; }
      app_path="$2"
      shift 2
      ;;
    --vm)
      [[ $# -ge 2 && -n "$2" ]] || { usage; exit 64; }
      vm_name="$2"
      shift 2
      ;;
    --output)
      [[ $# -ge 2 && -n "$2" ]] || { usage; exit 64; }
      out_dir="$2"
      shift 2
      ;;
    --timeout)
      [[ $# -ge 2 && -n "$2" ]] || { usage; exit 64; }
      timeout="$2"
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
    echo "PORTAVOZ_SEQUOIA_HOLD_SECONDS must be a positive integer." >&2
    exit 64
    ;;
esac
if (( hold_seconds < 1 || hold_seconds > 120 )); then
  echo "PORTAVOZ_SEQUOIA_HOLD_SECONDS must be within 1...120." >&2
  exit 64
fi

case "$app_path" in
  "/Applications/Portavoz.app"|"/Applications/Portavoz.app/"*)
    echo "Refusing to operate on the installed release copy at /Applications/Portavoz.app." >&2
    exit 64
    ;;
esac

if [[ ! -d "$app_path" ]]; then
  echo "App bundle not found: $app_path (build with scripts/make-app.sh first)." >&2
  exit 64
fi
if [[ ! -f "$app_path/Contents/Info.plist" || ! -x "$app_path/Contents/MacOS/portavoz-app" ]]; then
  echo "Invalid Portavoz app bundle (missing Info.plist or executable): $app_path" >&2
  exit 64
fi
if [[ ! -f "$guest_script" ]]; then
  echo "Missing guest smoke script: $guest_script" >&2
  exit 64
fi

if [[ -n "${VMPAL_CLI:-}" ]]; then
  VMPAL=("$VMPAL_CLI")
elif command -v vmpal >/dev/null 2>&1; then
  VMPAL=(vmpal)
elif [[ -x "/Applications/VMPal.app/Contents/Helpers/VMPalMachine.app/Contents/MacOS/VMPalMachine" ]]; then
  VMPAL=("/Applications/VMPal.app/Contents/Helpers/VMPalMachine.app/Contents/MacOS/VMPalMachine" --cli)
else
  echo "VMPal CLI not found. Install VMPal.app or set VMPAL_CLI." >&2
  exit 127
fi

vm_info="$("${VMPAL[@]}" info "$vm_name")" || {
  echo "Golden VM '$vm_name' not found in VMPal." >&2
  exit 2
}
vm_state="$(printf '%s\n' "$vm_info" | sed -n 's/^State:[[:space:]]*//p' | head -n 1)"
if [[ "$vm_state" != "stopped" ]]; then
  echo "Golden VM '$vm_name' must be stopped before cloning (current state: ${vm_state:-unknown})." >&2
  exit 2
fi

rm -rf -- "$out_dir"
mkdir -p "$(dirname "$out_dir")"

echo "==> Running disposable Sequoia smoke test in CoW clone of '$vm_name'"
"${VMPAL[@]}" run "$vm_name" \
  --name "portavoz-sequoia-smoke-$$" \
  --in-background \
  --isolated \
  --timeout "$timeout" \
  --env "PORTAVOZ_SMOKE_HOLD_SECONDS=$hold_seconds" \
  --env "PORTAVOZ_RELEASE_COMMIT=${PORTAVOZ_RELEASE_COMMIT:-}" \
  --copy-in "$app_path:smoke/Portavoz.app" \
  --copy-in "$guest_script:smoke/guest-smoke.sh" \
  --copy-in "$ROOT/packaging/portavoz-resource-bench.entitlements:smoke/adhoc.entitlements" \
  --copy-out "smoke/out:$out_dir" \
  -- /bin/bash smoke/guest-smoke.sh

if [[ -z "${PORTAVOZ_RELEASE_COMMIT:-}" ]]; then
  echo "PORTAVOZ_RELEASE_COMMIT is not set: this run does not say which commit the app came from." >&2
fi
echo "Sequoia smoke test passed. Receipt: $out_dir/smoke-receipt.json"
