#!/bin/bash
# Cuts a release: version-stamps the bundle, builds the DMG, generates the
# Sparkle appcast with the release's notes, and fills in the Homebrew cask. Everything lands in
# dist/release/ ready to attach to the GitHub release.
#
#   scripts/make-release.sh 0.1.0
#
# For a real (distributable) release also export:
#   PORTAVOZ_SIGN_IDENTITY="Developer ID Application: …"
#   PORTAVOZ_NOTARY_PROFILE=<notarytool keychain profile>
#   PORTAVOZ_PROVISIONING_PROFILE=<Developer ID .provisionprofile with CloudKit + APNs>
#   PORTAVOZ_POLAR_ORGANIZATION_ID=<Polar organization UUID>
#   PORTAVOZ_POLAR_BENEFIT_ID=<Polar license key benefit UUID>
#   PORTAVOZ_POLAR_CHECKOUT_URL=<Polar checkout https:// URL>
#
# Publishing checklist afterwards:
#   1. git tag v<version> && push (repo + tag)
#   2. gh release create v<version> dist/release/Portavoz-<version>.dmg dist/release/appcast.xml
#   3. gh workflow run update-cask.yml -f tag=v<version>  (bumps johnny4young/homebrew-tap)
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?usage: scripts/make-release.sh <version>}"
BUILD="${PORTAVOZ_BUILD:-$(date +%Y%m%d%H%M)}"
GENERATE_APPCAST="${GENERATE_APPCAST:-$HOME/.local/bin/generate_appcast}"
SOURCE_COMMIT="${PORTAVOZ_RELEASE_COMMIT:?A release requires PORTAVOZ_RELEASE_COMMIT}"

if [[ ! "$SOURCE_COMMIT" =~ ^[0-9a-f]{40}$ ]]; then
  echo "PORTAVOZ_RELEASE_COMMIT must be one full lowercase Git SHA." >&2
  exit 64
fi
require_exact_source_checkout() {
  local phase="$1"
  if [[ "$(git rev-parse HEAD)" != "$SOURCE_COMMIT" ]]; then
    echo "PORTAVOZ_RELEASE_COMMIT does not match HEAD at $phase." >&2
    exit 64
  fi
  if [[ -n "$(git status --porcelain --untracked-files=no)" ]]; then
    echo "A release requires a clean tracked worktree at $phase." >&2
    exit 64
  fi
}

require_exact_source_checkout "preflight"

# Before the EXIT trap below: with one set, macOS bash 3.2 exits 0 when a :? check fails.
: "${PORTAVOZ_PROVISIONING_PROFILE:?A release requires the Developer ID CloudKit provisioning profile}"
: "${PORTAVOZ_SIGN_IDENTITY:?A release requires a Developer ID Application identity}"
: "${PORTAVOZ_NOTARY_PROFILE:?A release requires a notarytool keychain profile}"
: "${PORTAVOZ_POLAR_ORGANIZATION_ID:?A release requires PORTAVOZ_POLAR_ORGANIZATION_ID}"
: "${PORTAVOZ_POLAR_BENEFIT_ID:?A release requires PORTAVOZ_POLAR_BENEFIT_ID}"
: "${PORTAVOZ_POLAR_CHECKOUT_URL:?A release requires PORTAVOZ_POLAR_CHECKOUT_URL}"

# Before the long build, because a release with no notes would stop only after notarizing.
NOTES_DRAFT="$(mktemp)"
trap 'rm -f "$NOTES_DRAFT"' EXIT
node scripts/release_notes.mjs --changelog CHANGELOG.md --version "$VERSION" --output "$NOTES_DRAFT"

if [[ "$PORTAVOZ_SIGN_IDENTITY" == "-" ]]; then
  echo "A release cannot use an ad-hoc signing identity." >&2
  exit 64
fi
SIGN_VERIFY_ARGS=(
  --identity "$PORTAVOZ_SIGN_IDENTITY"
  --mode release
  --provisioning-profile "$PORTAVOZ_PROVISIONING_PROFILE"
)
if [[ "${PORTAVOZ_ALLOW_LEGACY_SUB_CA:-0}" == "1" ]]; then
  SIGN_VERIFY_ARGS+=(--allow-legacy-sub-ca)
fi
node scripts/verify_signing_identity.mjs "${SIGN_VERIFY_ARGS[@]}"
if [[ ! -x "$GENERATE_APPCAST" ]]; then
  echo "A release requires an executable generate_appcast at $GENERATE_APPCAST." >&2
  exit 64
fi
if ! LC_ALL=C grep -aqF 'sparkle:bundleIdentifier' "$GENERATE_APPCAST"; then
  echo "A release requires Sparkle 2.11.0+ generate_appcast (with sparkle:bundleIdentifier support) at $GENERATE_APPCAST." >&2
  exit 64
fi
if [[ -L assets/sparkle-public-key || ! -f assets/sparkle-public-key || ! "$(cat assets/sparkle-public-key)" =~ ^[A-Za-z0-9+/]{43}=$ ]]; then
  echo "A release requires a base64 32-byte Ed25519 key in assets/sparkle-public-key." >&2
  exit 64
fi

PORTAVOZ_RELEASE_COMMIT="$SOURCE_COMMIT" \
  PORTAVOZ_REQUIRE_CLOUDKIT_PROFILE=1 \
  PORTAVOZ_REQUIRE_POLAR_PINS=1 \
  PORTAVOZ_POLAR_ORGANIZATION_ID="$PORTAVOZ_POLAR_ORGANIZATION_ID" \
  PORTAVOZ_POLAR_BENEFIT_ID="$PORTAVOZ_POLAR_BENEFIT_ID" \
  PORTAVOZ_POLAR_CHECKOUT_URL="$PORTAVOZ_POLAR_CHECKOUT_URL" \
  PORTAVOZ_BUILD_RELEASE_DATE="${PORTAVOZ_BUILD_RELEASE_DATE:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}" \
  scripts/make-app.sh --release --version "$VERSION" --build "$BUILD"
# Refuse notarization if the long app build observed or ended beside a changed
# tracked checkout. Otherwise the stamped commit could name adjacent source.
require_exact_source_checkout "post-build verification"
# The marker above cannot tell one Sparkle patch release from another. Now that
# the build has fetched the pinned Sparkle, the signer has to be that exact tool.
PINNED_APPCAST="${PORTAVOZ_SCRATCH:-.build}/artifacts/sparkle/Sparkle/bin/generate_appcast"
if ! cmp -s "$GENERATE_APPCAST" "$PINNED_APPCAST"; then
  echo "$GENERATE_APPCAST is not the generate_appcast of the pinned Sparkle. Copy $PINNED_APPCAST over it." >&2
  exit 64
fi
# The stripped app symbolicates only with this build's dSYM. It stays out of
# dist/release, which generate_appcast scans and the next release replaces.
DSYM_ARCHIVE="dist/dsym/Portavoz-$VERSION-$BUILD.app.dSYM"
mkdir -p dist/dsym
rm -rf "$DSYM_ARCHIVE"
cp -R dist/Portavoz.app.dSYM "$DSYM_ARCHIVE"
scripts/make-dmg.sh --skip-build

RELEASE_DIR=dist/release
rm -rf "$RELEASE_DIR"
mkdir -p "$RELEASE_DIR"
mv "dist/Portavoz-$VERSION.dmg" "$RELEASE_DIR/"

# generate_appcast pairs notes with the archive of the same name.
NOTES="$RELEASE_DIR/Portavoz-$VERSION.html"
cp "$NOTES_DRAFT" "$NOTES"

# Sparkle appcast (EdDSA-signed with the 'portavoz' Keychain key).
"$GENERATE_APPCAST" --account portavoz --embed-release-notes "$RELEASE_DIR"
node scripts/verify_release_appcast.mjs \
  --appcast "$RELEASE_DIR/appcast.xml" \
  --version "$VERSION" \
  --build "$BUILD" \
  --dmg "$RELEASE_DIR/Portavoz-$VERSION.dmg" \
  --notes "$NOTES" \
  --public-key assets/sparkle-public-key

# Homebrew cask with real version + sha256.
SHA256="$(shasum -a 256 "$RELEASE_DIR/Portavoz-$VERSION.dmg" | cut -d' ' -f1)"
scripts/render-cask.sh "$VERSION" "$SHA256" > "$RELEASE_DIR/portavoz.rb"

echo ""
echo "Release $VERSION ready in $RELEASE_DIR/:"
ls -la "$RELEASE_DIR"
echo "Crash symbols: $DSYM_ARCHIVE"
