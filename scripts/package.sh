#!/bin/zsh
# Packages build/aibar.app into build/aibar-<version>.dmg (drag-to-Applications layout).
#   ./build.sh && ./scripts/package.sh
# Optional environment:
#   DEVELOPER_ID   "Developer ID Application: Name (TEAMID)". Re-signs the app with hardened runtime.
#   NOTARY_PROFILE Profile from `xcrun notarytool store-credentials`. Requires DEVELOPER_ID.
#                  Submits the DMG for notarization, waits, then staples the ticket.
set -euo pipefail
cd "$(dirname "$0")/.."

APP=build/aibar.app
if [[ ! -d "$APP" ]]; then
  echo "error: $APP not found. Run ./build.sh first." >&2
  exit 1
fi

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
DMG="build/aibar-$VERSION.dmg"
STAGE="build/dmg-staging"
echo "Packaging aibar $VERSION"

if [[ -n "${DEVELOPER_ID:-}" ]]; then
  echo "Signing $APP with: $DEVELOPER_ID"
  # Inside out: Sparkle's helpers, the framework, then the app (no --deep).
  SPB="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
  SIGN=(codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID")
  for x in "$SPB"/XPCServices/*.xpc(N); do "${SIGN[@]}" "$x"; done
  "${SIGN[@]}" "$SPB/Autoupdate"
  "${SIGN[@]}" "$SPB/Updater.app"
  "${SIGN[@]}" "$APP/Contents/Frameworks/Sparkle.framework"
  "${SIGN[@]}" --entitlements Resources/aibar.entitlements "$APP"
  codesign --verify --deep --strict "$APP"
else
  echo "warning: DEVELOPER_ID is not set. The app keeps its local signature and the DMG will only run on this Mac (Gatekeeper will block it elsewhere)." >&2
fi

# Staging folder: the app plus a symlink to /Applications for drag-to-install.
rm -rf "$STAGE"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/aibar.app"
ln -s /Applications "$STAGE/Applications"

rm -f "$DMG"
hdiutil create -volname "aibar $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
rm -rf "$STAGE"
# Sign the disk image too, so Gatekeeper can check the DMG itself before it is opened.
[[ -n "${DEVELOPER_ID:-}" ]] && codesign --force --timestamp --sign "$DEVELOPER_ID" "$DMG"
echo "Created $DMG"

if [[ -n "${DEVELOPER_ID:-}" && -n "${NOTARY_PROFILE:-}" ]]; then
  echo "Submitting $DMG for notarization (profile: $NOTARY_PROFILE)"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
fi

echo "SHA256 $(shasum -a 256 "$DMG" | awk '{print $1}')  $DMG"
