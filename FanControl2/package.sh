#!/bin/bash
# Builds build/FanControl-<version>.zip: the app without anyone's certificate, plus install.sh,
# which signs it on the user's Mac.
set -euo pipefail
cd "$(dirname "$0")"
IDENTITY=- ./build.sh release
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)"
NAME="FanControl-$VERSION"
rm -rf "build/$NAME" "build/$NAME.zip"
mkdir "build/$NAME"
cp -R build/FanControl.app dist/install.sh dist/INSTALL.txt ../LICENSE "build/$NAME/"
(cd build && zip -qryX "$NAME.zip" "$NAME")
echo "Packaged build/$NAME.zip"
