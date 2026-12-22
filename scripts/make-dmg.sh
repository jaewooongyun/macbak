#!/bin/bash
# Builds $MACBAK_DIST/Macbak.app (default dist/) and packs it with an Applications link into Macbak-<version>.dmg there.
# An edition (scripts/edition.sh) has its own app name; the DMG keeps this one, since GitHub rewrites spaces in file names.
# The app is not notarized: on another Mac, macOS asks once before opening it.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
source scripts/edition.sh
DIST="${MACBAK_DIST:-$ROOT/dist}"

MACBAK_DIST="$DIST" bash scripts/build-app.sh
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$DIST/$APP_NAME.app/Contents/Info.plist")"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$DIST/$APP_NAME.app" "$STAGE/$APP_NAME.app"
ln -s /Applications "$STAGE/Applications"
DMG="$DIST/Macbak-$VERSION.dmg"
rm -f "$DMG"
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
hdiutil verify "$DMG" >/dev/null
echo "Built: $DMG"
