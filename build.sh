#!/bin/bash
# Builds DroidMac.app from this folder.
#
#   ./build.sh              build ./build/DroidMac.app
#   ./build.sh --install    build, then copy it to /Applications
#
# DroidMac needs Mac.apk installed (normally /Applications/Mac.apk.app). It uses
# Mac.apk's runtime and install pipeline; it never opens the Mac.apk app itself.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release --product DroidMac
BIN_DIR="$(swift build -c release --show-bin-path)"

APP="build/DroidMac.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN_DIR/DroidMac" "$APP/Contents/MacOS/DroidMac"
cp "Resources/Info.plist" "$APP/Contents/Info.plist"
cp "DroidMac.icns" "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

xattr -cr "$APP" 2>/dev/null || true
codesign --force --sign - "$APP" >/dev/null
echo "Built $APP"

if [ "${1:-}" = "--install" ]; then
    rm -rf "/Applications/DroidMac.app"
    cp -R "$APP" "/Applications/DroidMac.app"
    codesign --force --sign - "/Applications/DroidMac.app" >/dev/null
    LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister"
    [ -x "$LSREGISTER" ] && "$LSREGISTER" -f "/Applications/DroidMac.app" || true
    echo "Installed /Applications/DroidMac.app"
fi
