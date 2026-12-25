#!/bin/bash
# Signs FanControl with your own Apple Development certificate and installs it.
#   bash install.sh
# Optional: IDENTITY=<certificate name or SHA-1>   DEST=<folder, default /Applications>
set -euo pipefail
cd "$(dirname "$0")"
SRC="$PWD/FanControl.app"
DEST="${DEST:-/Applications}"
APP="$DEST/FanControl.app"
fail() { echo "Error: $*" >&2; exit 1; }

[ "$(uname -m)" = arm64 ] || fail "FanControl needs an Apple Silicon Mac."
[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 27 ] || fail "FanControl needs macOS 27 or later."
[ -d "$SRC" ] || fail "FanControl.app must be next to this script."

IDENTITY="${IDENTITY:-$(security find-identity -v -p codesigning | awk '/"Apple Development:/ { print $2; exit }')}"
[ -n "$IDENTITY" ] || fail "no Apple Development certificate found.
Open Xcode > Settings > Accounts, add your Apple ID, then
Manage Certificates > + > Apple Development, and run this script again."

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
NEW="$TMP/FanControl.app"
ditto "$SRC" "$NEW"
# You are about to sign this copy yourself; drop its "downloaded from the internet" mark.
xattr -dr com.apple.quarantine "$NEW" 2>/dev/null || true
codesign --force --options runtime --sign "$IDENTITY" --identifier local.fancontrol.fand "$NEW/Contents/MacOS/fand"
codesign --force --options runtime --sign "$IDENTITY" "$NEW"
codesign --verify --deep --strict "$NEW"
TEAM="$(codesign -dv "$NEW" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
[[ "$TEAM" =~ ^[A-Z0-9]+$ ]] || fail "that certificate has no Team ID; use an Apple Development one."

if [ -e "$APP" ]; then
    read -r -p "Replace the existing $APP? [y/N] " answer
    case "$answer" in y|Y) ;; *) echo "Nothing changed."; exit 0 ;; esac
    pgrep -f "^$APP/Contents/MacOS/FanControl" >/dev/null && fail "quit FanControl first (menu bar > Quit FanControl), then run this again."
    rm -rf "$APP"
fi
ditto "$NEW" "$APP"
echo "Installed $APP"
echo "Open it, then allow FanControl in System Settings > General > Login Items."
