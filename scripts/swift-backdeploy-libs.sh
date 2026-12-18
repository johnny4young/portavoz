#!/bin/bash
# Embeds or verifies the Swift back-deployment libraries the app executable
# loads through @rpath (libswiftCompatibilitySpan and any later one). Below the
# macOS that ships them in /usr/lib/swift, a missing copy stops the app at
# launch, while the build Mac's own copy hides the gap. See usage().
set -euo pipefail
unset CDPATH

FRAMEWORKS_RPATH='@executable_path/../Frameworks'

usage() {
  echo "usage: scripts/swift-backdeploy-libs.sh --embed <Portavoz.app> | --verify <Portavoz.app>" >&2
}

executable_of() {
  local exe="$1/Contents/MacOS/portavoz-app"
  if [[ ! -f "$exe" ]] || ! grep -q 'MH_MAGIC' <<< "$(otool -hv "$exe")"; then
    echo "error: $exe is not a Mach-O executable." >&2
    return 1
  fi
  printf '%s\n' "$exe"
}

# Names of the libswift*.dylib the executable loads through @rpath.
required_libs() {
  local listing
  listing="$(otool -L "$1")" || return 1
  printf '%s\n' "$listing" | awk '$1 ~ /^@rpath\/libswift[^\/]*\.dylib$/ { sub(/^@rpath\//, "", $1); print $1 }' \
    | LC_ALL=C sort -u
}

has_frameworks_rpath() {
  otool -l "$1" | awk -v want="$FRAMEWORKS_RPATH" '
    $2 == "LC_RPATH" { in_rpath = 1; next }
    in_rpath && $1 == "path" { if ($2 == want) found = 1; in_rpath = 0 }
    END { exit found ? 0 : 1 }'
}

# The newest toolchain copy of a back-deployment library.
toolchain_copy() {
  local swift lib_dir candidate
  swift="$(xcrun --find swift)" || return 1
  lib_dir="$(cd "$(dirname "$swift")/../lib" && pwd)" || return 1
  candidate="$(find "$lib_dir" -path "$lib_dir/swift-*/macosx/$1" -type f 2>/dev/null \
    | sort -V | tail -n 1)"
  [[ -n "$candidate" ]] || return 1
  printf '%s\n' "$candidate"
}

embed() {
  local app="$1" exe lib libs source
  exe="$(executable_of "$app")" || return 65
  libs="$(required_libs "$exe")" || return 65
  mkdir -p "$app/Contents/Frameworks"
  for lib in $libs; do
    if ! source="$(toolchain_copy "$lib")"; then
      echo "error: the active Swift toolchain has no back-deployment copy of $lib." >&2
      return 69
    fi
    cp "$source" "$app/Contents/Frameworks/$lib"
    chmod 755 "$app/Contents/Frameworks/$lib"
  done
  verify "$app"
}

verify() {
  local app="$1" exe lib copy libs
  exe="$(executable_of "$app")" || return 65
  libs="$(required_libs "$exe")" || return 65
  [[ -n "$libs" ]] || return 0
  if ! has_frameworks_rpath "$exe"; then
    echo "error: $exe loads Swift back-deployment libraries but has no $FRAMEWORKS_RPATH rpath." >&2
    return 65
  fi
  for lib in $libs; do
    copy="$app/Contents/Frameworks/$lib"
    if [[ ! -f "$copy" ]] || ! grep -qw DYLIB <<< "$(otool -hv "$copy")"; then
      echo "error: the app does not embed $lib; it would not launch on macOS 15." >&2
      return 65
    fi
  done
}

case "${1:-}" in
  --embed) [[ $# -eq 2 ]] || { usage; exit 64; }; embed "$2" ;;
  --verify) [[ $# -eq 2 ]] || { usage; exit 64; }; verify "$2" ;;
  *) usage; exit 64 ;;
esac
