# aibar

aibar is a small AI prompt field that lives inside the macOS Dock. Type a prompt, press Return, and it runs in a local agent CLI on your Mac: Claude Code, ChatGPT (Codex) or Gemini CLI. It sends prompts to the agent CLI you already have installed, which does the work in the project you pick.

## Features

- Prompt field inside the Dock, next to your apps
- Claude Code, ChatGPT (Codex) and Gemini CLI as agents
- Per-agent projects, taken from your Claude and Codex history
- Conversation history, with resume and a handoff to Terminal
- Spotlight actions "Ask Claude Code" and "Ask ChatGPT"
- URL scheme: `aibar://ask?agent=codex&q=…`
- Global shortcut: ⌃⌥Space

## Requirements

- macOS 14 (Sonoma) or later
- At least one agent: a Claude Code, Codex or Gemini CLI install, or the ChatGPT app

## Build from source

```sh
./build.sh        # builds build/aibar.app
./build.sh run    # rebuilds, quits the running copy and opens the new one
```

Building needs Xcode, since the script uses `swift`, `xcrun` and `xcodebuild`. If the self-signed "aibar dev" identity is missing from your keychain, the script falls back to ad-hoc signing. You will then have to grant Accessibility again after each build.

## Permissions

aibar needs **Accessibility** access to find the Dock and reserve room in it. Grant it in System Settings > Privacy & Security > Accessibility.

**Full access** is an agent setting. When it is on, the agent runs without permission checks, so it can edit files and run commands in the chosen project without asking.

## Uninstall

1. Choose **Remove space from Dock** in the aibar menu to restore your Dock.
2. Quit aibar.
3. Delete `aibar.app` from Applications.
4. Optional: delete `~/Library/Application Support/aibar` and `~/Library/Preferences/dev.aibar.app.plist`.

## Packaging

```sh
./build.sh
./scripts/package.sh
```

This creates `build/aibar-<version>.dmg` with an Applications shortcut. To sign and notarize, set your credentials first:

```sh
DEVELOPER_ID="Developer ID Application: Name (TEAMID)" \
NOTARY_PROFILE="my-profile" \
./scripts/package.sh
```

`NOTARY_PROFILE` is a profile created with `xcrun notarytool store-credentials`. Without `DEVELOPER_ID`, the DMG runs only on the Mac that built it.

The Homebrew cask template is in `Casks/aibar.rb`.

## License

MIT. See [LICENSE](LICENSE).
