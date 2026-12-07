# Building and releasing aibar

## Build from source

```sh
./build.sh        # builds build/aibar.app
./build.sh run    # rebuilds, quits the running copy and opens the new one
swift test        # unit tests
```

Building needs Xcode (`swift`, `xcrun`, `xcodebuild`). `build.sh` signs with the first identity it finds:

1. An Apple-issued identity ("Developer ID Application" or "Apple Development"). Spotlight actions and the Focus filter need one; a free Apple ID added in Xcode under Settings > Accounts provides "Apple Development".
2. The self-signed "aibar dev" identity: the Accessibility grant survives rebuilds, but Spotlight actions and the Focus filter don't work.
3. Ad-hoc: Accessibility has to be granted again after every build.

## Release

One-time setup:

- A "Developer ID Application" certificate in the login keychain.
- Notary credentials: `xcrun notarytool store-credentials aibar-notary --apple-id <Apple ID> --team-id <TEAMID>` (with an app-specific password).
- Sparkle signing key: `.build/artifacts/sparkle/Sparkle/bin/generate_keys`, public key in `Resources/Info.plist` as `SUPublicEDKey`. Back up the private key (`generate_keys -x <file>`); without it, installed copies can't be updated.

Per release:

1. Bump `CFBundleShortVersionString` and `CFBundleVersion` in `Resources/Info.plist`, commit.
2. Run:
   ```sh
   DEVELOPER_ID="Developer ID Application: Name (TEAMID)" NOTARY_PROFILE=aibar-notary ./scripts/release.sh
   ```
   It checks the prerequisites, builds, signs the app and DMG, notarizes and staples, writes `build/releases/appcast.xml` and updates `Casks/aibar.rb`. It uploads nothing.
3. Commit the cask, `git tag v<version>`, push the branch and the tag.
4. Create the GitHub release `v<version>` with `build/releases/aibar-<version>.dmg` and `build/releases/appcast.xml`. The app reads `releases/latest/download/appcast.xml`, so the feed must be on the latest release.

Hosting: GitHub Releases (DMG and update feed), this repo as the Homebrew tap (`Casks/aibar.rb`), GitHub Pages from `/docs` for the landing page (`docs/index.html`).
