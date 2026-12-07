# aibar

**Your existing coding agent, one keystroke from the Dock.**

aibar puts a prompt field inside the macOS Dock. Type a request, press Return, and it runs in the agent you already use, Claude Code, ChatGPT (Codex) or Gemini CLI, in the folder you pick.

![aibar in the Dock: typing a prompt, Claude Code answering, switching to ChatGPT](docs/demo.gif)

[Watch in higher quality (MP4)](docs/demo.mp4)

## Install

Download the DMG from the [latest release](https://github.com/florianmodel/aibar/releases/latest) and drag aibar to Applications. Or use Homebrew:

```sh
brew tap florianmodel/aibar https://github.com/florianmodel/aibar
brew install --cask aibar
```

On first launch, a short setup asks for Accessibility access, makes room in the Dock and picks an agent. aibar is signed and notarized by Apple and updates itself.

**Requirements:** a Mac with Apple silicon, macOS 14 (Sonoma) or later, and at least one agent: Claude Code, Codex (or the ChatGPT app, which includes it) or Gemini CLI.

## What it does

- **Ask from the Dock.** Click the field or press ⌃⌥Space (configurable), type, press Return. The answer appears in a small panel above the Dock; press Return again to follow up.
- **Your agent, your folders.** Click the agent icon to switch agents. The folder menu shows each agent's recent folders from its own history, and each agent remembers the folder you last used with it.
- **Continue in the agent's app.** "Open in Claude" or "Open in ChatGPT" picks up the conversation there (Terminal for Gemini CLI). Recent conversations are in the menu.
- **Stays out of the way.** The panel can be minimized and tucks away when you switch apps; a status chip in the field shows Working, Approve, Done or Failed.
- **Approvals.** When the agent is blocked from a tool, allow it once or always for that folder.
- **Clear errors.** If an agent isn't installed, isn't logged in or stops responding, aibar says so and offers the next step.
- **Extras.** Dictation, dropping files onto the field to insert their paths, Spotlight and Shortcuts actions ("Ask Claude Code", "Ask ChatGPT", "Ask Gemini"), a Focus filter to pick the agent and folder per Focus, the URL scheme `aibar://ask?agent=codex&q=…`, and optional read-aloud of replies through [localTTS](https://github.com/florianmodel/localTTS).

## The Dock space

aibar makes room for the field with blank spacer tiles in the Dock.

- Quitting aibar removes the space; launching it puts the space back. Hold ⌥ while choosing Quit to keep it.
- Each change restarts the Dock once, so it flickers briefly. Turn on launch at login to keep this rare.
- With the Dock on the left or right, the field floats at the bottom of the screen instead.

## Full access

Full access is off by default. When you turn it on (menu: "Full access", after a confirmation), the agent runs without its own permission checks: it can run any command and change any file your user account can, without asking. Text the agent reads from web pages or files could steer it. While it's on, the menu bar icon turns into an orange shield.

Without full access, Claude Code can read and search freely and edit files in the chosen folder, Codex runs sandboxed to the folder, and anything else that is blocked asks for your approval.

## Privacy

aibar has no server and sends nothing itself: no analytics, no crash reporting. Prompts go only to the agent you choose, which talks to its own provider under its own terms. aibar keeps its conversation list locally in `~/Library/Application Support/aibar/history.json`.

## Troubleshooting

**The Dock has an empty space but no field.** Check that aibar is running (menu bar icon) and has Accessibility access (System Settings > Privacy & Security > Accessibility). If it is on but nothing works, remove aibar from that list, add it again and relaunch.

**The field isn't in the Dock at all.** Choose "Make room in Dock" in the aibar menu.

**The agent isn't logged in.** Use the "Open Terminal to log in" button, or run `claude`, `codex login` or `gemini` once in Terminal (for Codex, signing in to the ChatGPT app also works).

**Reporting a bug.** Choose "Copy Diagnostics" in the aibar menu, open a [bug report](https://github.com/florianmodel/aibar/issues/new?template=bug_report.yml) and paste it. The report contains versions and settings, no prompts or conversations.

## Uninstall

Choose **Uninstall aibar…** in the aibar menu. It restores the Dock, turns off launch at login and moves the app to the Trash; tick the box to delete history and settings too. With Homebrew: `brew uninstall --zap aibar`.

## Building from source

See [docs/RELEASING.md](docs/RELEASING.md).

## License

MIT. See [LICENSE](LICENSE).
