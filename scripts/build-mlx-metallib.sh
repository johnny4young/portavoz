#!/bin/bash
# Compiles the MLX Metal kernels, caches the Cmlx resource bundle
# (mlx-swift_Cmlx.bundle, which carries default.metallib) and prints its path.
#
# Why this exists (D32): SwiftPM cannot compile Metal shaders from the CLI —
# only xcodebuild can (mlx-swift README) — so `swift build` products never
# contain the metallib and the embedded summarizer would fail at runtime with
# "Failed to load the default metallib". make-app.sh sources the bundle from
# this cache instead of the swift-build bin dir.
#
# The cache key is the pinned mlx-swift version and revision plus a hash of the
# Metal sources xcodebuild compiled, so a cache built from other sources is
# rebuilt. Every build and every reuse must hold REQUIRED_KERNELS.
#
#   scripts/build-mlx-metallib.sh                         # build or reuse; prints the bundle path
#   scripts/build-mlx-metallib.sh --verify <default.metallib>
#   scripts/build-mlx-metallib.sh --source-hash <mlx-swift checkout>
#
# PORTAVOZ_SCRATCH (default .build, relative to the repository) holds mlx/ and
# xcode-mlx/. Requires the Metal Toolchain: xcodebuild -downloadComponent MetalToolchain
set -euo pipefail

BUNDLE_NAME=mlx-swift_Cmlx.bundle

# Kernel families that the catalog's models (ModelCatalog+MLXSummaryModels.swift)
# load from this precompiled library rather than JIT; one missing crashes a
# summary with "Unable to load function <name>".
REQUIRED_KERNELS=(
  gated_delta_fused_chunk # Qwen3.5 Gated DeltaNet, prefill
  seq_gated_delta         # Qwen3.5 Gated DeltaNet, decode
  sdpa_vector             # attention decode, every profile
  steel_attention         # attention prefill, every profile
  rms                     # RMSNorm, every profile
)

usage() {
  echo "usage: scripts/build-mlx-metallib.sh [--verify <default.metallib> | --source-hash <mlx-swift checkout>]" >&2
}

verify_metallib() {
  local lib="$1" kernel missing=()
  if [[ ! -s "$lib" ]]; then
    echo "error: MLX metallib $lib is missing or empty." >&2
    return 1
  fi
  if [[ "$(head -c 4 "$lib")" != MTLB ]]; then
    echo "error: $lib is not a Metal library." >&2
    return 1
  fi
  for kernel in "${REQUIRED_KERNELS[@]}"; do
    if ! LC_ALL=C grep -aqE "(^|[^A-Za-z0-9_])${kernel}[A-Za-z0-9_]*" "$lib"; then
      missing+=("$kernel")
    fi
  done
  if [[ ${#missing[@]} -gt 0 ]]; then
    echo "error: $lib lacks the MLX kernels: ${missing[*]}." >&2
    echo "       The Built-in models would crash when they summarize." >&2
    return 1
  fi
}

# Content hash of the Metal shaders and headers under Source/Cmlx.
source_hash() {
  local root="$1/Source/Cmlx" files
  if [[ ! -d "$root" ]]; then
    echo "error: no mlx-swift sources at $1." >&2
    return 1
  fi
  files="$(cd "$root" && find . -type f \( -name '*.metal' -o -name '*.h' \) -path '*/metal/*' | LC_ALL=C sort)"
  if [[ -z "$files" ]]; then
    echo "error: no Metal sources under $root." >&2
    return 1
  fi
  (cd "$root" && printf '%s\n' "$files" | tr '\n' '\0' | xargs -0 shasum -a 256) \
    | shasum -a 256 | cut -d ' ' -f 1
}

case "${1:-}" in
  --verify|--source-hash)
    if [[ $# -ne 2 ]]; then usage; exit 64; fi
    if [[ "$1" == --verify ]]; then verify_metallib "$2"; else source_hash "$2"; fi
    exit 0
    ;;
  "") ;;
  *) usage; exit 64 ;;
esac

cd "$(dirname "$0")/.."

SCRATCH="${PORTAVOZ_SCRATCH:-.build}"
CACHE="$SCRATCH/mlx"
DERIVED="$SCRATCH/xcode-mlx"
SOURCES="$DERIVED/SourcePackages/checkouts/mlx-swift"
PRODUCT="$DERIVED/Build/Products/Debug/Portavoz.app/Contents/Resources/$BUNDLE_NAME"
WORKSPACE_PINS=Portavoz.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved

# shellcheck disable=SC2016 # JavaScript, not shell
PIN="$(node -e '
const pin = JSON.parse(require("fs").readFileSync("Package.resolved", "utf8"))
  .pins.find(p => p.identity === "mlx-swift");
if (!pin || !pin.state.revision) process.exit(1);
console.log(`${pin.state.version || "unversioned"} ${pin.state.revision}`);
')" || { echo "error: cannot read the mlx-swift pin from Package.resolved with Node.js." >&2; exit 1; }
PIN_VERSION="${PIN% *}"
PIN_REVISION="${PIN#* }"

metallib_in() {
  local candidate
  for candidate in "$1/Contents/Resources/default.metallib" "$1/default.metallib"; do
    if [[ -f "$candidate" ]]; then
      echo "$candidate"
      return 0
    fi
  done
  echo "error: $1 has no default.metallib." >&2
  return 1
}

# The key of the sources xcodebuild last checked out; fails unless they are the pinned revision.
compiled_key() {
  local revision hash
  revision="$(git -C "$SOURCES" rev-parse HEAD 2>/dev/null)" || return 1
  if [[ "$revision" != "$PIN_REVISION" ]]; then
    echo "error: xcodebuild compiled mlx-swift $revision but Package.resolved pins $PIN_REVISION." >&2
    echo "       Delete $DERIVED and rebuild." >&2
    return 1
  fi
  hash="$(source_hash "$SOURCES")" || return 1
  echo "mlx-swift $PIN_VERSION $PIN_REVISION metal-sources $hash"
}

if [[ -d "$SOURCES" && -f "$CACHE/key" ]] \
    && key="$(compiled_key 2>/dev/null)" && [[ "$(cat "$CACHE/key")" == "$key" ]] \
    && lib="$(metallib_in "$CACHE/$BUNDLE_NAME" 2>/dev/null)" && verify_metallib "$lib"; then
  echo "$CACHE/$BUNDLE_NAME"
  exit 0
fi

if ! xcrun -sdk macosx metal --version > /dev/null 2>&1; then
  echo "warning: Metal Toolchain not installed — the embedded MLX engine will be unavailable." >&2
  echo "         Install it with: xcodebuild -downloadComponent MetalToolchain" >&2
  exit 1
fi

echo "Compiling MLX Metal kernels (mlx-swift $PIN_VERSION)…" >&2
make project > /dev/null
# The generated project resolves packages afresh, and mlx-swift-lm admits a
# newer mlx-swift than the app links; seed the pins for this build only.
pins_backup=""
restore_pins() {
  if [[ -n "$pins_backup" ]]; then
    mv -f "$pins_backup" "$WORKSPACE_PINS"
  else
    rm -f "$WORKSPACE_PINS"
  fi
}
if [[ -f "$WORKSPACE_PINS" ]]; then
  pins_backup="$(mktemp "${TMPDIR:-/tmp}/portavoz-pins.XXXXXX")"
  cp "$WORKSPACE_PINS" "$pins_backup"
fi
trap restore_pins EXIT
mkdir -p "$(dirname "$WORKSPACE_PINS")"
cp Package.resolved "$WORKSPACE_PINS"
# Plugin/macro validation is interactive-Xcode machinery; in this scripted
# one-shot build it only blocks (MLXHuggingFace ships macros).
xcodebuild build -project Portavoz.xcodeproj -scheme Portavoz -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$DERIVED" -quiet \
  -skipPackagePluginValidation -skipMacroValidation >&2
restore_pins
trap - EXIT

if [[ ! -d "$PRODUCT" ]]; then
  echo "error: xcodebuild finished but $PRODUCT is missing" >&2
  exit 1
fi
key="$(compiled_key)"
lib="$(metallib_in "$PRODUCT")"
verify_metallib "$lib"

# The key goes last, so an interrupted copy is never reused.
mkdir -p "$CACHE"
rm -f "$CACHE/key" "$CACHE/version"
rm -rf "${CACHE:?}/$BUNDLE_NAME"
cp -R "$PRODUCT" "$CACHE/"
echo "$key" > "$CACHE/key"
echo "OK → $CACHE/$BUNDLE_NAME (mlx-swift $PIN_VERSION)" >&2
echo "$CACHE/$BUNDLE_NAME"
