import Foundation

/// A folder the agent can work in, discovered from Claude Code and Codex history.
struct Project: Hashable {
    let path: String
    var lastUsed: Date
    var sources: Set<String>      // "Claude Code", "Codex"
    var name: String { (path as NSString).lastPathComponent }
}

enum Projects {
    private static let home = FileManager.default.homeDirectoryForCurrentUser.path
    private static var cache: [String: (date: Date, list: [Project])] = [:]

    /// Recent project folders for one agent, newest first: Claude Code's from ~/.claude,
    /// ChatGPT/Codex's from ~/.codex. Cached for 30 s; scanning reads only file heads.
    static func recent(for harnessID: String, limit: Int = 12) -> [Project] {
        if let c = cache[harnessID], Date().timeIntervalSince(c.date) < 30 { return Array(c.list.prefix(limit)) }
        var byPath: [String: Project] = [:]
        func add(_ path: String, _ date: Date, _ source: String) {
            guard isUseful(path) else { return }
            if var p = byPath[path] {
                p.lastUsed = max(p.lastUsed, date); p.sources.insert(source); byPath[path] = p
            } else {
                byPath[path] = Project(path: path, lastUsed: date, sources: [source])
            }
        }
        switch harnessID {
        case "claude": for (path, date) in claudeProjects() { add(path, date, "Claude Code") }
        case "codex": for (path, date) in codexProjects() { add(path, date, "ChatGPT") }
        default: break   // Gemini CLI keeps no per-folder history we can read yet
        }
        let list = byPath.values.sorted { $0.lastUsed > $1.lastUsed }
        cache[harnessID] = (Date(), list)
        return Array(list.prefix(limit))
    }

    private static func isUseful(_ path: String) -> Bool {
        guard path != home, !path.hasPrefix("/private/"), !path.hasPrefix("/tmp"),
              !path.contains("/Library/Application Support/aibar"),
              // ChatGPT/Codex desktop creates a throwaway folder per chat: …/Codex/2026-11-28/<slug>
              path.range(of: #"/Codex/\d{4}-\d{2}-\d{2}/"#, options: .regularExpression) == nil
        else { return false }
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
    }

    private static func mtime(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    /// Reads the first `bytes` of a file and returns the first `"cwd":"…"` value.
    private static func cwd(in url: URL, bytes: Int = 64_000) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let data = try? h.read(upToCount: bytes), let s = String(data: data, encoding: .utf8),
              let r = s.range(of: "\"cwd\":\"") else { return nil }
        let rest = s[r.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<end]).replacingOccurrences(of: "\\/", with: "/")
    }

    /// ~/.claude/projects/<encoded-path>/<session>.jsonl — the real path is in each record's "cwd".
    private static func claudeProjects() -> [(String, Date)] {
        let root = URL(fileURLWithPath: home).appendingPathComponent(".claude/projects")
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { dir in
            let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
                .filter { $0.pathExtension == "jsonl" }
            guard let newest = files.max(by: { mtime($0) < mtime($1) }), let path = cwd(in: newest) else { return nil }
            return (path, mtime(newest))
        }
    }

    /// ~/.codex/sessions/YYYY/MM/DD/*.jsonl — first line is session_meta with "cwd". Newest 300 files only.
    private static func codexProjects() -> [(String, Date)] {
        let root = URL(fileURLWithPath: home).appendingPathComponent(".codex/sessions")
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
        var files: [(URL, Date)] = []
        for case let u as URL in e where u.pathExtension == "jsonl" { files.append((u, mtime(u))) }
        return files.sorted { $0.1 > $1.1 }.prefix(300).compactMap { u, d in cwd(in: u, bytes: 16_000).map { ($0, d) } }
    }
}
