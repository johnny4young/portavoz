#!/bin/bash
# Verifies that an installed app can actually read and resolve its own payload.
#
# A staged resource bundle that keeps build-time owner-only modes, or that the
# generated SwiftPM accessor can only find through the build machine's absolute
# path, passes signing, notarization and Gatekeeper and then ends the app at a
# user's first recording. Both states fail here instead.
set -euo pipefail
unset CDPATH
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

APP="${1:-}"
if [[ -z "$APP" || ! -d "$APP" ]]; then
  echo "Usage: scripts/verify-app-payload.sh <Portavoz.app>" >&2
  exit 64
fi

UNREADABLE="$(find "$APP" ! -perm -o+r -o -type d ! -perm -o+x | head -5)"
if [[ -n "$UNREADABLE" ]]; then
  echo "Payload entries the installing user cannot read:" >&2
  # Paths inside the app are public product structure, not user data.
  printf '%s\n' "$UNREADABLE" >&2
  exit 65
fi

# The model sits at the bundle root (Xcode 26 SwiftPM) or under
# Contents/Resources (Xcode 27 Swift Build); the app resolves either layout.
CLASSIFIER="$APP/Contents/Resources/Portavoz_IntelligenceKit.bundle"
if [[ ! -d "$CLASSIFIER/PortavozLiveQuestionClassifier.mlmodelc" \
      && ! -d "$CLASSIFIER/Contents/Resources/PortavozLiveQuestionClassifier.mlmodelc" ]]; then
  echo "The app is missing its staged Apuntador question classifier." >&2
  exit 65
fi

MLX_BUNDLE="$APP/Contents/Resources/mlx-swift_Cmlx.bundle"
METALLIB="$MLX_BUNDLE/Contents/Resources/default.metallib"
if [[ ! -f "$METALLIB" ]]; then
  METALLIB="$MLX_BUNDLE/default.metallib"
fi
if ! "$ROOT/scripts/build-mlx-metallib.sh" --verify "$METALLIB"; then
  exit 65
fi

# Checked statically: the build Mac's own /usr/lib/swift copy would let the
# launch below pass without them.
if ! "$ROOT/scripts/swift-backdeploy-libs.sh" --verify "$APP"; then
  exit 65
fi

# The app itself reports which bundle it resolved. Anything outside this copy
# means the install depends on the build machine's directories.
if ! STATUS="$("$APP/Contents/MacOS/portavoz-app" --bundled-assets-status)"; then
  echo "The app could not resolve its bundled assets:" >&2
  printf '%s\n' "$STATUS" >&2
  exit 65
fi
RESOLVED="$(printf '%s\n' "$STATUS" | sed -n 's/^classifierBundle=//p')"
REAL_APP="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$APP")"
REAL_RESOLVED="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "${RESOLVED:-/nonexistent}")"
if [[ "$REAL_RESOLVED" != "$REAL_APP/"* ]]; then
  echo "The app resolved its classifier outside its own payload: $RESOLVED" >&2
  exit 65
fi
# Here-strings, not pipes: under pipefail, a writer cut off by grep -q fails the check.
if ! grep -q '^classifierLoadable=true$' <<<"$STATUS"; then
  echo "The app resolved its classifier bundle but could not load the model." >&2
  exit 65
fi
if ! grep -q '^displayFontRegistered=true$' <<<"$STATUS"; then
  echo "The app could not register its bundled display font." >&2
  exit 65
fi

# The command-line tool is the app executable started through a bundled link
# (D582); Homebrew and the Settings install both point at it, so it must answer
# an MCP handshake without creating a library on disk.
HELPER="$APP/Contents/Helpers/portavoz-cli"
if [[ ! -L "$HELPER" || "$(readlink "$HELPER")" != "../MacOS/portavoz-app" ]]; then
  echo "The app is missing its command-line tool link." >&2
  exit 65
fi
SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT
HANDSHAKE='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"verify-app-payload","version":"1"}}}'
REPLY="$(printf '%s\n' "$HANDSHAKE" | "$HELPER" mcp --db :memory: 2>/dev/null || true)"
if ! grep -q '"serverInfo"' <<<"$REPLY"; then
  echo "The bundled command-line tool did not answer an MCP handshake." >&2
  exit 65
fi
if printf '%s\n' "$HANDSHAKE" | "$HELPER" mcp --db "$SCRATCH/missing.sqlite" >/dev/null 2>&1 || [[ -e "$SCRATCH/missing.sqlite" ]]; then
  echo "The bundled command-line tool created or accepted a missing read-only library." >&2
  exit 65
fi

echo "OK → $APP reads its own payload, resolves its bundled classifier and display font, and serves its command-line tool."
