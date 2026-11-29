cask "aibar" do
  version "0.1"
  sha256 "ba1a651bfb30a9ece683faa705459cfa6a1f353a2876a2b4a49e07bcc704d450"

  url "https://github.com/florianmodel/aibar/releases/download/v#{version}/aibar-#{version}.dmg"
  name "aibar"
  desc "AI prompt field inside the macOS Dock for Claude Code, ChatGPT (Codex) and Gemini CLI"
  homepage "https://github.com/florianmodel/aibar"

  depends_on macos: ">= :sonoma"

  app "aibar.app"

  caveats <<~EOS
    aibar finds its place in the Dock through the Accessibility API. Grant it in:
      System Settings > Privacy & Security > Accessibility

    Before uninstalling, choose "Remove space from Dock" in the aibar menu
    to restore your Dock.
  EOS

  zap trash: [
    "~/Library/Application Support/aibar",
    "~/Library/Preferences/dev.aibar.app.plist",
  ]
end
