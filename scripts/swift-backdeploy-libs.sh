#!/bin/bash
# Makes and checks the executable's macOS 15 load contract statically, because
# the build Mac's own macOS 26+ frameworks and /usr/lib/swift hide every gap.
set -euo pipefail
unset CDPATH

FRAMEWORKS_RPATH='@executable_path/../Frameworks'
# Frameworks (or, for Speech, the only symbols used) that macOS 15 lacks.
WEAK_ONLY_FRAMEWORKS=(FoundationModels CoreAI Speech)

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

# "<load command> <path>" for every LC_RPATH and LC_LOAD*_DYLIB entry.
load_commands() {
  local commands
  commands="$(otool -l "$1")" || return 1
  printf '%s\n' "$commands" | awk '
    $1 == "cmd" { cmd = $2; next }
    (cmd == "LC_RPATH" && $1 == "path") || (cmd ~ /^LC_LOAD.*DYLIB$/ && $1 == "name") { print cmd, $2; cmd = "" }'
}

# Absolute rpaths other than the OS Swift runtime, such as the build Mac's toolchain.
foreign_rpaths() {
  awk '$1 == "LC_RPATH" && $2 ~ /^\// && $2 != "/usr/lib/swift" { print $2 }' <<< "$1"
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
  local app="$1" exe lib libs source commands rpath
  exe="$(executable_of "$app")" || return 65
  libs="$(required_libs "$exe")" || return 65
  commands="$(load_commands "$exe")" || return 65
  while IFS= read -r rpath; do
    [[ -z "$rpath" ]] || install_name_tool -delete_rpath "$rpath" "$exe"
  done <<< "$(foreign_rpaths "$commands")"
  if ! grep -qxF "LC_RPATH $FRAMEWORKS_RPATH" <<< "$commands"; then
    install_name_tool -add_rpath "$FRAMEWORKS_RPATH" "$exe"
  fi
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
  local app="$1" exe lib copy libs commands framework foreign
  exe="$(executable_of "$app")" || return 65
  libs="$(required_libs "$exe")" || return 65
  commands="$(load_commands "$exe")" || return 65
  foreign="$(foreign_rpaths "$commands")"
  if [[ -n "$foreign" ]]; then
    echo "error: $exe searches absolute rpaths outside /usr/lib/swift: $(tr '\n' ' ' <<< "$foreign")" >&2
    return 65
  fi
  for framework in "${WEAK_ONLY_FRAMEWORKS[@]}"; do
    if grep -q "^LC_LOAD_DYLIB .*/$framework\.framework/" <<< "$commands"; then
      echo "error: $exe links $framework strongly; it would not launch on macOS 15." >&2
      return 65
    fi
  done
  [[ -n "$libs" ]] || return 0
  if ! grep -qxF "LC_RPATH $FRAMEWORKS_RPATH" <<< "$commands"; then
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
