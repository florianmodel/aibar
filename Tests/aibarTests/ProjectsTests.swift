import XCTest
@testable import aibar

final class ProjectsTests: XCTestCase {
    var root: URL!
    var savedRoot: URL!
    let fm = FileManager.default

    override func setUpWithError() throws {
        savedRoot = Projects.root
        // Deliberately not resolved: /private/... paths are filtered out by Projects.isUseful.
        root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("aibar-tests-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        Projects.root = root
    }

    override func tearDown() {
        Projects.root = savedRoot
        try? fm.removeItem(at: root)
    }

    // MARK: helpers

    @discardableResult
    func folder(_ name: String) throws -> String {
        let url = root.appendingPathComponent("work/\(name)")
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url.path
    }

    func jsonLine(_ o: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: o), as: UTF8.self)
    }

    @discardableResult
    func write(_ lines: [String], to rel: String, age: TimeInterval = 0) throws -> URL {
        let url = root.appendingPathComponent(rel)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: url.path)
        return url
    }

    func claudeUser(_ text: String, cwd: String, extra: [String: Any] = [:]) -> String {
        var o: [String: Any] = ["type": "user", "cwd": cwd, "message": ["role": "user", "content": text]]
        o.merge(extra) { $1 }
        return jsonLine(o)
    }

    func codexMeta(id: String, cwd: String) -> String {
        jsonLine(["type": "session_meta", "payload": ["id": id, "cwd": cwd]])
    }

    func codexUser(_ text: String) -> String {
        jsonLine(["type": "response_item", "payload": ["type": "message", "role": "user",
                                                      "content": [["type": "input_text", "text": text]]]])
    }

    // MARK: Claude

    func testClaudeRecentFoldersNewestFirst() throws {
        let a = try folder("alpha"), b = try folder("beta")
        try write([claudeUser("hi", cwd: a)], to: ".claude/projects/-a/s1.jsonl", age: 100)
        try write([claudeUser("hi", cwd: b)], to: ".claude/projects/-b/s2.jsonl", age: 10)
        XCTAssertEqual(Projects.recent(for: "claude").map(\.path), [b, a])
        XCTAssertEqual(Projects.recent(for: "claude").first?.sources, ["Claude Code"])
        XCTAssertEqual(Projects.recent(for: "claude", limit: 1).count, 1)
    }

    func testClaudeCwdFoundAfterRecordsWithoutIt() throws {
        let a = try folder("alpha")
        try write([jsonLine(["type": "summary", "summary": "x"]), claudeUser("hi", cwd: a)], to: ".claude/projects/-a/s.jsonl")
        XCTAssertEqual(Projects.recent(for: "claude").map(\.path), [a])
    }

    func testClaudeFallsBackToOlderSessionForCwd() throws {
        let a = try folder("alpha")
        try write([jsonLine(["type": "summary"])], to: ".claude/projects/-a/new.jsonl", age: 1)
        try write([claudeUser("hi", cwd: a)], to: ".claude/projects/-a/old.jsonl", age: 50)
        XCTAssertEqual(Projects.recent(for: "claude").map(\.path), [a])
    }

    func testRecentExcludesUselessFolders() throws {
        let good = try folder("good")
        let scratch = root.appendingPathComponent("Library/Application Support/Claude/scratch-workspaces/abc").path
        let aibar = root.appendingPathComponent("Library/Application Support/aibar/ws").path
        let codexTmp = root.appendingPathComponent("Documents/Codex/2026-11-28/slug").path
        for p in [scratch, aibar, codexTmp] { try fm.createDirectory(atPath: p, withIntermediateDirectories: true) }
        let missing = root.appendingPathComponent("work/deleted").path
        var n = 0
        for p in [good, scratch, aibar, codexTmp, missing, root.path] {
            n += 1
            try write([claudeUser("hi", cwd: p)], to: ".claude/projects/-p\(n)/s.jsonl")
        }
        XCTAssertEqual(Projects.recent(for: "claude").map(\.path), [good])
    }

    func testClaudeConversationTitleAndPromptFiltering() throws {
        let a = try folder("alpha")
        try write([
            claudeUser("<command-name>/clear</command-name>", cwd: a),
            claudeUser("Caveat: The messages below were generated", cwd: a),
            claudeUser("# AGENTS.md instructions", cwd: a),
            claudeUser("meta prompt", cwd: a, extra: ["isMeta": true]),
            claudeUser("side prompt", cwd: a, extra: ["isSidechain": true]),
            claudeUser("  Real prompt\nsecond line", cwd: a),
        ], to: ".claude/projects/-a/sess-1.jsonl")
        let c = Projects.claudeSessions(limit: 10)
        XCTAssertEqual(c.count, 1)
        XCTAssertEqual(c[0].title, "Real prompt")
        XCTAssertEqual(c[0].session, "sess-1")
        XCTAssertEqual(c[0].harnessID, "claude")
        XCTAssertEqual(c[0].projectPath, a)
    }

    func testClaudeCustomTitleLastWinsAndBeatsPrompt() throws {
        let a = try folder("alpha")
        try write([claudeUser("first", cwd: a),
                   jsonLine(["type": "custom-title", "customTitle": "One"]),
                   jsonLine(["type": "custom-title", "customTitle": "Two"])], to: ".claude/projects/-a/s.jsonl")
        XCTAssertEqual(Projects.claudeSessions(limit: 10).first?.title, "Two")
    }

    func testClaudeBlockContentAndNoPromptSkipped() throws {
        let a = try folder("alpha"), b = try folder("beta")
        let blocks = jsonLine(["type": "user", "cwd": a, "message": ["content": [["type": "tool_result"], ["type": "text", "text": "from blocks"]]]])
        try write([blocks], to: ".claude/projects/-a/s1.jsonl", age: 5)
        try write([claudeUser("<system>", cwd: b)], to: ".claude/projects/-b/s2.jsonl", age: 1)
        let c = Projects.claudeSessions(limit: 10)
        XCTAssertEqual(c.map(\.title), ["from blocks"])   // s2 has no real prompt: skipped
    }

    func testClaudeScratchAndAibarWorkspaceHidesProjectPath() throws {
        let ws = root.appendingPathComponent("Library/Application Support/aibar/ws").path
        try write([claudeUser("hello", cwd: ws)], to: ".claude/projects/-w/s.jsonl")
        let c = Projects.claudeSessions(limit: 10)
        XCTAssertEqual(c.count, 1)
        XCTAssertNil(c[0].projectPath)
        XCTAssertEqual(c[0].workingDirectory, ws)
    }

    func testTitleTruncatedTo80AndFirstLineUsed() throws {
        let a = try folder("alpha")
        try write([claudeUser(String(repeating: "x", count: 200), cwd: a)], to: ".claude/projects/-a/s.jsonl")
        XCTAssertEqual(Projects.claudeSessions(limit: 10).first?.title.count, 80)
    }

    func testClaudeSessionsLimitAndOrder() throws {
        let a = try folder("alpha")
        for i in 0..<4 {
            try write([claudeUser("p\(i)", cwd: a)], to: ".claude/projects/-a/s\(i).jsonl", age: Double(i) * 10)
        }
        XCTAssertEqual(Projects.claudeSessions(limit: 2).map(\.title), ["p0", "p1"])
    }

    // MARK: Large files

    func testHugeFirstLineStillFindsCwdAndPrompt() throws {
        let a = try folder("alpha")
        // A 1 MB first record (pasted screenshot) spans several 256 KB chunks.
        let huge = jsonLine(["type": "user", "message": ["content": [["type": "image", "data": String(repeating: "A", count: 1_000_000)]]]])
        try write([huge, claudeUser("after the image", cwd: a)], to: ".claude/projects/-a/s.jsonl")
        XCTAssertEqual(Projects.recent(for: "claude").map(\.path), [a])
        XCTAssertEqual(Projects.claudeSessions(limit: 5).first?.title, "after the image")
    }

    func testForEachLineChunkBoundariesAndStop() throws {
        let lines = (0..<2000).map { "line-\($0)-" + String(repeating: "z", count: 300) }   // ~620 KB, many chunks
        let url = try write(lines, to: "big.jsonl")
        var got: [String] = []
        Projects.forEachLine(url) { got.append(String(decoding: $0, as: UTF8.self)); return false }
        XCTAssertEqual(got, lines)
        var count = 0
        Projects.forEachLine(url) { _ in count += 1; return count == 3 }
        XCTAssertEqual(count, 3)
    }

    func testForEachLineHonorsMaxBytesAndKeepsUnterminatedTail() throws {
        let url = root.appendingPathComponent("t.jsonl")
        try "a\nb\ntail".write(to: url, atomically: true, encoding: .utf8)
        var got: [String] = []
        Projects.forEachLine(url) { got.append(String(decoding: $0, as: UTF8.self)); return false }
        XCTAssertEqual(got, ["a", "b", "tail"])

        let big = try write([String(repeating: "q", count: 600_000), "second"], to: "m.jsonl")
        var seen = 0
        Projects.forEachLine(big, maxBytes: 256_000) { _ in seen += 1; return false }
        // Stops after the first 256 KB chunk; the partial line is delivered as the tail, "second" is never read.
        XCTAssertEqual(seen, 1)
    }

    // MARK: Codex

    func testCodexRecentFoldersAndTitleFromIndex() throws {
        let a = try folder("alpha"), b = try folder("beta")
        try write([codexMeta(id: "id-a", cwd: a), codexUser("prompt a")], to: ".codex/sessions/2026/11/01/rollout-a.jsonl", age: 100)
        try write([codexMeta(id: "id-b", cwd: b), codexUser("prompt b")], to: ".codex/sessions/2026/11/02/rollout-b.jsonl", age: 10)
        try write([jsonLine(["id": "id-a", "thread_name": "Old name"]),
                   jsonLine(["id": "id-a", "thread_name": "Renamed"])], to: ".codex/session_index.jsonl")
        XCTAssertEqual(Projects.recent(for: "codex").map(\.path), [b, a])
        XCTAssertEqual(Projects.recent(for: "codex").first?.sources, ["ChatGPT"])
        let c = Projects.codexSessions(limit: 10)
        XCTAssertEqual(c.map(\.session), ["id-b", "id-a"])
        XCTAssertEqual(c.map(\.title), ["prompt b", "Renamed"])
        XCTAssertEqual(c.first?.harnessID, "codex")
    }

    func testCodexSkipsInjectedPromptsAndSessionsWithoutTitle() throws {
        let a = try folder("alpha"), b = try folder("beta")
        try write([codexMeta(id: "id-a", cwd: a), codexUser("# AGENTS.md instructions for x"),
                   codexUser("<environment_context>"), codexUser("Real one")], to: ".codex/sessions/2026/11/01/a.jsonl", age: 5)
        try write([codexMeta(id: "id-b", cwd: b), codexUser("<only injected>")], to: ".codex/sessions/2026/11/01/b.jsonl", age: 1)
        XCTAssertEqual(Projects.codexSessions(limit: 10).map(\.title), ["Real one"])
    }

    func testCodexDeduplicatesBySessionIdKeepingNewest() throws {
        let a = try folder("alpha")
        let old = try write([codexMeta(id: "same", cwd: a), codexUser("old")], to: ".codex/sessions/2026/11/01/old.jsonl", age: 500)
        try write([codexMeta(id: "same", cwd: a), codexUser("new")], to: ".codex/sessions/2026/11/02/new.jsonl", age: 5)
        let c = Projects.codexSessions(limit: 10)
        XCTAssertEqual(c.count, 1)
        XCTAssertEqual(c[0].title, "new")
        XCTAssertGreaterThan(c[0].updated, (try? old.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantFuture)
        XCTAssertEqual(Projects.recent(for: "codex").count, 1)   // one folder
    }

    func testCodexThrowawayAndMissingFoldersExcluded() throws {
        let good = try folder("good")
        let tmp = root.appendingPathComponent("Documents/Codex/2026-11-28/slug").path
        try fm.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        try write([codexMeta(id: "1", cwd: good)], to: ".codex/sessions/2026/11/01/1.jsonl")
        try write([codexMeta(id: "2", cwd: tmp)], to: ".codex/sessions/2026/11/01/2.jsonl")
        try write([codexMeta(id: "3", cwd: root.appendingPathComponent("gone").path)], to: ".codex/sessions/2026/11/01/3.jsonl")
        XCTAssertEqual(Projects.recent(for: "codex").map(\.path), [good])
    }

    func testUnknownHarnessAndEmptyRoot() {
        XCTAssertTrue(Projects.recent(for: "gemini").isEmpty)
        XCTAssertTrue(Projects.recent(for: "claude").isEmpty)
        XCTAssertTrue(Projects.claudeSessions(limit: 5).isEmpty)
        XCTAssertTrue(Projects.codexSessions(limit: 5).isEmpty)
    }

    func testChangingRootClearsCache() throws {
        let a = try folder("alpha")
        try write([claudeUser("hi", cwd: a)], to: ".claude/projects/-a/s.jsonl")
        XCTAssertEqual(Projects.recent(for: "claude").count, 1)
        let other = root.appendingPathComponent("other")
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        Projects.root = other
        XCTAssertTrue(Projects.recent(for: "claude").isEmpty)
    }
}
