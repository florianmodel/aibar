#!/bin/zsh
# Generates/updates appcast.xml for notarised DMGs using Sparkle's generate_appcast.
#
# One-time setup:
#   1. Run Sparkle's key tool:  .build/artifacts/sparkle/Sparkle/bin/generate_keys
#      (the private EdDSA key is stored in your login keychain; it prints the public key).
#   2. Paste the public key into Resources/Info.plist as the SUPublicEDKey value
#      (replace REPLACE_WITH_PUBLIC_ED_KEY). Until then the updater stays disabled.
#
# Per release:
#   ./build.sh && DEVELOPER_ID=... NOTARY_PROFILE=... ./scripts/package.sh
#   cp build/aibar-<version>.dmg build/releases/
#   ./scripts/appcast.sh <version>
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=${1:-$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)}
TOOL=.build/artifacts/sparkle/Sparkle/bin/generate_appcast
DIR=build/releases
if [[ ! -x "$TOOL" ]]; then echo "error: $TOOL not found. Run swift build first." >&2; exit 1; fi
if grep -q REPLACE_WITH_PUBLIC_ED_KEY Resources/Info.plist; then
  echo "warning: SUPublicEDKey is still the placeholder; see setup at the top of this script." >&2
fi
mkdir -p "$DIR"
ls "$DIR"/*.dmg >/dev/null 2>&1 || { echo "error: put the notarised DMG in $DIR/" >&2; exit 1; }

"$TOOL" --download-url-prefix "https://github.com/florianmodel/aibar/releases/download/v$VERSION/" "$DIR"

cat <<EOF

Wrote $DIR/appcast.xml. Next steps:
  1. Create the GitHub release v$VERSION and upload $DIR/aibar-$VERSION.dmg
  2. Upload $DIR/appcast.xml to the same release (the app reads
     releases/latest/download/appcast.xml, so it must be on the latest release)
EOF
