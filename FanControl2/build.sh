#!/bin/bash
# Builds FanControl.app: AppKit menu-bar app + `fand` root daemon (registered via SMAppService).
# Swift 6, Apple Silicon only, macOS 27+. Signed with your Apple Development identity
# (SMAppService daemons must be signed by a real team, not ad-hoc).
#   ./build.sh          release build
#   ./build.sh debug    adds developer flags (--snapshot, --ping, --fan-test, …)
set -euo pipefail
MODE="${1:-release}"
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
IDENTITY="${IDENTITY:-Apple Development}"

APP=build/FanControl.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Library/LaunchDaemons" "$APP/Contents/Resources"

FLAGS=(-Osize -wmo -swift-version 6 -target arm64-apple-macos27.0 -framework IOKit)
[ "$MODE" = debug ] && FLAGS+=(-D DEBUG)
xcrun swiftc "${FLAGS[@]}" Sources/Core/*.swift Sources/Daemon/main.swift -o "$APP/Contents/MacOS/fand"
xcrun swiftc "${FLAGS[@]}" -framework ServiceManagement Sources/Core/*.swift Sources/App/*.swift -o "$APP/Contents/MacOS/FanControl"

[ "$MODE" = release ] && strip -x "$APP/Contents/MacOS/fand" "$APP/Contents/MacOS/FanControl"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp ../LICENSE "$APP/Contents/Resources/"
cp Resources/local.fancontrol.fand.plist "$APP/Contents/Library/LaunchDaemons/"

codesign --force --options runtime --sign "$IDENTITY" --identifier local.fancontrol.fand "$APP/Contents/MacOS/fand"
codesign --force --options runtime --sign "$IDENTITY" "$APP"
echo "Built $APP ($MODE)"
