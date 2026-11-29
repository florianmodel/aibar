#!/bin/zsh
# Builds aibar.app into ./build and (optionally) launches it.
#   ./build.sh          build
#   ./build.sh run      build, quit the running copy, and open the new one
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
APP=build/aibar.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/aibar "$APP/Contents/MacOS/aibar"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# Sparkle (auto-updates). ditto keeps the framework's symlinks. aibar is not sandboxed, so the
# XPC services are not needed (Sparkle docs allow removing them) and we don't have to sign them.
mkdir -p "$APP/Contents/Frameworks"
SPARKLE=.build/release/Sparkle.framework
[[ -d "$SPARKLE" ]] || SPARKLE=$(find .build/artifacts -name Sparkle.framework -path '*macos*' -type d | head -1)
ditto "$SPARKLE" "$APP/Contents/Frameworks/Sparkle.framework"
rm -rf "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices" "$APP/Contents/Frameworks/Sparkle.framework/XPCServices"

# App Intents metadata (Spotlight / Shortcuts actions). Xcode normally does this; we do it by hand:
# 1) have the compiler emit "const values" for the intent types, 2) run Apple's metadata processor.
INT=.build/intents
rm -rf "$INT" && mkdir -p "$INT/out"
SDK=$(xcrun --show-sdk-path)
print -r -- '["AppIntent","SetFocusFilterIntent","EntityQuery","AppEntity","TransientEntity","AppEnum","AppShortcutProviding","AppShortcutsProvider","AnyResolverProviding","AppIntentsPackage","DynamicOptionsProvider","_IntentValueRepresentable","IntentValueQuery","Resolver"]' > "$INT/protocols.json"
xcrun swiftc -module-name aibar -target arm64-apple-macos14.0 -sdk "$SDK" -swift-version 5 -wmo -typecheck -F "$(dirname "$SPARKLE")" \
  Sources/aibar/*.swift -emit-const-values-path "$INT/aibar.swiftconstvalues" \
  -Xfrontend -const-gather-protocols-file -Xfrontend "$INT/protocols.json" 2>/dev/null
print -r -- "$PWD/$INT/aibar.swiftconstvalues" > "$INT/constvals.txt"
for f in Sources/aibar/*.swift; do print -r -- "$PWD/$f"; done > "$INT/sources.txt"
xcrun appintentsmetadataprocessor --output "$INT/out" \
  --toolchain-dir "$(dirname "$(dirname "$(dirname "$(xcrun --find swiftc)")")")" \
  --module-name aibar --sdk-root "$SDK" --xcode-version "$(xcodebuild -version | awk '/Build version/{print $3}')" \
  --platform-family macOS --deployment-target 14.0 --target-triple arm64-apple-macos14.0 \
  --source-file-list "$INT/sources.txt" --swift-const-vals-list "$INT/constvals.txt" --force 2>/dev/null
cp -R "$INT/out/Metadata.appintents" "$APP/Contents/Resources/"

# Signing, best first:
#  1. "Developer ID Application" or "Apple Development" (Apple-issued, has a Team ID). App Intents
#     (Spotlight actions, Focus filter) only connect to apps with a Team ID. A free Apple ID added in
#     Xcode → Settings → Accounts gives an "Apple Development" certificate.
#  2. The self-signed "aibar dev" identity: Accessibility grant survives rebuilds, no App Intents.
#  3. Ad-hoc: re-grant Accessibility after every build, no App Intents.
# Sparkle's nested code first (inside out), then the app.
sign_app() {
  local id=$1 sp="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
  codesign --force --sign "$id" "$sp/Autoupdate"
  codesign --force --sign "$id" "$sp/Updater.app"
  codesign --force --sign "$id" "$APP/Contents/Frameworks/Sparkle.framework"
  codesign --force --sign "$id" "$APP"
}
IDENTITIES=$(security find-identity -v -p codesigning)
IDENTITY=$(print -r -- "$IDENTITIES" | grep -oE '"(Developer ID Application|Apple Development): [^"]+"' | head -1 | tr -d '"' || true)
if [[ -n "$IDENTITY" ]]; then
  sign_app "$IDENTITY"
elif security find-identity -p codesigning | grep -q '"aibar dev"'; then
  IDENTITY="aibar dev"
  sign_app "$IDENTITY"
  echo "note: signed with self-signed 'aibar dev' — Spotlight actions and Focus filters need an Apple-issued identity"
else
  IDENTITY="ad-hoc"
  sign_app -
fi
echo "Signed with: $IDENTITY"
# Register with Launch Services so Spotlight and the aibar:// URL scheme find this copy.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP"
echo "Built $APP"

if [[ "${1:-}" == "run" ]]; then
  pkill -x aibar || true
  sleep 0.5
  open "$APP"
fi
