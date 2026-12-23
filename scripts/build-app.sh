#!/bin/bash
# Sestaví a podepíše build/Zaber.app
set -euo pipefail
cd "$(dirname "$0")/.."
# Vlastní složka, aby sestavení nečekalo na souběžné testy.
SCRATCH=.build-app
swift build -c release --product Zaber --scratch-path "$SCRATCH"
BIN="$(swift build -c release --scratch-path "$SCRATCH" --show-bin-path)"
APP="build/Zaber.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Zaber" "$APP/Contents/MacOS/"
# Ladicí symboly obsahují cesty ke složkám na tomto Macu.
strip -S -x "$APP/Contents/MacOS/Zaber"
cp Support/Info.plist "$APP/Contents/"
cp Support/Zaber.icns "$APP/Contents/Resources/"
cp -R Support/Art "$APP/Contents/Resources/"
# Stálý podpis drží povolení k záznamu obrazovky i po novém sestavení.
IDENTITY="${ZABER_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')}"
codesign --force --options runtime --entitlements Support/Zaber.entitlements --sign "${IDENTITY:--}" "$APP"
codesign --verify --strict "$APP"
echo "Hotovo: $APP"
