import Foundation
import AppKit

/// One aibar conversation. The harness keeps the real session; we keep enough to show and resume it.
struct Conversation: Codable, Identifiable {
    var id = UUID()
    var harnessID: String
    var session: String?
    var projectPath: String?
    var workingDirectory: String
    var title: String
    var transcript: String
    var updated: Date
}

enum History {
    private static let url: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/aibar", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json")
    }()

    static func load() -> [Conversation] {
        guard let d = try? Data(contentsOf: url) else { return [] }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return ((try? dec.decode([Conversation].self, from: d)) ?? []).sorted { $0.updated > $1.updated }
    }

    static func save(_ c: Conversation) {
        var all = load().filter { $0.id != c.id }
        all.insert(c, at: 0)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        if let d = try? enc.encode(Array(all.prefix(100))) { try? d.write(to: url, options: .atomic) }
    }

    /// The agent's own app link for a session: Claude Desktop imports a Claude Code CLI session
    /// (`claude://resume`), ChatGPT/Codex opens the thread (`codex://threads/<id>`).
    private static func appLink(_ c: Conversation) -> URL? {
        guard let s = c.session?.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return nil }
        let link: URL?
        switch c.harnessID {
        case "claude": link = URL(string: "claude://resume?session=\(s)")
        case "codex": link = URL(string: "codex://threads/\(s)")
        default: link = nil
        }
        guard let link, NSWorkspace.shared.urlForApplication(toOpen: link) != nil else { return nil }
        return link
    }

    /// Where "Open in …" goes: the agent's app if it has one installed, else Terminal.
    static func handoffName(_ c: Conversation) -> String {
        guard let link = appLink(c), let app = NSWorkspace.shared.urlForApplication(toOpen: link) else { return "Terminal" }
        return FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
    }

    /// Continues the conversation in the agent's own app, or in Terminal for CLI-only agents.
    static func openInHarness(_ c: Conversation) {
        if let link = appLink(c) { NSWorkspace.shared.open(link) } else { openInTerminal(c) }
    }

    /// Opens the conversation in Terminal via a .command file (no Automation permission needed).
    static func openInTerminal(_ c: Conversation) {
        let harness = Harnesses.byID(c.harnessID)
        guard let exe = harness.executable?.path, let session = c.session else { NSSound.beep(); return }
        let resume = harness.id == "codex" ? "resume \(sh(session))" : "--resume \(sh(session))"
        let script = """
        #!/bin/zsh -l
        cd \(sh(c.workingDirectory)) || exit 1
        exec \(sh(exe)) \(resume)

        """
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/aibar/handoff", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("\(c.id.uuidString).command")
        do {
            try script.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
            NSWorkspace.shared.open([file], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
        } catch { NSSound.beep() }
    }

    private static func sh(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}

/// Per-folder "always allow" rules for Claude Code tools, chosen from the panel.
enum Approvals {
    private static let key = "approvals.alwaysAllowed"
    private static var all: [String: [String]] {
        get { UserDefaults.standard.dictionary(forKey: key) as? [String: [String]] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
    static func always(for folder: String) -> [String] { all[folder] ?? [] }
    static func add(_ tools: [String], for folder: String) {
        var a = all
        a[folder] = Array(Set((a[folder] ?? []) + tools)).sorted()
        all = a
    }
    static func reset(for folder: String) { var a = all; a[folder] = nil; all = a }
}
