#!/usr/bin/env bash
# Run only affected XCUITests using the SwiftPM host + package-free runner,
# sharing .build instead of inflating Xcode DerivedData.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
umask 077

ui_base="${UI_BASE:-origin/main}"
ui_head="${UI_HEAD:-}"
ui_locales="${UI_TEST_LOCALES:-en}"
results_root="${UI_TEST_RESULTS_DIR:-$ROOT/dist/ui-test-results}"

if [[ -n "$ui_head" ]]; then
  selector_output="$(node scripts/ui_test_scope.mjs --base "$ui_base" --head "$ui_head" --format shell)"
else
  selector_output="$(node scripts/ui_test_scope.mjs --base "$ui_base" --working-tree --format shell)"
fi
eval "$selector_output"
echo "$UI_TEST_SCOPE_SUMMARY"

if [[ "${UI_TEST_REQUIRED:-false}" != "true" ]]; then
  echo "No UI tests required for the selected change set."
  exit 0
fi

products_dir="$(mktemp -d "${TMPDIR:-/tmp}/portavoz-ui-fast.XXXXXX")"
runner_proj_existed=false
[[ -d "$ROOT/PortavozUIRunner.xcodeproj" ]] && runner_proj_existed=true

cleanup() {
  if [[ -d "$products_dir" ]]; then
    rm -rf -- "$products_dir"
  fi
  if [[ "$runner_proj_existed" == false && -d "$ROOT/PortavozUIRunner.xcodeproj" ]]; then
    rm -rf -- "$ROOT/PortavozUIRunner.xcodeproj"
  fi
}
trap cleanup EXIT HUP INT TERM

# Prune previous UI test result bundles before writing new ones.
if [[ -d "$results_root" ]]; then
  rm -rf -- "$results_root"
fi

export UI_TEST_PRODUCTS_PATH="$products_dir/portavoz-ui.xctestproducts"
export UI_TEST_BUILD_RECEIPT="$products_dir/build-duration-seconds.txt"

scripts/build-ui-host-products.sh
make --no-print-directory test-ui-run \
  UI_TESTS="$UI_TESTS" \
  UI_TEST_LOCALES="$ui_locales"
