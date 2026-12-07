# aibar

**Your existing coding agent, one keystroke from the Dock.**

aibar is a small AI prompt field that lives inside the macOS Dock. Type a prompt, press Return, and it runs in a local agent CLI on your Mac: Claude Code, ChatGPT (Codex) or Gemini CLI. It sends prompts to the agent CLI you already have installed, which does the work in the folder you pick.

![aibar in the Dock: typing a prompt, Claude Code answering, switching to ChatGPT](docs/demo.gif)

[Watch in higher quality (MP4)](docs/demo.mp4)

## Features

- Prompt field inside the Dock, next to your apps. It reserves room with Dock spacers.
- Claude Code, ChatGPT (Codex, also found inside the ChatGPT app's bundled CLI) and Gemini CLI. Click the agent icon to switch.
- Folders per agent: the folder menu lists that agent's recent folders, taken from its own history (Claude and Codex). Each agent remembers its own folder.
- Chat panel for the answer. The header has Open in (Claude, ChatGPT or Terminal), Stop, Minimize and Close. Tool steps are collapsed under "N steps". The footer shows the agent and folder, and Return follows up.
- Status chip: Working, Approve, Done or Failed. Click it to bring a minimized panel back.
- Approvals: when the agent is blocked from a tool, allow it once or always for that folder. You can also retry with full access.
- Conversation history with resume. A conversation opens in the agent's own app: Claude desktop via `claude://resume`, ChatGPT/Codex via `codex://threads/<id>`. Without a matching app (for example Gemini CLI), it opens in Terminal.
- Dictation (mic button, uses macOS Dictation); drag files onto the field to insert their paths
- Spotlight and Shortcuts actions: "Ask Claude Code", "Ask ChatGPT", "Ask Gemini"
- Focus filter: pick the agent and folder for each macOS Focus
- URL scheme: `aibar://ask?agent=codex&q=…`
- Global shortcut: ⌃⌥Space by default, configurable
- Settings: shortcut, number of Dock spaces, launch at login
- Setup guide on first run: Accessibility, room in the Dock, an agent, and a launch-at-login toggle
- Menu bar item "Copy Diagnostics" for bug reports
- Clearer error states when the agent is not installed, not logged in, or times out
- Automatic updates with Sparkle

## The Dock space

aibar makes room in the Dock with spacer tiles.

- Quitting aibar removes the space, so the Dock never shows an empty hole. Launching it restores the space.
- Hold ⌥ while choosing Quit ("Quit and Keep Space") to leave the space in place.
- Each change restarts the Dock once, so the Dock flickers for a moment when you quit or launch.
- "Remove space from Dock" and "Make room in Dock" in the menu do the same by hand.

## Install

Download the DMG from the [latest release](https://github.com/florianmodel/aibar/releases/latest) and drag aibar to Applications, or use Homebrew:

```sh
brew tap florianmodel/aibar https://github.com/florianmodel/aibar
brew install --cask aibar
```

aibar is signed with a Developer ID and notarized by Apple, and updates itself through Sparkle. It is not in the Mac App Store.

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

**Full access** is off by default. Turning it on (menu: "Full access (no permission checks)", after a confirmation) starts the agent CLI with its checks disabled: `--permission-mode bypassPermissions` for Claude Code, `--dangerously-bypass-approvals-and-sandbox` for Codex and `--yolo` for Gemini CLI. The agent can then run any command and change any file your user account can, not only in the chosen folder, without asking. Text the agent reads from web pages or files could steer it. Without full access, Claude Code can read and search freely and edit files in the folder, Codex runs sandboxed to the workspace, and anything else blocked shows an Approve prompt. Turn it off again when you no longer need it.

## Troubleshooting

**The Dock space looks empty.** That is the room reserved for the field. If the field is not drawn on it, see the next item. To get rid of the space, choose "Remove space from Dock".

**The field isn't in the Dock.**
1. Check that aibar is running (menu bar item) and that Accessibility is granted (below).
2. Choose "Make room in Dock" in the aibar menu. The Dock restarts once.
3. If the Dock is hidden or on the side, make sure it is visible once, then try again.
4. Still missing: quit and relaunch aibar.

**Accessibility.** aibar finds the Dock through the Accessibility API. Open System Settings > Privacy & Security > Accessibility and turn aibar on. If it is on but nothing works, for example after rebuilding or replacing the app, remove aibar from the list with the minus button, add it again, and relaunch.

**The agent isn't logged in.** aibar runs the CLI as is, so log in with the agent itself: run `claude` or `codex login` or `gemini` once in Terminal (or sign in to the ChatGPT app for Codex), then try again.

**Filing a bug.** Choose "Copy Diagnostics" in the aibar menu, then open a [bug report](https://github.com/florianmodel/aibar/issues/new?template=bug_report.yml) and paste the output. Add what you did, what you expected and what happened.

## Privacy

aibar has no server and sends nothing itself. Prompts go only to the agent CLI you choose, which talks to its own provider under its own terms. Conversation history is stored locally in `~/Library/Application Support/aibar/history.json`.

## Uninstall

1. Choose **Remove space from Dock** in the aibar menu to restore your Dock (quitting normally removes it too).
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

For a full release (preflight, build, sign, notarize, update feed, cask bump) use `./scripts/release.sh`. This repo is also the Homebrew tap: the cask is `Casks/aibar.rb`.

## License

MIT. See [LICENSE](LICENSE).
