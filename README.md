# aibar

aibar is a small AI prompt field that lives inside the macOS Dock. Type a prompt, press Return, and it runs in a local agent CLI on your Mac: Claude Code, ChatGPT (Codex) or Gemini CLI. It sends prompts to the agent CLI you already have installed, which does the work in the project you pick.

![aibar in the Dock: typing a prompt, Claude Code answering, switching to ChatGPT](docs/demo.gif)

[Watch in higher quality (MP4)](docs/demo.mp4)

## Features

- Prompt field inside the Dock, next to your apps. It reserves room with Dock spacers, which you can undo from the menu.
- Claude Code, ChatGPT (Codex, also found inside the ChatGPT app's bundled CLI) and Gemini CLI. Click the agent icon to switch.
- Per-agent projects from your Claude and Codex history, shown as a folder chip
- Status chip: Working, Approve, Done or Failed
- Approvals: when the agent is blocked from a tool, allow it once or always for that folder. You can also retry with full access.
- Conversation history with resume, and "Open in Terminal" to continue a conversation there
- "Copy answer" for the agent's last reply
- Dictation (mic button, uses macOS Dictation); drag files onto the field to insert their paths
- Spotlight and Shortcuts actions: "Ask Claude Code", "Ask ChatGPT", "Ask Gemini"
- Focus filter: pick the agent and project for each macOS Focus
- URL scheme: `aibar://ask?agent=codex&q=…`
- Global shortcut: ⌃⌥Space by default, configurable
- Settings: shortcut, number of Dock spaces, launch at login
- Setup guide on first run: Accessibility, room in the Dock, and an agent
- Automatic updates with Sparkle

## Requirements

- A Mac with Apple silicon (M1 or later)
- macOS 14 (Sonoma) or later
- At least one agent: a Claude Code, Codex or Gemini CLI install, or the ChatGPT app

## Build from source

```sh
./build.sh        # builds build/aibar.app
./build.sh run    # rebuilds, quits the running copy and opens the new one
```

Building needs Xcode, since the script uses `swift`, `xcrun` and `xcodebuild`.

The script signs the app with the first identity it finds, in this order:

1. An Apple-issued identity: "Developer ID Application" or "Apple Development". Spotlight actions and the Focus filter need this one. A free Apple ID added in Xcode under Settings > Accounts gives you an "Apple Development" certificate.
2. The self-signed "aibar dev" identity. The Accessibility grant survives rebuilds, but Spotlight actions and the Focus filter do not work.
3. Ad-hoc signing. You will have to grant Accessibility again after each build, and Spotlight actions and the Focus filter do not work.

## Permissions

aibar needs **Accessibility** access to find the Dock and reserve room in it. Grant it in System Settings > Privacy & Security > Accessibility.

**Full access** is an agent setting. When it is on, the agent runs without permission checks, so it can edit files and run commands in the chosen project without asking.

## Privacy

aibar has no server and sends nothing itself. Prompts go only to the agent CLI you choose, which talks to its own provider under its own terms. Conversation history is stored locally in `~/Library/Application Support/aibar/history.json`.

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
