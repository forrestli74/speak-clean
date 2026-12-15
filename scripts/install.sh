#!/usr/bin/env bash
#
# Build SpeakClean locally, sign it with the stable "SpeakClean Dev"
# certificate, replace the installed app bundle, and relaunch it.
#
# Usage:
#   scripts/install.sh
#   INSTALL_DIR="$HOME/Applications" scripts/install.sh
#   SIGN_ID="SpeakClean Dev" VERSION=0.2.0 scripts/install.sh
#   NO_LAUNCH=1 scripts/install.sh
#
set -euo pipefail

cd "$(dirname "$0")/.."

# Configuration with overridable defaults
APP_NAME="SpeakClean"
EXECUTABLE="speak-clean"
SIGN_ID="${SIGN_ID:-SpeakClean Dev}"
REQUIRE_SIGN_ID="${REQUIRE_SIGN_ID:-1}"
INSTALL_DIR="${INSTALL_DIR:-/Applications}"
TARGET_APP="${INSTALL_DIR}/${APP_NAME}.app"
BUILT_APP="build/${APP_NAME}.app"
NO_LAUNCH="${NO_LAUNCH:-0}"

# Verify the signing identity exists before building so we don't overwrite
# the installed app with an ad-hoc build (which would reset TCC permissions).
if [[ "$REQUIRE_SIGN_ID" == "1" ]]; then
    if ! security find-identity -v -p codesigning | grep -Fq "\"${SIGN_ID}\""; then
        echo "error: signing identity '${SIGN_ID}' not found in keychain" >&2
        echo "hint: check 'security find-identity -v -p codesigning' or override SIGN_ID" >&2
        exit 1
    fi
fi

# Build and sign the release .app bundle
echo "==> building and signing with '${SIGN_ID}'"
SIGN_ID="$SIGN_ID" REQUIRE_SIGN_ID="$REQUIRE_SIGN_ID" scripts/build-app.sh

if [[ ! -d "$BUILT_APP" ]]; then
    echo "error: built app not found at ${BUILT_APP}" >&2
    exit 1
fi

# Stop any running instance before replacing the bundle
if pgrep -x "$EXECUTABLE" >/dev/null 2>&1; then
    echo "==> stopping running ${APP_NAME}"
    pkill -x "$EXECUTABLE" || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        if ! pgrep -x "$EXECUTABLE" >/dev/null 2>&1; then
            break
        fi
        sleep 0.2
    done
fi

# Replace the installed bundle cleanly using ditto so the code signature stays intact
echo "==> installing to ${TARGET_APP}"
mkdir -p "$INSTALL_DIR"
rm -rf "$TARGET_APP"
ditto "$BUILT_APP" "$TARGET_APP"

# Clear any quarantine attribute just in case
xattr -dr com.apple.quarantine "$TARGET_APP" 2>/dev/null || true

# Verify the installed bundle signature
codesign --verify --deep --strict "$TARGET_APP"

# Relaunch the app unless disabled
if [[ "$NO_LAUNCH" != "1" ]]; then
    echo "==> launching ${TARGET_APP}"
    open "$TARGET_APP"
fi

echo ""
echo "installed ${TARGET_APP}"
