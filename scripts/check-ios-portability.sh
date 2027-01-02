#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

swift_bin="$(xcrun --find swift)"
sdk_path="$(xcrun --sdk iphonesimulator --show-sdk-path)"
sdk_version="$(xcrun --sdk iphonesimulator --show-sdk-version)"
scratch="${PORTAVOZ_IOS_PORTABILITY_SCRATCH:-$ROOT/.build/ios-portability}"
triple="arm64-apple-ios26.0-simulator"
targets=(PortavozCore PlatformKit AudioCaptureKit StorageKit ApplicationKit IntegrationsKit PortavozDesignKit)

if [[ ! -x "$swift_bin" ]]; then
  echo "xcrun did not resolve an executable Swift compiler: $swift_bin" >&2
  exit 2
fi
if [[ ! -d "$sdk_path" ]]; then
  echo "xcrun did not resolve an installed iPhone Simulator SDK: $sdk_path" >&2
  exit 2
fi
if [[ ! "$sdk_version" =~ ^[0-9]+([.][0-9]+)*$ ]]; then
  echo "Invalid iPhone Simulator SDK version: $sdk_version" >&2
  exit 2
fi
if (( ${sdk_version%%.*} < 26 )); then
  echo "IOS-READY requires an iPhone Simulator 26+ SDK; found $sdk_version." >&2
  exit 2
fi

printf 'iOS portability contract: sdk=%s triple=%s targets=%s\n' \
  "$sdk_version" "$triple" "${targets[*]}"

# Keep one sequential scratch graph for every target. This avoids repeated package
# resolutions and avoids naive concurrent Swift/Clang jobs contending for the
# same dependency build state.
flags=(
  --only-use-versions-from-resolved-file
  --scratch-path "$scratch"
  --triple "$triple"
  --sdk "$sdk_path"
)
for target in "${targets[@]}"; do
  echo "==> iOS compile: $target"
  "$swift_bin" build --disable-default-traits "${flags[@]}" --target "$target"
done

# An Xcode app target keeps the default traits, which turn MLX on.
echo "==> iOS compile with default traits: IntelligenceKit"
"$swift_bin" build "${flags[@]}" --target IntelligenceKit
modules="$(find "$scratch" -name '*.swiftmodule' || true)"
if [[ "$modules" != *IntelligenceKit.swiftmodule* ]]; then
  echo "No IntelligenceKit module found in $scratch; cannot tell whether MLX was compiled." >&2
  exit 1
fi
# MLXHuggingFaceMacros is a build tool that runs on the Mac; Xcode 26 compiles it anyway.
if grep -v 'Macros' <<<"$modules" | grep -E '/(Cmlx|MLX[A-Za-z]*)\.swiftmodule$' >/dev/null; then
  echo "MLX was compiled for iOS. Limit its products to macOS in Package.swift, then delete $scratch." >&2
  exit 1
fi

echo "iOS portability passed: ${#targets[@]} targets compiled against SDK $sdk_version."
