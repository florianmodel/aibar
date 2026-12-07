import Foundation
import AppKit

enum HarnessEvent {
    case started(session: String?)
    case status(String)          // short one-liner for the field ("Bash: ls ~")
    case text(String)            // assistant prose
    case finished(ok: Bool, text: String, session: String?)
    case blocked([String])       // tools the agent wanted but wasn't allowed to use (sent before .finished)
    case failure(RunFailure)     // why a run failed; sent right before the matching .finished(ok: false)
}

enum FailureKind { case notInstalled, notLoggedIn, stalled, missingFolder, error }

/// A run that did not succeed, in words a first-time user can act on.
struct RunFailure {
    var kind: FailureKind
    /// One line, already human ("Claude Code isn't logged in.").
    var message: String
    /// Last stderr lines (shown collapsed); empty when there is nothing useful.
    var detail = ""

    var chipLabel: String {
        switch kind {
        case .notInstalled: return "Not installed"
        case .notLoggedIn: return "Log in"
        case .stalled: return "Stalled"
        case .missingFolder, .error: return "Failed"
        }
    }
}

/// A local AI CLI that can be driven headlessly.
protocol Harness {
    var id: String { get }
    var name: String { get }
    var binary: String { get }
    /// Extra places to look, e.g. CLIs bundled inside desktop apps.
    var bundledPaths: [String] { get }
    /// Desktop apps whose icon represents this harness (first one installed wins).
    var iconApps: [String] { get }
    /// `allowed`: extra tools the user approved (Claude Code tool names); ignored by harnesses without per-tool rules.
    func arguments(prompt: String, fullAccess: Bool, resume: String?, allowed: [String]) -> [String]
    func parse(line: String) -> [HarnessEvent]
    /// Arguments of the interactive sign-in, run in Terminal ("Open Terminal to log in").
    var loginArguments: [String] { get }
    /// Where to get the CLI when it isn't installed.
    var installURL: URL { get }
    /// Extra lowercase fragments of this CLI's "not signed in" output.
    var authHints: [String] { get }
    /// Exit status this CLI uses for authentication errors, if it has one.
    var authExitCode: Int32? { get }
}

extension Harness {
    static var searchPath: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "\(home)/.npm-global/bin",
                "\(home)/.bun/bin", "\(home)/.cargo/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
    }
    var bundledPaths: [String] { [] }
    var iconApps: [String] { [] }
    var authHints: [String] { [] }
    var authExitCode: Int32? { nil }

    /// The harness's brand icon from its desktop app, or a generic symbol.
    var icon: NSImage {
        if let app = iconApps.first(where: { FileManager.default.fileExists(atPath: $0) }) {
            return NSWorkspace.shared.icon(forFile: app)
        }
        return NSImage(systemSymbolName: "sparkle", accessibilityDescription: name) ?? NSImage()
    }
    var executable: URL? {
        let candidates = Self.searchPath.map { URL(fileURLWithPath: $0).appendingPathComponent(binary).path } + bundledPaths
        return candidates.lazy.map(URL.init(fileURLWithPath:)).first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
    var isInstalled: Bool { executable != nil }

    /// Turns a failed run's final text, stderr and exit status into a short message plus next step.
    func classify(text: String, stderr: String, exit: Int32?) -> RunFailure {
        let clean = { (t: String) in
            t.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let out = clean(text), err = clean(stderr)
        let hay = (out + "\n" + err).lowercased()
        let common = ["not logged in", "run /login", "please log in", "please sign in", "not signed in",
                      "not authenticated", "authentication required", "authentication failed", "authentication_failed",
                      "failed to authenticate", "unauthenticated", "login required", "invalid api key",
                      "invalid x-api-key", "missing bearer", "status 401", "401 unauthorized", "no credentials",
                      "token has expired", "token expired", "invalid_grant", "refresh token", "codex login"]
        if (hay.isEmpty ? false : (common + authHints).contains { hay.contains($0) }) || (authExitCode != nil && exit == authExitCode) {
            return RunFailure(kind: .notLoggedIn, message: "\(name) isn't logged in.")
        }
        // Prefer the CLI's own one-line explanation; stderr becomes the collapsed detail.
        var lines = out.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        let errLines = err.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        var message: String
        if let first = lines.first {
            message = first.count > 200 ? String(first.prefix(200)) + "…" : first
            lines.removeFirst()
        } else if let code = exit, code != 0 {
            message = "\(name) stopped with an error (exit status \(code))."
        } else {
            message = "\(name) stopped with an error."
        }
        if exit == 127 || exit == 126 { message = "\(name) couldn't be started (exit status \(exit!))." }
        let tail = (lines + errLines).suffix(8).map { $0.count > 300 ? String($0.prefix(300)) + "…" : $0 }
        return RunFailure(kind: .error, message: message, detail: tail.joined(separator: "\n"))
    }

    /// Opens Terminal on this CLI's sign-in (a .command file, so no Automation permission is needed).
    func openLogin() {
        let shq = { (s: String) in "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let cmd = ([executable?.path ?? binary] + loginArguments).map(shq).joined(separator: " ")
        let path = Self.searchPath.joined(separator: ":")
        let script = "#!/bin/zsh -l\nexport PATH=\(shq(path)):$PATH\nclear\necho 'Signing in to \(name)…'\n\(cmd)\necho\necho 'Done. You can close this window and go back to aibar.'\n"
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/aibar/handoff", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("login-\(id).command")
        do {
            try script.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
            NSWorkspace.shared.open([file], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
        } catch { NSSound.beep() }
    }

    /// Fallback for harnesses whose output we don't understand: every line is prose.
    func plainParse(_ line: String) -> [HarnessEvent] {
        line.trimmingCharacters(in: .whitespaces).isEmpty ? [] : [.text(line + "\n")]
    }
}

private func json(_ line: String) -> [String: Any]? {
    guard let d = line.data(using: .utf8) else { return nil }
    return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
}

private func summarize(tool: String, input: [String: Any]) -> String {
    let keys = ["command", "file_path", "path", "pattern", "url", "query", "description", "prompt"]
    let detail = keys.lazy.compactMap { input[$0] as? String }.first ?? ""
    let oneLine = detail.replacingOccurrences(of: "\n", with: " ")
    return oneLine.isEmpty ? tool : "\(tool): \(oneLine.prefix(80))"
}

// MARK: - Claude Code

struct ClaudeHarness: Harness {
    let id = "claude", name = "Claude Code", binary = "claude"
    var iconApps: [String] { ["/Applications/Claude.app"] }
    var loginArguments: [String] { ["auth", "login"] }
    var installURL: URL { URL(string: "https://docs.claude.com/en/docs/claude-code/setup")! }

    func arguments(prompt: String, fullAccess: Bool, resume: String?, allowed: [String]) -> [String] {
        var a = ["-p", prompt, "--output-format", "stream-json", "--verbose"]
        if fullAccess {
            a += ["--permission-mode", "bypassPermissions"]
        } else {
            a += ["--permission-mode", "acceptEdits",
                  "--allowedTools", "Read", "Glob", "Grep", "WebSearch", "WebFetch", "TodoWrite"] + allowed
        }
        if let resume { a += ["--resume", resume] }
        return a
    }

    func parse(line: String) -> [HarnessEvent] {
        guard let o = json(line), let type = o["type"] as? String else { return plainParse(line) }
        switch type {
        case "system":
            return (o["subtype"] as? String) == "init" ? [.started(session: o["session_id"] as? String)] : []
        case "assistant":
            let content = ((o["message"] as? [String: Any])?["content"] as? [[String: Any]]) ?? []
            return content.compactMap { block in
                switch block["type"] as? String {
                case "text": return (block["text"] as? String).map { .text($0 + "\n") }
                case "tool_use":
                    return .status(summarize(tool: block["name"] as? String ?? "tool",
                                             input: block["input"] as? [String: Any] ?? [:]))
                default: return nil
                }
            }
        case "result":
            let text = (o["result"] as? String) ?? ""
            var events: [HarnessEvent] = []
            if let denials = o["permission_denials"] as? [[String: Any]], !denials.isEmpty {
                events.append(.blocked(Array(Set(denials.compactMap { $0["tool_name"] as? String })).sorted()))
            }
            events.append(.finished(ok: !(o["is_error"] as? Bool ?? false), text: text, session: o["session_id"] as? String))
            return events
        default:
            return []
        }
    }
}

// MARK: - Codex (OpenAI)

struct CodexHarness: Harness {
    let id = "codex", name = "ChatGPT", binary = "codex"
    // The ChatGPT desktop app ships the Codex CLI inside its bundle.
    var bundledPaths: [String] {
        ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
         "/Applications/Codex.app/Contents/Resources/codex-cli/bin/codex"]
    }
    var iconApps: [String] { ["/Applications/Codex.app", "/Applications/ChatGPT.app"] }
    var loginArguments: [String] { ["login"] }
    var installURL: URL { URL(string: "https://developers.openai.com/codex/cli")! }

    func arguments(prompt: String, fullAccess: Bool, resume: String?, allowed: [String]) -> [String] {
        let access = fullAccess ? ["--dangerously-bypass-approvals-and-sandbox"] : ["-s", "workspace-write"]
        if let resume {
            // `exec resume` has no -s flag; set the sandbox through a config override instead.
            let resumeAccess = fullAccess ? access : ["-c", "sandbox_mode=workspace-write"]
            return ["exec", "resume", "--json", "--skip-git-repo-check"] + resumeAccess + [resume, prompt]
        }
        return ["exec", "--json", "--skip-git-repo-check"] + access + [prompt]
    }

    func parse(line: String) -> [HarnessEvent] {
        guard let o = json(line) else { return plainParse(line) }
        let type = o["type"] as? String ?? ""
        if type == "thread.started" { return [.started(session: o["thread_id"] as? String)] }
        if let item = o["item"] as? [String: Any] {
            switch item["type"] as? String {
            case "agent_message": return (item["text"] as? String).map { [.text($0 + "\n")] } ?? []
            case "command_execution": return [.status("Bash: \((item["command"] as? String ?? "").prefix(80))")]
            case "file_change": return [.status("Editing files")]
            default: return []
            }
        }
        if type == "turn.completed" { return [.finished(ok: true, text: "", session: nil)] }
        // `error` events are often transient ("Reconnecting... 2/5"); `turn.failed` is the real end.
        if type == "error" {
            let m = (o["message"] as? String) ?? ""
            return m.hasPrefix("Reconnecting") ? [.status("Reconnecting…")] : []
        }
        if type == "turn.failed" {
            let m = ((o["error"] as? [String: Any])?["message"] as? String) ?? (o["message"] as? String) ?? ""
            return [.finished(ok: false, text: m, session: nil)]
        }
        return []
    }
}

// MARK: - Gemini CLI

struct GeminiHarness: Harness {
    let id = "gemini", name = "Gemini CLI", binary = "gemini"
    // `gemini` with no prompt starts the interactive sign-in (Google account or API key).
    var loginArguments: [String] { [] }
    var installURL: URL { URL(string: "https://github.com/google-gemini/gemini-cli")! }
    var authHints: [String] { ["gemini_api_key", "auth method", "set an auth", "specify an auth", "oauth", "google_genai_use"] }
    var authExitCode: Int32? { 41 }   // FatalAuthenticationError

    func arguments(prompt: String, fullAccess: Bool, resume: String?, allowed: [String]) -> [String] {
        var a = ["-p", prompt, "--output-format", "stream-json"]
        a += fullAccess ? ["--yolo"] : ["--approval-mode", "auto_edit"]
        if let resume { a += ["--resume", resume] }
        return a
    }

    func parse(line: String) -> [HarnessEvent] {
        guard let o = json(line), let type = o["type"] as? String else { return plainParse(line) }
        switch type {
        case "init": return [.started(session: o["session_id"] as? String)]
        case "message":
            guard (o["role"] as? String) == "assistant", let c = o["content"] as? String else { return [] }
            return [.text(c)]
        case "tool_use":
            return [.status(summarize(tool: o["tool_name"] as? String ?? "tool",
                                      input: o["parameters"] as? [String: Any] ?? [:]))]
        case "result":
            return [.finished(ok: (o["status"] as? String) != "error", text: "", session: nil)]
        default: return []
        }
    }
}

enum Harnesses {
    static let all: [Harness] = [ClaudeHarness(), CodexHarness(), GeminiHarness()]
    static func byID(_ id: String) -> Harness { all.first { $0.id == id } ?? all[0] }
}
