import Foundation

/// A folder the agent can work in, discovered from Claude Code and Codex history.
struct Project: Hashable {
    let path: String
    var lastUsed: Date
    var sources: Set<String>      // "Claude Code", "Codex"
    var name: String { (path as NSString).lastPathComponent }
}

enum Projects {
    /// Where ~/.claude and ~/.codex are looked up. Tests point this at a fixture folder.
    static var root: URL = FileManager.default.homeDirectoryForCurrentUser {
        didSet { cache = [:]; sessionCache = [:] }
    }
    private static var home: String { root.path }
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

    static func isUseful(_ path: String) -> Bool {
        guard path != home, !path.hasPrefix("/private/"), !path.hasPrefix("/tmp"),
              !path.contains("/Library/Application Support/aibar"),
              // Claude's desktop app creates a throwaway folder per chat, like Codex below.
              !path.contains("/Library/Application Support/Claude/scratch-workspaces/"),
              // ChatGPT/Codex desktop creates a throwaway folder per chat: …/Codex/2026-11-28/<slug>
              path.range(of: #"/Codex/\d{4}-\d{2}-\d{2}/"#, options: .regularExpression) == nil
        else { return false }
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
    }

    private static func mtime(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    /// Calls `body` with each line of a JSONL file until it returns true or `maxBytes` are read.
    /// Lines can be megabytes long (a pasted screenshot), so it reads in chunks rather than a fixed head.
    static func forEachLine(_ url: URL, maxBytes: Int = 8_000_000, _ body: (Data) -> Bool) {
        guard let h = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? h.close() }
        var buffer = Data(), read = 0
        while read < maxBytes, let chunk = try? h.read(upToCount: 256_000), !chunk.isEmpty {
            read += chunk.count
            buffer.append(chunk)
            while let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<nl]
                buffer = Data(buffer[buffer.index(after: nl)...])
                if body(line) { return }
            }
        }
        if !buffer.isEmpty { _ = body(buffer) }
    }

    private static func json(_ line: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
    }

    /// The first `"cwd"` value in a session file. Searched line by line because Claude Code puts
    /// it after the first prompt, which can be huge.
    private static func cwd(in url: URL) -> String? {
        let key = Data("\"cwd\":\"".utf8)
        var found: String?
        forEachLine(url) { line in
            guard line.range(of: key) != nil, let o = json(line) else { return false }
            found = (o["cwd"] as? String) ?? ((o["payload"] as? [String: Any])?["cwd"] as? String)
            return found != nil
        }
        return found
    }

    /// ~/.claude/projects/<encoded-path>/<session>.jsonl — the real path is in each record's "cwd".
    static func claudeProjects() -> [(String, Date)] {
        let root = root.appendingPathComponent(".claude/projects")
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { dir in
            let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
                .filter { $0.pathExtension == "jsonl" }
                .map { ($0, mtime($0)) }
                .sorted { $0.1 > $1.1 }
            // Every session in a folder shares its cwd; fall back to older ones if the newest has none yet.
            guard let newest = files.first, let path = files.prefix(5).lazy.compactMap({ cwd(in: $0.0) }).first else { return nil }
            return (path, newest.1)
        }
    }

    /// ~/.codex/sessions/YYYY/MM/DD/*.jsonl, newest first.
    private static func codexSessionFiles(limit: Int) -> [(URL, Date)] {
        let root = root.appendingPathComponent(".codex/sessions")
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
        var files: [(URL, Date)] = []
        for case let u as URL in e where u.pathExtension == "jsonl" { files.append((u, mtime(u))) }
        return Array(files.sorted { $0.1 > $1.1 }.prefix(limit))
    }

    /// First line is session_meta with "cwd". Newest 300 files only.
    static func codexProjects() -> [(String, Date)] {
        codexSessionFiles(limit: 300).compactMap { u, d in codexMeta(u).map { ($0.cwd, d) } }
    }

    private static func codexMeta(_ url: URL) -> (id: String, cwd: String)? {
        var meta: (String, String)?
        forEachLine(url, maxBytes: 1_000_000) { line in
            if let p = json(line)?["payload"] as? [String: Any], let id = p["id"] as? String, let cwd = p["cwd"] as? String {
                meta = (id, cwd)
            }
            return true   // session_meta is the first line
        }
        return meta
    }

    // MARK: - The agent's own recent conversations

    private static var sessionCache: [String: (date: Date, list: [Conversation])] = [:]

    /// Recent conversations from the agent's own history (Claude Code's ~/.claude, Codex's ~/.codex),
    /// so chats started in a terminal or the desktop app show up too. Newest first, cached for 10 s.
    /// Gemini CLI keeps none we can read, so it falls back to the ones aibar ran.
    static func recentConversations(for harnessID: String, limit: Int) -> [Conversation] {
        if let c = sessionCache[harnessID], Date().timeIntervalSince(c.date) < 10, c.list.count >= limit {
            return Array(c.list.prefix(limit))
        }
        let found: [Conversation]
        switch harnessID {
        case "claude": found = claudeSessions(limit: limit)
        case "codex": found = codexSessions(limit: limit)
        default: found = History.load().filter { $0.harnessID == harnessID }
        }
        // Prefer aibar's own record of a session: it has the transcript.
        let mine = Dictionary(History.load().compactMap { c in c.session.map { ($0, c) } }, uniquingKeysWith: { a, _ in a })
        let list = found.map { c -> Conversation in
            guard let s = c.session, var m = mine[s] else { return c }
            m.updated = max(m.updated, c.updated)
            return m
        }
        sessionCache[harnessID] = (Date(), list)
        return Array(list.prefix(limit))
    }

    private static func conversation(_ harnessID: String, session: String, cwd: String, title: String?, updated: Date) -> Conversation {
        let workspace = cwd.contains("/Library/Application Support/aibar")
        let line = (title ?? "Untitled").components(separatedBy: .newlines).first { !$0.isEmpty } ?? "Untitled"
        return Conversation(harnessID: harnessID, session: session, projectPath: workspace ? nil : cwd,
                            workingDirectory: cwd, title: String(line.prefix(80)), transcript: "", updated: updated)
    }

    /// Text a person typed, or nil for tool results, commands and injected context.
    private static func promptText(_ content: Any?) -> String? {
        let text: String?
        if let s = content as? String { text = s }
        else if let blocks = content as? [[String: Any]] {
            text = blocks.first { ["text", "input_text"].contains($0["type"] as? String ?? "") }?["text"] as? String
        } else { text = nil }
        guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty,
              !t.hasPrefix("<"), !t.hasPrefix("# AGENTS.md"), !t.hasPrefix("Caveat:") else { return nil }
        return t
    }

    static func claudeSessions(limit: Int) -> [Conversation] {
        let root = root.appendingPathComponent(".claude/projects")
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        let files = dirs.flatMap { dir in
            ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
                .filter { $0.pathExtension == "jsonl" }
        }.map { ($0, mtime($0)) }.sorted { $0.1 > $1.1 }
        var out: [Conversation] = []
        for (url, date) in files.prefix(limit * 3) where out.count < limit {
            var cwd: String?, prompt: String?, title: String?
            forEachLine(url, maxBytes: 20_000_000) { line in
                guard let o = json(line) else { return false }
                if cwd == nil { cwd = o["cwd"] as? String }
                switch o["type"] as? String {
                case "custom-title": title = (o["customTitle"] as? String) ?? title   // the last one wins
                case "user" where prompt == nil && o["isMeta"] as? Bool != true && o["isSidechain"] as? Bool != true:
                    prompt = promptText((o["message"] as? [String: Any])?["content"])
                default: break
                }
                return false
            }
            guard let cwd, title != nil || prompt != nil else { continue }   // skip sessions with no prompt
            out.append(conversation("claude", session: url.deletingPathExtension().lastPathComponent,
                                    cwd: cwd, title: title ?? prompt, updated: date))
        }
        return out
    }

    static func codexSessions(limit: Int) -> [Conversation] {
        // Codex names its threads in session_index.jsonl (one line per rename; the last one wins).
        var names: [String: String] = [:]
        forEachLine(root.appendingPathComponent(".codex/session_index.jsonl"), maxBytes: 20_000_000) { line in
            if let o = json(line), let id = o["id"] as? String, let n = o["thread_name"] as? String { names[id] = n }
            return false
        }
        var out: [Conversation] = []
        var seen = Set<String>()
        for (url, date) in codexSessionFiles(limit: limit * 3) where out.count < limit {
            // A thread can span several rollout files; list it once, at its newest.
            guard let meta = codexMeta(url), seen.insert(meta.id).inserted else { continue }
            var title = names[meta.id]
            if title == nil {
                forEachLine(url, maxBytes: 2_000_000) { line in
                    guard let p = json(line)?["payload"] as? [String: Any], p["type"] as? String == "message",
                          p["role"] as? String == "user" else { return false }
                    title = promptText(p["content"])
                    return title != nil
                }
            }
            guard title != nil else { continue }
            out.append(conversation("codex", session: meta.id, cwd: meta.cwd, title: title, updated: date))
        }
        return out
    }
}
