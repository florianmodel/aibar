import AppIntents
import AppKit

/// Spotlight / Shortcuts entry points: "Ask Claude Code …", "Ask Codex …", "Ask aibar …".
/// They hand the prompt to the running app, which shows progress in the Dock panel.

@MainActor
private func send(_ prompt: String, harness id: String?) throws -> String {
    let harness = id.map(Harnesses.byID) ?? (NSApp.delegate as? AppDelegate)?.model.harness ?? Harnesses.all[0]
    guard harness.isInstalled else {
        return "\(harness.name) isn't installed on this Mac."
    }
    guard let delegate = NSApp.delegate as? AppDelegate else { return "aibar isn't running." }
    delegate.model.ask(prompt, harness: harness.id)
    delegate.showResult()
    return "Asked \(harness.name). Follow along above the Dock."
}

struct AskClaudeIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Claude Code"
    static let description = IntentDescription("Send a request to Claude Code on this Mac.")
    @Parameter(title: "Request") var prompt: String
    static var parameterSummary: some ParameterSummary { Summary("Ask Claude Code \(\.$prompt)") }
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: "\(try await send(prompt, harness: "claude"))")
    }
}

struct AskCodexIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask ChatGPT"
    static let description = IntentDescription("Send a request to ChatGPT's agent (Codex) on this Mac.")
    @Parameter(title: "Request") var prompt: String
    static var parameterSummary: some ParameterSummary { Summary("Ask ChatGPT \(\.$prompt)") }
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: "\(try await send(prompt, harness: "codex"))")
    }
}

struct AskGeminiIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Gemini"
    static let description = IntentDescription("Send a request to Gemini CLI on this Mac.")
    @Parameter(title: "Request") var prompt: String
    static var parameterSummary: some ParameterSummary { Summary("Ask Gemini \(\.$prompt)") }
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: "\(try await send(prompt, harness: "gemini"))")
    }
}

struct AibarShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AskClaudeIntent(), phrases: ["Ask Claude Code in \(.applicationName)"],
                    shortTitle: "Ask Claude Code", systemImageName: "sparkle")
        AppShortcut(intent: AskCodexIntent(), phrases: ["Ask ChatGPT in \(.applicationName)"],
                    shortTitle: "Ask ChatGPT", systemImageName: "sparkle")
        AppShortcut(intent: AskGeminiIntent(), phrases: ["Ask Gemini in \(.applicationName)"],
                    shortTitle: "Ask Gemini", systemImageName: "sparkle")
    }
}
