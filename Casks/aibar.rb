cask "aibar" do
  version "0.2"
  sha256 "833724452f851dc8d2cafd42d0a2e0d4f07174db8f34e4e28b218e6e9b041b0f"

  url "https://github.com/florianmodel/aibar/releases/download/v#{version}/aibar-#{version}.dmg"
  name "aibar"
  desc "AI prompt field inside the macOS Dock for Claude Code, ChatGPT (Codex) and Gemini CLI"
  homepage "https://github.com/florianmodel/aibar"

  depends_on macos: ">= :sonoma"

  app "aibar.app"

  # Quitting takes aibar's spacer tiles out of the Dock.
  uninstall quit: "dev.aibar.app"

  caveats <<~EOS
    aibar finds its place in the Dock through the Accessibility API. Grant it in:
      System Settings > Privacy & Security > Accessibility

    Quitting aibar removes its space from the Dock; uninstalling quits it first.
  EOS

  zap trash: [
    "~/Library/Application Support/aibar",
    "~/Library/Preferences/dev.aibar.app.plist",
  ]
end
