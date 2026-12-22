#!/bin/bash
# Builds a release binary and wraps it in $MACBAK_DIST/Macbak.app (default dist/, Apple silicon, macOS 14 or later).
# scripts/edition.sh says which build it is: the public one, or an organization's with its own name and settings.
# Signs with the release certificate (the keychain identity whose SHA-1 is CERT there) when this Mac has it, so every
# build is the same app to macOS permissions and to the updater. Only that certificate turns updates on: a build from
# source on another Mac, even with a certificate of the same name or one picked with MACBAK_SIGN_IDENTITY, carries no
# update setting and never replaces itself with a build signed by someone else.
set -euo pipefail
VERSION=0.11.2
BUILD=18
PUBLIC_ED_KEY="aLuGd26ThurOLARwj0nkGsPfLG790uqfk+WnGg06y6Y="
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
source scripts/edition.sh
FEED_URL="https://github.com/$REPOSITORY/releases/latest/download/appcast.xml"

DIST="${MACBAK_DIST:-$ROOT/dist}"
APP="$DIST/$APP_NAME.app"
# Replacing the bundle under a running copy can crash it.
if pgrep -f "^$APP/Contents/MacOS/Macbak( |$)" >/dev/null; then
    echo "Macbak is running from $APP. Quit it, or build elsewhere with MACBAK_DIST=<folder>." >&2
    exit 1
fi

swift build -c release --arch arm64
BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks"
cp "$BIN_DIR/Macbak" "$APP/Contents/MacOS/Macbak"
# Library validation is off (see the signing step), so dyld loads the first Sparkle.framework it finds along the rpaths.
# The linker adds the toolchain's folder under /Applications, which anyone in the admin group can create on a Mac without
# Xcode there; keep only the bundle's own folder and SIP-protected /usr/lib/swift, and stop if any other remains.
# Whole paths (they may hold spaces), read into a variable so an otool failure stops the build under `set -e`.
rpaths() { otool -l "$1" | sed -n 's/^ *path \(.*\) (offset [0-9]*)$/\1/p'; }
RPATHS="$(rpaths "$APP/Contents/MacOS/Macbak")"
while IFS= read -r rpath; do
    case "$rpath" in
        "" | "@executable_path/../Frameworks" | /usr/lib/swift) ;;
        *) install_name_tool -delete_rpath "$rpath" "$APP/Contents/MacOS/Macbak" ;;
    esac
done <<<"$RPATHS"
RPATHS="$(rpaths "$APP/Contents/MacOS/Macbak")"
if grep -vxF -e "@executable_path/../Frameworks" -e /usr/lib/swift <<<"$RPATHS" | grep -q .; then
    echo "an rpath outside the bundle and /usr/lib/swift is left in Macbak" >&2
    exit 1
fi
FW="$APP/Contents/Frameworks/Sparkle.framework"
ditto "$BIN_DIR/Sparkle.framework" "$FW"
# Only sandboxed apps need Sparkle's XPC services, and this app is not sandboxed.
rm -rf "$FW/Versions/B/XPCServices" "$FW/XPCServices"

PLIST="$APP/Contents/Info.plist"
# The bundle identifier keeps the app's first name so saved settings and check history carry over.
cat > "$PLIST" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Macbak</string>
<key>CFBundleIdentifier</key><string>local.roomloop.native</string>
<key>CFBundleName</key><string>Macbak</string>
<key>CFBundleDisplayName</key><string>Macbak</string>
<key>CFBundleDevelopmentRegion</key><string>ko</string>
<key>CFBundleLocalizations</key><array><string>ko</string></array>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIconName</key><string>AppIcon</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSAppleEventsUsageDescription</key><string>휴지통을 비울 때 Finder에 "휴지통 비우기"를 요청하고, 메모리 지도에서 "열린 탭 보기"나 "고른 탭 닫기"를 누를 때만 그 브라우저에 탭 목록을 묻거나 고른 탭을 닫습니다. 탭 제목과 주소는 저장하지 않습니다.</string>
</dict></plist>
PLIST
pb() { /usr/libexec/PlistBuddy -c "$1" "$PLIST"; }
pb "Add :CFBundleShortVersionString string $VERSION"
pb "Add :CFBundleVersion string $BUILD"
# The repository the app links to: release notes, and issues unless an edition names another.
pb "Add :MacbakRepository string $REPOSITORY"
pb "Add :MacbakBuildDate string $(date +%Y-%m-%d)"
if [ -n "$EDITION" ]; then
    pb "Set :CFBundleIdentifier $BUNDLE_ID"
    pb "Set :CFBundleName $APP_NAME"
    pb "Set :CFBundleDisplayName $APP_NAME"
    pb "Add :MacbakIssues string $ISSUES"
    pb "Add :MacbakIssuesPrivate bool true"
    pb "Add :MacbakManagedList string $(basename "$MANAGED_LIST")"
fi

# The icon, from the Icon Composer file. Assets.car holds the layered icon macOS 26 draws and flat images up to 1024 px
# for macOS 14 and 15 (CFBundleIconName); AppIcon.icns, at most 256 px, is for whatever reads only CFBundleIconFile.
RES="$APP/Contents/Resources"
ICON_PLIST="$(mktemp)"
mkdir -p "$RES"
xcrun actool Resources/AppIcon.icon --compile "$RES" --platform macosx --minimum-deployment-target 14.0 \
    --app-icon AppIcon --output-partial-info-plist "$ICON_PLIST" >/dev/null
rm -f "$ICON_PLIST"
# actool exits 0 even when it compiles nothing, as for a missing or broken icon file.
[ -f "$RES/Assets.car" ] && [ -f "$RES/AppIcon.icns" ] || { echo "actool did not compile Resources/AppIcon.icon" >&2; exit 1; }

SIGN_ID="${MACBAK_SIGN_IDENTITY:-$CERT}"
if security find-identity -p codesigning | grep -F -e "$SIGN_ID" >/dev/null; then
    if [ "$SIGN_ID" != "$CERT" ]; then
        echo "warning: signed with \"$SIGN_ID\", not the release certificate, so this build does not check for updates." >&2
    elif [ -n "$EDITION" ]; then
        pb "Add :MacbakUpdate string $UPDATE"
    elif [ -n "$PUBLIC_ED_KEY" ]; then
        pb "Add :SUFeedURL string $FEED_URL"
        pb "Add :SUPublicEDKey string $PUBLIC_ED_KEY"
        pb "Add :SUEnableAutomaticChecks bool true"
        pb "Add :SUScheduledCheckInterval integer 86400"
        pb "Add :SUAutomaticallyUpdate bool false"
        pb "Add :SUAllowsAutomaticUpdates bool true"
        pb "Add :SUEnableSystemProfiling bool false"
    else
        echo "warning: PUBLIC_ED_KEY is empty, so this build does not check for updates." >&2
    fi
else
    echo "warning: no signing identity \"$SIGN_ID\", so this build is ad-hoc signed and does not check for updates." >&2
    SIGN_ID="-"
fi

# Every version's notes, so the app can show the ones skipped by an update as well as its own.
mkdir -p "$RES/ReleaseNotes"
cp ReleaseNotes/v*.md "$RES/ReleaseNotes/"
if [ -n "$EDITION" ]; then
    cp "$MANAGED_LIST" "$RES/"
    # The updater runs this copy, which is sealed by the app's signature.
    cp tools/install.sh "$RES/"
fi

# Debug symbols carry the build machine's source and object paths; the app does not need them.
strip -S -x "$APP/Contents/MacOS/Macbak"
# Inside out, so each seal covers code that is already signed; --deep would re-sign the nested code with defaults.
# Hardened runtime everywhere: macOS then ignores DYLD_* variables and refuses debuggers and injected code, so nothing
# borrows the app's permissions (screen recording, Finder and browser control). The app's entitlements turn library
# validation off, because a self-signed or ad-hoc signature has no team ID and dyld would refuse the bundled Sparkle
# ("different Team IDs", measured 2026-12-18), and allow the Apple Events it sends through osascript.
for code in "$FW/Versions/B/Autoupdate" "$FW/Versions/B/Updater.app" "$FW"; do
    codesign --force --options runtime --sign "$SIGN_ID" "$code"
done
codesign --force --options runtime --entitlements "$ROOT/Resources/Macbak.entitlements" --sign "$SIGN_ID" "$APP"
# A list the app cannot read makes it protect everything, so such a build is of no use: stop here instead.
if [ -n "$EDITION" ] && ! "$APP/Contents/MacOS/Macbak" --check-managed-list; then
    rm -rf "$APP"
    echo "edition: the app cannot use $MANAGED_LIST" >&2
    exit 1
fi
echo "Built: $APP"
