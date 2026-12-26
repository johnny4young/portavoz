#!/bin/bash
# Wraps the portavoz-app SPM executable into a proper macOS app bundle
# (dist/Portavoz.app) with the Info.plist TCC needs (microphone + system
# audio) and a local/distribution signature. D20 keeps shipping script-built;
# D30 adds project.yml only for XCUITest verification.
#
#   scripts/make-app.sh                              # debug build
#   scripts/make-app.sh --release                    # release build
#   scripts/make-app.sh --version 0.1.0 --build 123  # stamp Info.plist
#   open dist/Portavoz.app
#
# PORTAVOZ_SCRATCH sets the SwiftPM scratch path (default .build, relative to
# the repository) and PORTAVOZ_SWIFT_JOBS caps the build's parallel jobs.
set -euo pipefail
unset CDPATH
cd "$(dirname "$0")/.."

# macOS mktemp randomizes only trailing X's; a private folder keeps parallel
# runs apart while the files keep the .plist extension actool needs.
MAKE_APP_TMP="$(mktemp -d "${TMPDIR:-/tmp}/portavoz-make-app.XXXXXX")"
ICON_PLIST="$MAKE_APP_TMP/icon.plist"
PROFILE_PLIST="$MAKE_APP_TMP/profile.plist"
cleanup() {
  rm -rf "$MAKE_APP_TMP"
}
trap cleanup EXIT

CONFIG=debug
VERSION="${PORTAVOZ_VERSION:-0.1.0}"
BUILD="${PORTAVOZ_BUILD:-1}"
SOURCE_COMMIT="${PORTAVOZ_RELEASE_COMMIT:-}"
POLAR_ORGANIZATION_ID="${PORTAVOZ_POLAR_ORGANIZATION_ID:-}"
POLAR_BENEFIT_ID="${PORTAVOZ_POLAR_BENEFIT_ID:-}"
POLAR_CHECKOUT_URL="${PORTAVOZ_POLAR_CHECKOUT_URL:-}"
REQUIRE_POLAR_PINS="${PORTAVOZ_REQUIRE_POLAR_PINS:-0}"
# An expired license keeps Pro only on builds released before it expired.
BUILD_RELEASE_DATE="${PORTAVOZ_BUILD_RELEASE_DATE:-}"

if [[ -n "$SOURCE_COMMIT" && ! "$SOURCE_COMMIT" =~ ^[0-9a-f]{40}$ ]]; then
  echo "PORTAVOZ_RELEASE_COMMIT must be one full lowercase Git SHA." >&2
  exit 64
fi

usage() {
  echo "usage: scripts/make-app.sh [--release] [--version <version>] [--build <build>]" >&2
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --release)
      CONFIG=release
      shift
      ;;
    --version)
      if [[ $# -lt 2 || -z "$2" ]]; then usage; exit 64; fi
      VERSION="$2"
      shift 2
      ;;
    --build)
      if [[ $# -lt 2 || -z "$2" ]]; then usage; exit 64; fi
      BUILD="$2"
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

# Only make-release.sh requires the pins; local release builds work without them.
if [[ "$REQUIRE_POLAR_PINS" == "1" ]]; then
  UUID_RE='^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$'
  if [[ -z "$POLAR_ORGANIZATION_ID" || ! "$POLAR_ORGANIZATION_ID" =~ $UUID_RE ]]; then
    echo "A release requires PORTAVOZ_POLAR_ORGANIZATION_ID as a valid RFC 4122 UUID." >&2
    exit 64
  fi
  if [[ -z "$POLAR_BENEFIT_ID" || ! "$POLAR_BENEFIT_ID" =~ $UUID_RE ]]; then
    echo "A release requires PORTAVOZ_POLAR_BENEFIT_ID as a valid RFC 4122 UUID." >&2
    exit 64
  fi
  if [[ -z "$POLAR_CHECKOUT_URL" || ! "$POLAR_CHECKOUT_URL" =~ ^https://[^[:space:]]+$ ]]; then
    echo "A release requires PORTAVOZ_POLAR_CHECKOUT_URL as an https:// URL." >&2
    exit 64
  fi
  if [[ -z "$BUILD_RELEASE_DATE" ]]; then
    echo "A release requires PORTAVOZ_BUILD_RELEASE_DATE as a UTC ISO 8601 time." >&2
    exit 64
  fi
fi
if [[ -z "$BUILD_RELEASE_DATE" ]]; then
  BUILD_RELEASE_DATE="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
fi
if [[ ! "$BUILD_RELEASE_DATE" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]; then
  echo "PORTAVOZ_BUILD_RELEASE_DATE must be a UTC ISO 8601 time like 2026-12-14T00:00:00Z." >&2
  exit 64
fi

# Ad-hoc by default; export PORTAVOZ_SIGN_IDENTITY="Developer ID Application: …"
# for a real distribution signature.
SIGN_ID="${PORTAVOZ_SIGN_IDENTITY:--}"
PROVISIONING_PROFILE="${PORTAVOZ_PROVISIONING_PROFILE:-}"
REQUIRE_CLOUDKIT_PROFILE="${PORTAVOZ_REQUIRE_CLOUDKIT_PROFILE:-0}"
if [[ -n "${PORTAVOZ_NOTARY_PROFILE:-}" ]]; then
  REQUIRE_CLOUDKIT_PROFILE=1
fi
if [[ -n "$PROVISIONING_PROFILE" ]]; then
  if [[ "$SIGN_ID" == "-" ]]; then
    echo "PORTAVOZ_PROVISIONING_PROFILE requires a real signing identity." >&2
    exit 64
  fi
  if [[ ! -f "$PROVISIONING_PROFILE" ]]; then
    echo "provisioning profile not found: $PROVISIONING_PROFILE" >&2
    exit 66
  fi
elif [[ "$REQUIRE_CLOUDKIT_PROFILE" == "1" ]]; then
  echo "A public CloudKit build requires PORTAVOZ_PROVISIONING_PROFILE." >&2
  exit 64
fi
if [[ "$SIGN_ID" != "-" ]]; then
  SIGN_VERIFY_MODE=local
  if [[ "$REQUIRE_CLOUDKIT_PROFILE" == "1" || -n "$PROVISIONING_PROFILE" ]]; then
    SIGN_VERIFY_MODE=release
  fi
  SIGN_VERIFY_ARGS=(--identity "$SIGN_ID" --mode "$SIGN_VERIFY_MODE")
  if [[ -n "$PROVISIONING_PROFILE" ]]; then
    SIGN_VERIFY_ARGS+=(--provisioning-profile "$PROVISIONING_PROFILE")
  fi
  if [[ "$SIGN_VERIFY_MODE" == "release" && "${PORTAVOZ_ALLOW_LEGACY_SUB_CA:-0}" == "1" ]]; then
    SIGN_VERIFY_ARGS+=(--allow-legacy-sub-ca)
  fi
  node scripts/verify_signing_identity.mjs "${SIGN_VERIFY_ARGS[@]}"
fi

# A release must ship the MLX metallib (see below); resolving it first fails a
# host without the Metal Toolchain in seconds instead of after the full build.
MLX_BUNDLE=""
if [[ "$CONFIG" == release ]] && ! MLX_BUNDLE="$(scripts/build-mlx-metallib.sh)"; then
  echo "error: a release needs a valid MLX metallib; fix the error above and rebuild." >&2
  exit 69
fi

echo "Building portavoz-app ($CONFIG, version $VERSION build $BUILD)…"
# Each Xcode picks its own default build system; Xcode 27's Swift Build
# compiles mlx-swift's Metal sources and misses the separately installed Metal
# Toolchain. The native one never compiles Metal: build-mlx-metallib.sh does.
SWIFT_BUILD_FLAGS=(-c "$CONFIG")
# Captured first: `grep -q` closing the pipe early would fail it under pipefail.
SWIFT_BUILD_HELP="$(swift build --help 2>/dev/null || true)"
if grep -qw native <<< "$SWIFT_BUILD_HELP"; then
  SWIFT_BUILD_FLAGS+=(--build-system native)
else
  echo "warning: this Swift toolchain has no native build system; using its default." >&2
fi
if [[ -n "${PORTAVOZ_SCRATCH:-}" ]]; then
  SWIFT_BUILD_FLAGS+=(--scratch-path "$PORTAVOZ_SCRATCH")
fi
if [[ -n "${PORTAVOZ_SWIFT_JOBS:-}" ]]; then
  SWIFT_BUILD_FLAGS+=(--jobs "$PORTAVOZ_SWIFT_JOBS")
fi
swift build --product portavoz-app "${SWIFT_BUILD_FLAGS[@]}"
BIN_DIR="$(swift build --show-bin-path "${SWIFT_BUILD_FLAGS[@]}")"
BIN="$BIN_DIR/portavoz-app"

APP=dist/Portavoz.app
rm -rf "$APP" "$APP.dSYM"
rm -f dist/.portavoz-sign-entitlements
rm -f dist/.portavoz-production.entitlements
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"

# CloudKit and APNs are restricted Developer ID capabilities. A public build
# must embed the matching profile; ordinary local/dev builds deliberately sign
# with the unrestricted entitlements and stay local-only.
SIGN_ENTITLEMENTS=packaging/portavoz-local.entitlements
if [[ -n "$PROVISIONING_PROFILE" ]]; then
  cp "$PROVISIONING_PROFILE" "$APP/Contents/embedded.provisionprofile"
  security cms -D -i "$PROVISIONING_PROFILE" > "$PROFILE_PLIST"
  node scripts/materialize-cloudkit-entitlements.mjs \
    packaging/portavoz.entitlements \
    "$PROFILE_PLIST" \
    dist/.portavoz-production.entitlements \
    app.portavoz.mac
  rm -f "$PROFILE_PLIST"
  SIGN_ENTITLEMENTS=dist/.portavoz-production.entitlements
elif [[ "$SIGN_ID" != "-" ]]; then
  echo "warning: no CloudKit provisioning profile; signing a local-only developer app." >&2
fi
printf '%s\n' "$SIGN_ENTITLEMENTS" > dist/.portavoz-sign-entitlements

# Sparkle ships as a dynamic framework; embed it and make sure the
# binary can find it relative to itself.
cp -a "$BIN_DIR/Sparkle.framework" "$APP/Contents/Frameworks/"

# LIVE-1 question admission is a tiny SwiftPM resource bundle. It is a
# mandatory serving asset: shipping the executable
# without it would expose a working toggle that can never publish a card.
# SwiftPM stages the compiled model at the bundle root (Xcode 26) or under
# Contents/Resources (Xcode 27's Swift Build); Foundation resolves both.
QUESTION_BUNDLE="$BIN_DIR/Portavoz_IntelligenceKit.bundle"
if [[ ! -d "$QUESTION_BUNDLE/PortavozLiveQuestionClassifier.mlmodelc" \
      && ! -d "$QUESTION_BUNDLE/Contents/Resources/PortavozLiveQuestionClassifier.mlmodelc" ]]; then
  echo "bundled Apuntador question classifier is missing from the SwiftPM build." >&2
  exit 66
fi
cp -R "$QUESTION_BUNDLE" "$APP/Contents/Resources/"

# MLX Metal kernels (D32): SwiftPM cannot compile Metal shaders, so the
# compiled metallib comes from a cached one-time xcodebuild pass. Without
# the bundle inside Resources the embedded summarizer cannot initialize
# Metal at runtime. A debug build continues without it, with only the Built-in
# engine unavailable; a release resolved it before building.
if [[ -z "$MLX_BUNDLE" ]] && ! MLX_BUNDLE="$(scripts/build-mlx-metallib.sh)"; then
  echo "warning: shipping without the MLX metallib — Built-in engine disabled." >&2
  MLX_BUNDLE=""
fi
if [[ -n "$MLX_BUNDLE" ]]; then
  cp -R "$MLX_BUNDLE" "$APP/Contents/Resources/"
fi

# Display serif (SIL OFL 1.1): both faces and the licence travel together;
# PVFont registers them at launch and falls back to New York without them.
if [[ ! -f "Resources/Fonts/Fraunces/OFL.txt" ]] \
    || ! compgen -G "Resources/Fonts/Fraunces/*.ttf" > /dev/null; then
  echo "bundled Fraunces fonts or their licence are missing." >&2
  exit 66
fi
cp -R Resources/Fonts/Fraunces "$APP/Contents/Resources/"

# One asset catalog carries the accent colour (NSAccentColorName) and the
# light/dark app icon (CFBundleIconName); regenerate the icon with
# scripts/make-icons.sh. The rendered icns then replaces actool's smaller
# fallback under the name Sparkle and Homebrew expect.
xcrun actool assets/Assets.xcassets assets/AppIcon.icon \
  --compile "$APP/Contents/Resources" --app-icon AppIcon \
  --output-partial-info-plist "$ICON_PLIST" \
  --platform macosx --minimum-deployment-target 15.0 \
  --output-format human-readable-text > /dev/null
cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# App Intents metadata (D139). SwiftPM never runs Xcode's
# appintentsmetadataprocessor, so Shortcuts/Spotlight would not see the
# intents. The metadata is extracted out of band: the intents file is
# SDK-only by design (pinned by an architecture test), so one standalone
# compile emits the .swiftconstvalues the processor needs, with the SAME
# module name as the shipping binary. Failure here fails the build —
# shipping without intents silently would be a feature regression.
scripts/build-appintents-metadata.sh "$APP/Contents/Resources" "$CONFIG"

cat > "$APP/Contents/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleName</key>
    <string>Portavoz</string>
    <key>CFBundleDisplayName</key>
    <string>Portavoz</string>
    <key>CFBundleIdentifier</key>
    <string>app.portavoz.mac</string>
    <key>CFBundleExecutable</key>
    <string>portavoz-app</string>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>es</string>
    </array>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIconName</key>
    <string>AppIcon</string>
    <key>NSAccentColorName</key>
    <string>AccentColor</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.productivity</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>DictationOwnershipProtocol</key>
    <integer>1</integer>
    <key>NSMicrophoneUsageDescription</key>
    <string>Portavoz records your microphone to transcribe your side of the meeting. Audio never leaves your Mac.</string>
    <key>NSAudioCaptureUsageDescription</key>
    <string>Portavoz captures system audio to transcribe other meeting participants. Audio never leaves your Mac.</string>
    <key>NSCalendarsFullAccessUsageDescription</key>
    <string>Portavoz reads calendar attendees only to suggest meeting speaker names. Nothing leaves your Mac.</string>
    <key>NSRemindersFullAccessUsageDescription</key>
    <string>Portavoz creates a reminder only after you preview and confirm it. It is saved to the Reminders list you choose, which may sync through that account.</string>
    <key>NSDesktopFolderUsageDescription</key>
    <string>Portavoz stores meeting audio in the folder you choose.</string>
    <key>NSDocumentsFolderUsageDescription</key>
    <string>Portavoz stores meeting audio in the folder you choose.</string>
    <key>NSDownloadsFolderUsageDescription</key>
    <string>Portavoz stores meeting audio in the folder you choose.</string>
    <key>NSRemovableVolumesUsageDescription</key>
    <string>Portavoz stores meeting audio in the folder you choose, including external drives.</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>Portavoz can use the macOS speech engine as an on-device transcription fallback.</string>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2026 Johnny Young · FSL-1.1-MIT License</string>
    <key>NSUserActivityTypes</key>
    <array>
        <!-- CSSearchableItemActionType: without this, a Spotlight hit only
             activates the app and the continuation never reaches SwiftUI. -->
        <string>com.apple.corespotlightitem</string>
    </array>
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>app.portavoz.meeting-bundle</string>
            <key>UTTypeDescription</key>
            <string>Portavoz meeting</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.data</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>portavoz</string>
                </array>
            </dict>
        </dict>
    </array>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Portavoz meeting</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>app.portavoz.meeting-bundle</string>
            </array>
        </dict>
    </array>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>app.portavoz.mac</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>portavoz</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST

plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$BUILD" "$APP/Contents/Info.plist"
if [[ -n "$SOURCE_COMMIT" ]]; then
  plutil -insert PortavozSourceCommit -string "$SOURCE_COMMIT" \
    "$APP/Contents/Info.plist"
fi
plutil -insert PortavozPolarOrganizationID -string "$POLAR_ORGANIZATION_ID" \
  "$APP/Contents/Info.plist"
plutil -insert PortavozPolarBenefitID -string "$POLAR_BENEFIT_ID" \
  "$APP/Contents/Info.plist"
plutil -insert PortavozPolarCheckoutURL -string "$POLAR_CHECKOUT_URL" \
  "$APP/Contents/Info.plist"
plutil -insert PortavozBuildReleaseDate -string "$BUILD_RELEASE_DATE" \
  "$APP/Contents/Info.plist"
node scripts/export-localizations.mjs "$APP/Contents/Resources"

# Sparkle update feed + signing key. Without assets/sparkle-public-key
# the app just never finds updates (fine in dev).
plutil -insert SUFeedURL -string "https://github.com/johnny4young/portavoz/releases/latest/download/appcast.xml" "$APP/Contents/Info.plist"
plutil -insert SUEnableAutomaticChecks -bool true "$APP/Contents/Info.plist"
plutil -insert SUAllowsPackageUpdates -bool false "$APP/Contents/Info.plist"
SPARKLE_PUBLIC_KEY=""
if [[ -f assets/sparkle-public-key && ! -L assets/sparkle-public-key ]]; then
  SPARKLE_PUBLIC_KEY="$(tr -d '[:space:]' < assets/sparkle-public-key)"
fi
if [[ -z "$SPARKLE_PUBLIC_KEY" && "$CONFIG" == release ]]; then
  echo "A release build requires a non-empty assets/sparkle-public-key." >&2
  exit 64
fi
if [[ -n "$SPARKLE_PUBLIC_KEY" ]]; then
  plutil -insert SUPublicEDKey -string "$SPARKLE_PUBLIC_KEY" "$APP/Contents/Info.plist"
  plutil -insert SUVerifyUpdateBeforeExtraction -bool true "$APP/Contents/Info.plist"
  plutil -insert SURequireSignedFeed -bool true "$APP/Contents/Info.plist"
  plutil -insert SURequireFeedBundleIdentifier -bool true "$APP/Contents/Info.plist"
fi

cp "$BIN" "$APP/Contents/MacOS/portavoz-app"
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/portavoz-app" 2>/dev/null || true

# A release ships without local and debug symbols, about half the executable;
# the dSYM beside the app keeps them for symbolicating crash reports.
if [[ "$CONFIG" == release ]]; then
  dsymutil "$APP/Contents/MacOS/portavoz-app" -o "$APP.dSYM"
  debug_info="$(size -m "$APP.dSYM/Contents/Resources/DWARF/portavoz-app" \
    | awk '/Section __debug_info:/ { print $3 }')"
  if [[ -z "$debug_info" || "$debug_info" -eq 0 ]]; then
    echo "the release dSYM has no debug info, so crash reports could not be symbolicated." >&2
    exit 70
  fi
  strip -x -S "$APP/Contents/MacOS/portavoz-app"
fi

# The command-line tool and MCP server are the same executable started under
# another name (D582); a relative link keeps the bundle movable and sealed.
mkdir -p "$APP/Contents/Helpers"
ln -s ../MacOS/portavoz-app "$APP/Contents/Helpers/portavoz-cli"
# `chmod -R` below leaves links alone; a restrictive umask would hide this one.
chmod -h 755 "$APP/Contents/Helpers/portavoz-cli"

# Below macOS 26 the executable loads Swift back-deployment libraries
# (libswiftCompatibilitySpan) from Contents/Frameworks; a missing one fails here.
scripts/swift-backdeploy-libs.sh --embed "$APP"

# Notarization demands the hardened runtime + secure timestamp; the
# timestamp needs a real certificate, so it's skipped when ad-hoc.
SIGN_FLAGS=(--force --options runtime)
if [[ "$SIGN_ID" != "-" ]]; then
  SIGN_FLAGS+=(--timestamp)
fi

# Every payload entry must be readable by the account that installs the app,
# not only by the one that built it. `cp -R` preserves a build artifact's
# modes, and a SwiftPM resource bundle can arrive owner-only; `Bundle.module`
# then traps on a Mac whose user id differs, ending the app at first use.
# Normalize before signing so the signature covers the corrected modes.
chmod -R u+rwX,go+rX,go-w "$APP"

codesign "${SIGN_FLAGS[@]}" --sign "$SIGN_ID" "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Downloader.xpc" 2>/dev/null || true
codesign "${SIGN_FLAGS[@]}" --sign "$SIGN_ID" "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Installer.xpc" 2>/dev/null || true
codesign "${SIGN_FLAGS[@]}" --sign "$SIGN_ID" "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate" 2>/dev/null || true
codesign "${SIGN_FLAGS[@]}" --sign "$SIGN_ID" "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app" 2>/dev/null || true
codesign "${SIGN_FLAGS[@]}" --sign "$SIGN_ID" "$APP/Contents/Frameworks/Sparkle.framework"
for swift_lib in "$APP"/Contents/Frameworks/libswift*.dylib; do
  [[ -e "$swift_lib" ]] || continue
  codesign "${SIGN_FLAGS[@]}" --sign "$SIGN_ID" "$swift_lib"
done
codesign "${SIGN_FLAGS[@]}" --sign "$SIGN_ID" \
  --entitlements "$SIGN_ENTITLEMENTS" "$APP"

if [[ "$SIGN_ENTITLEMENTS" == "dist/.portavoz-production.entitlements" ]]; then
  scripts/verify-cloudkit-capabilities.sh "$APP"
fi

codesign --verify --deep --strict --verbose=2 "$APP"

echo "OK → $APP (signature: $SIGN_ID)"
echo "Run it with: open $APP"
