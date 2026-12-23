#!/bin/bash
# Sestaví dist/Zaber-<verze>.dmg ke zveřejnění.
# Podpis je místní (ad hoc), aby se do souboru nedostaly osobní údaje z vývojářského certifikátu.
set -euo pipefail
cd "$(dirname "$0")/.."
ZABER_SIGN_IDENTITY=- scripts/build-app.sh
VERSION="$(plutil -extract CFBundleShortVersionString raw Support/Info.plist)"
STAGE="$(mktemp -d)"; trap 'rm -rf "$STAGE"' EXIT
ditto build/Zaber.app "$STAGE/Záběr.app"
ln -s /Applications "$STAGE/Applications"
mkdir -p dist
hdiutil create -quiet -ov -volname "Záběr" -srcfolder "$STAGE" -format UDZO "dist/Zaber-$VERSION.dmg"
shasum -a 256 "dist/Zaber-$VERSION.dmg"
