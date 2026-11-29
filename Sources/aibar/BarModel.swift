import SwiftUI
import AppKit

final class BarModel: ObservableObject {
    @Published var input = ""
    @Published var status = ""          // live one-liner while running
    @Published var transcript = ""      // shown in the result panel
    @Published var running = false
    @Published var tileSize: CGFloat = 50
    @Published var pinned = false       // drawn as a free-standing pill (Dock hidden / no Dock access)
    @Published var harnessID: String {
        didSet { UserDefaults.standard.set(harnessID, forKey: "harness"); if oldValue != harnessID { newConversation() } }
    }
    @Published var fullAccess: Bool {
        didSet { UserDefaults.standard.set(fullAccess, forKey: "fullAccess") }
    }
    /// Folder the agent works in; nil = aibar's own workspace (or home with full access).
    @Published var projectPath: String? {
        didSet {
            UserDefaults.standard.set(projectPath, forKey: "project")
            if oldValue != projectPath { newConversation() }
        }
    }

    @Published var conversation: Conversation?
    /// Tools Claude Code wanted but wasn't allowed to use in the last run.
    @Published var blocked: [String] = []
    /// The last run failed (offer a retry with full access for harnesses without per-tool approvals).
    @Published var lastRunFailed = false
    /// The agent's reply from the latest run (for "Copy answer").
    @Published var lastAnswer = ""
    /// A finished run the user hasn't looked at yet (shown as "Done"/"Failed" in the status chip).
    @Published var unseenResult = false

    enum AgentState { case idle, working, needsApproval, done, failed }
    var agentState: AgentState {
        if running { return .working }
        if !blocked.isEmpty { return .needsApproval }
        if unseenResult { return lastRunFailed ? .failed : .done }
        return .idle
    }

    func markSeen() { if unseenResult { unseenResult = false } }

    func copyLastAnswer() {
        let text = lastAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { NSSound.beep(); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    let runner = HarnessRunner()
    var onChange: (() -> Void)?
    /// Set by the app delegate: shows the project / history menu under the field's chip.
    var showMenu: (() -> Void)?
    /// Set by the app delegate: shows the agent picker under the field's icon.
    var showHarnessMenu: (() -> Void)?

    var harness: Harness { Harnesses.byID(harnessID) }
    var session: String? { conversation?.session }
    var showsResult: Bool { running || !transcript.isEmpty }
    var projectName: String { projectPath.map { ($0 as NSString).lastPathComponent } ?? "No project" }

    var workingDirectory: URL {
        if let p = projectPath { return URL(fileURLWithPath: p, isDirectory: true) }
        return HarnessRunner.workingDirectory(fullAccess: fullAccess)
    }

    init() {
        harnessID = UserDefaults.standard.string(forKey: "harness") ?? "claude"
        fullAccess = UserDefaults.standard.bool(forKey: "fullAccess")
        projectPath = UserDefaults.standard.string(forKey: "project")
        runner.onEvent = { [weak self] in self?.handle($0) }
    }

    func submit(harnessOverride: String? = nil) {
        let prompt = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        if let h = harnessOverride, h != harnessID { harnessID = h }
        input = ""
        if conversation == nil {
            conversation = Conversation(harnessID: harnessID, session: nil, projectPath: projectPath,
                                        workingDirectory: workingDirectory.path,
                                        title: String(prompt.prefix(80)), transcript: "", updated: Date())
        }
        if !transcript.isEmpty { transcript += "\n\n" }
        transcript += "› \(prompt)\n\n"
        start(prompt)
    }

    private func start(_ prompt: String, extraAllowed: [String] = [], forceFullAccess: Bool = false) {
        blocked = []
        lastRunFailed = false
        lastAnswer = ""
        unseenResult = false
        running = true
        status = "Starting \(harness.name)…"
        let cwd = URL(fileURLWithPath: conversation!.workingDirectory, isDirectory: true)
        runner.run(harness, prompt: prompt, fullAccess: fullAccess || forceFullAccess, resume: session, cwd: cwd,
                   allowed: Approvals.always(for: cwd.path) + extraAllowed)
        persist()
        onChange?()
    }

    // MARK: Approvals

    private let continuePrompt = "The tools you needed are now allowed. Please continue with my previous request."

    func allowOnce() {
        guard conversation != nil, !blocked.isEmpty else { return }
        let tools = blocked
        transcript += "\n✓ Allowed once: \(tools.joined(separator: ", "))\n\n"
        start(continuePrompt, extraAllowed: tools)
    }

    func allowAlways() {
        guard let c = conversation, !blocked.isEmpty else { return }
        let tools = blocked
        Approvals.add(tools, for: c.workingDirectory)
        transcript += "\n✓ Always allowed in \((c.workingDirectory as NSString).lastPathComponent): \(tools.joined(separator: ", "))\n\n"
        start(continuePrompt)
    }

    func retryWithFullAccess() {
        guard conversation != nil else { return }
        transcript += "\n✓ Retrying once with full access\n\n"
        start(session == nil ? (conversation?.title ?? continuePrompt) : continuePrompt, forceFullAccess: true)
    }

    /// Entry point for Spotlight / URL scheme: run a prompt in a fresh conversation.
    func ask(_ prompt: String, harness id: String?) {
        if running { runner.cancel(); running = false }
        newConversation()
        input = prompt
        submit(harnessOverride: id)
    }

    func cancel() {
        runner.cancel()
        running = false
        status = ""
        transcript += "\n(stopped)"
        persist()
        onChange?()
    }

    /// Esc: stop a running job, else close the conversation (it stays in history).
    func dismiss() {
        if running { cancel(); return }
        newConversation()
    }

    func newConversation() {
        guard !running else { return }
        conversation = nil
        blocked = []
        lastAnswer = ""
        unseenResult = false
        transcript = ""
        status = ""
        onChange?()
    }

    func resume(_ c: Conversation) {
        if running { runner.cancel(); running = false }
        // Assign without triggering newConversation via didSet.
        let target = c
        if harnessID != target.harnessID { harnessID = target.harnessID }
        if projectPath != target.projectPath { projectPath = target.projectPath }
        conversation = target
        transcript = target.transcript
        status = ""
        onChange?()
    }

    private func persist() {
        guard var c = conversation else { return }
        c.transcript = transcript
        c.updated = Date()
        conversation = c
        History.save(c)
    }

    private func handle(_ e: HarnessEvent) {
        switch e {
        case .started(let s):
            if let s { conversation?.session = s }
            status = "Thinking…"
        case .status(let s):
            status = s
            transcript += "  ⏺ \(s)\n"
        case .text(let t):
            transcript += t
            lastAnswer += t
        case .blocked(let tools):
            blocked = tools
        case .finished(let ok, let text, let s):
            if let s { conversation?.session = s }
            running = false
            lastRunFailed = !ok
            status = ""
            // Claude repeats the final message in `result`; only append it if we haven't streamed it.
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !transcript.contains(trimmed) {
                transcript += (ok ? "" : "✕ ") + trimmed + "\n"
            } else if !ok && trimmed.isEmpty {
                transcript += "✕ Failed.\n"
            }
            if ok, !trimmed.isEmpty { lastAnswer = trimmed }   // the final message is the cleanest copy
            unseenResult = true
            persist()
        }
        onChange?()
    }
}
