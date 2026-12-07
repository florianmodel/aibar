#!/bin/zsh
# One command per release: checks every prerequisite first, then builds, signs, notarizes,
# writes the appcast and prints the cask checksum. Publishes nothing: uploading is a manual step.
#   DEVELOPER_ID="Developer ID Application: Name (TEAMID)" NOTARY_PROFILE=aibar-notary ./scripts/release.sh
# Version: bump CFBundleShortVersionString and CFBundleVersion in Resources/Info.plist first.
#
# Hosting (all on github.com/florianmodel/aibar, which must be public):
#   - DMG + appcast.xml: GitHub Releases (SUFeedURL reads releases/latest/download/appcast.xml)
#   - Homebrew: this repo is the tap:
#       brew tap florianmodel/aibar https://github.com/florianmodel/aibar && brew install --cask aibar
#   - Landing page: GitHub Pages, Settings > Pages > Deploy from branch main, folder /docs
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
fail=0
check() { if eval "$2" >/dev/null 2>&1; then echo "ok    $1"; else echo "MISSING $1 — $3"; fail=1; fi }

echo "Preflight for aibar $VERSION"
check "Developer ID certificate" \
  '[[ -n "${DEVELOPER_ID:-}" ]] && security find-identity -v -p codesigning | grep -qF "$DEVELOPER_ID"' \
  'Xcode > Settings > Accounts > Manage Certificates > + Developer ID Application, then set DEVELOPER_ID'
check "Notary credentials" \
  '[[ -n "${NOTARY_PROFILE:-}" ]] && xcrun notarytool history --keychain-profile "$NOTARY_PROFILE"' \
  'xcrun notarytool store-credentials aibar-notary --apple-id <id> --team-id <TEAMID>, then set NOTARY_PROFILE'
check "Sparkle public key in Info.plist" \
  '! grep -q REPLACE_WITH_PUBLIC_ED_KEY Resources/Info.plist' \
  'run .build/artifacts/sparkle/Sparkle/bin/generate_keys and paste the public key as SUPublicEDKey'
check "Version not released yet" \
  '! git rev-parse -q --verify "refs/tags/v$VERSION"' \
  "tag v$VERSION exists: bump the version in Resources/Info.plist"
check "Clean working tree" '[[ -z "$(git status --porcelain)" ]]' 'commit or stash changes first'
check "Tests pass" 'swift test' 'run swift test and fix the failures'
(( fail == 0 )) || { echo "Fix the items above, then run again."; exit 1; }

./build.sh
./scripts/package.sh
spctl --assess --type open --context context:primary-signature -v "build/aibar-$VERSION.dmg"
mkdir -p build/releases
cp "build/aibar-$VERSION.dmg" build/releases/
./scripts/appcast.sh "$VERSION"

SHA=$(shasum -a 256 "build/aibar-$VERSION.dmg" | awk '{print $1}')
# The repo is its own Homebrew tap: point the cask at this release.
sed -i '' -e "s/^  version \".*\"/  version \"$VERSION\"/" -e "s/^  sha256 \".*\"/  sha256 \"$SHA\"/" Casks/aibar.rb
cat <<EON

Ready to publish aibar $VERSION (nothing has been uploaded):
  1. git tag v$VERSION && git push origin v$VERSION
  2. Create the GitHub release v$VERSION; upload build/releases/aibar-$VERSION.dmg and build/releases/appcast.xml
  3. Commit and push Casks/aibar.rb (already updated to $VERSION) so brew picks it up
EON
