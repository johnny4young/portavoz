#!/usr/bin/env bash
# Fast, low-SSD local pre-PR gate: reuses the single .build tree without MLX
# and runs iOS portability in an ephemeral scratch directory only when needed.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
umask 077

ios_scratch=""
cleanup() {
  if [[ -n "$ios_scratch" && -d "$ios_scratch" ]]; then
    rm -rf -- "$ios_scratch"
  fi
}
trap cleanup EXIT HUP INT TERM

# Resolve Xcode when xcode-select points at Command Line Tools.
if [[ -z "${DEVELOPER_DIR:-}" ]]; then
  selected_developer_dir="$(xcode-select -p 2>/dev/null || true)"
  if [[ "$selected_developer_dir" == */CommandLineTools && -d "/Applications/Xcode.app/Contents/Developer" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
  fi
fi

ios_paths_changed() {
  local base="${PORTAVOZ_LOCAL_BASE:-origin/main}"
  local changed=""
  if git rev-parse --verify --quiet "$base" >/dev/null 2>&1; then
    changed="$(git diff --name-only "$base...HEAD" 2>/dev/null || true)"
  fi
  local dirty=""
  dirty="$(git status --porcelain --untracked-files=all 2>/dev/null | sed -E 's/^...//; s/.* -> //' || true)"
  local all
  all="$(printf '%s\n%s\n' "$changed" "$dirty" | sed '/^$/d' | sort -u)"
  # Every Kit the portability script compiles, directly or as a dependency.
  local kits='PortavozCore|PlatformKit|ModelStoreKit|AudioCaptureKit|TranscriptionKit|DiarizationKit|IntelligenceKit|StorageKit|AudioPlaybackKit|ApplicationKit|IntegrationsKit|PortavozDesignKit'
  grep -Eq "^(Package\.swift|Package\.resolved|Sources/($kits)/)" <<< "$all"
}

if [[ "${1:-}" == "--should-run-ios" ]]; then
  if [[ "${PORTAVOZ_LOCAL_SKIP_IOS:-0}" == "1" ]]; then
    exit 1
  fi
  ios_paths_changed
  exit $?
fi

echo "==> [1/5] Repository hygiene"
scripts/check-repository-hygiene.sh

echo "==> [2/5] Legacy tooling contracts"
scripts/check-legacy-tooling.sh

echo "==> [3/5] Release performance ledger rules"
node --test scripts/perf_ledger.test.mjs

echo "==> [4/5] Strict SwiftLint"
swiftlint lint --strict

echo "==> [5/5] Swift tests (fast local traits, -warnings-as-errors)"
scripts/run-swift-tests.sh \
  --disable-default-traits \
  --only-use-versions-from-resolved-file \
  -Xswiftc -warnings-as-errors \
  "$@"

if [[ "${PORTAVOZ_LOCAL_SKIP_IOS:-0}" == "1" ]]; then
  echo "==> [iOS] Skipped (PORTAVOZ_LOCAL_SKIP_IOS=1)"
elif ios_paths_changed; then
  echo "==> [iOS] Shared iOS surface or package manifest changed; checking portability in ephemeral scratch"
  ios_scratch="$(mktemp -d "${TMPDIR:-/tmp}/portavoz-ios-portability.XXXXXX")"
  PORTAVOZ_IOS_PORTABILITY_SCRATCH="$ios_scratch" scripts/check-ios-portability.sh
else
  echo "==> [iOS] Skipped (no changes to Package.swift, Package.resolved, or shared iOS targets)"
fi

echo "Local pre-PR gate passed."
