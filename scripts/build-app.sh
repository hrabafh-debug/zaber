#!/bin/bash
# Builds and signs build/Zaber.app
set -euo pipefail
cd "$(dirname "$0")/.."
# A separate folder, so the build doesn't wait for tests running at the same time.
SCRATCH=.build-app
swift build -c release --product Zaber --scratch-path "$SCRATCH"
BIN="$(swift build -c release --scratch-path "$SCRATCH" --show-bin-path)"
# Assembled and signed aside: in a folder synced with iCloud the system adds attributes that signing refuses.
STAGE="$(mktemp -d)"; trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/Zaber.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Zaber" "$APP/Contents/MacOS/"
# Debug symbols contain paths to folders on this Mac.
strip -S -x "$APP/Contents/MacOS/Zaber"
cp Support/Info.plist "$APP/Contents/"
cp Support/Zaber.icns "$APP/Contents/Resources/"
cp -R Support/Art Support/en.lproj Support/cs.lproj "$APP/Contents/Resources/"
# A stable signature keeps the screen recording permission across rebuilds.
IDENTITY="${ZABER_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')}"
codesign --force --options runtime --entitlements Support/Zaber.entitlements --sign "${IDENTITY:--}" "$APP"
codesign --verify --strict "$APP"
mkdir -p build
rm -rf build/Zaber.app
mv "$APP" build/Zaber.app
echo "Done: build/Zaber.app"
