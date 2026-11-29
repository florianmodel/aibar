import Foundation
import AppKit

enum HarnessEvent {
    case started(session: String?)
    case status(String)          // short one-liner for the field ("Bash: ls ~")
    case text(String)            // assistant prose
    case finished(ok: Bool, text: String, session: String?)
    case blocked([String])       // tools the agent wanted but wasn't allowed to use (sent before .finished)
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
}

extension Harness {
    static var searchPath: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "\(home)/.npm-global/bin",
                "\(home)/.bun/bin", "\(home)/.cargo/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
    }
    var bundledPaths: [String] { [] }
    var iconApps: [String] { [] }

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
        if type == "turn.failed" || type == "error" {
            return [.finished(ok: false, text: (o["message"] as? String) ?? line, session: nil)]
        }
        return []
    }
}

// MARK: - Gemini CLI

struct GeminiHarness: Harness {
    let id = "gemini", name = "Gemini CLI", binary = "gemini"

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
