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
        didSet {
            UserDefaults.standard.set(harnessID, forKey: "harness")
            guard oldValue != harnessID else { return }
            newConversation()
            // Each agent keeps its own folder: switching brings back the one last used with it.
            let folder = rememberedProject(for: harnessID)
            if folder != projectPath { projectPath = folder }
        }
    }
    @Published var fullAccess: Bool {
        didSet { UserDefaults.standard.set(fullAccess, forKey: "fullAccess") }
    }
    /// Folder the agent works in; nil = aibar's own workspace (or home with full access).
    @Published var projectPath: String? {
        didSet {
            UserDefaults.standard.set(projectPath, forKey: "project")
            UserDefaults.standard.set(projectPath ?? "", forKey: "project.\(harnessID)")   // "" = No project
            if oldValue != projectPath { newConversation() }
        }
    }

    /// The folder last selected with this agent; the first time, the folder it was last used in
    /// (from its own history), else no project.
    private func rememberedProject(for harnessID: String) -> String? {
        if let saved = UserDefaults.standard.string(forKey: "project.\(harnessID)") {
            return saved.isEmpty ? nil : existingFolder(saved)
        }
        return Projects.recent(for: harnessID).first.flatMap { existingFolder($0.path) }
    }

    private static func isFolder(_ path: String) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &d) && d.boolValue
    }

    /// The folder if it still exists; otherwise nil, and the next request says it fell back to No project.
    private func existingFolder(_ path: String) -> String? {
        if Self.isFolder(path) { return path }
        folderNotice = Self.folderNotice(path)
        return nil
    }

    private static func folderNotice(_ path: String) -> String {
        "The folder “\((path as NSString).lastPathComponent)” no longer exists, so aibar switched to No project."
    }
    /// Said at the top of the next request's transcript.
    private var folderNotice: String?

    @Published var conversation: Conversation?
    /// Tools Claude Code wanted but wasn't allowed to use in the last run.
    @Published var blocked: [String] = []
    /// The last run failed (offer a retry with full access for harnesses without per-tool approvals).
    @Published var lastRunFailed = false
    /// Why the last run failed, with a next step (login, install, retry...); nil when it succeeded.
    @Published var failure: RunFailure?
    private var lastPrompt: String?
    /// The agent's reply from the latest run (read aloud when enabled).
    @Published var lastAnswer = ""
    /// A finished run the user hasn't looked at yet (shown as "Done"/"Failed" in the status chip).
    @Published var unseenResult = false
    /// The chat panel is tucked away (minimized) while the conversation, and any run, continues.
    /// The field's status chip brings it back. Set by the panel's Minimize button, Esc, and the app
    /// delegate when you switch to another app.
    @Published var panelHidden = false
    /// Tool steps of the current/last run ("Bash: ls"); shown only in a collapsed disclosure.
    @Published var steps: [String] = []
    /// Assistant text streamed since the last tool step; the final answer if the harness sends no result text.
    private var pendingText = ""

    func hidePanel() { if !panelHidden { panelHidden = true; onChange?() } }
    func showPanel() { if panelHidden { panelHidden = false }; markSeen(); onChange?() }

    enum AgentState { case idle, working, needsApproval, done, failed }
    var agentState: AgentState {
        if running { return .working }
        if !blocked.isEmpty { return .needsApproval }
        if unseenResult { return lastRunFailed ? .failed : .done }
        return .idle
    }

    func markSeen() { if unseenResult { unseenResult = false } }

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
        if let p = projectPath, !Self.isFolder(p) {
            projectPath = nil
            folderNotice = Self.folderNotice(p)
            UserDefaults.standard.set(nil, forKey: "project")
            UserDefaults.standard.set("", forKey: "project.\(harnessID)")
        }
        // didSet doesn't run in init: record the starting folder for the starting agent.
        if UserDefaults.standard.string(forKey: "project.\(harnessID)") == nil {
            UserDefaults.standard.set(projectPath ?? "", forKey: "project.\(harnessID)")
        }
        runner.onEvent = { [weak self] in self?.handle($0) }
    }

    func submit(harnessOverride: String? = nil) {
        let prompt = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        if let h = harnessOverride, h != harnessID { harnessID = h }
        input = ""
        var notice = folderNotice
        folderNotice = nil
        // The project (or this conversation's folder) was deleted or moved since it was chosen.
        if let p = projectPath, !Self.isFolder(p) {
            notice = Self.folderNotice(p)
            projectPath = nil               // starts a fresh conversation
        }
        if let c = conversation, !Self.isFolder(c.workingDirectory) {
            notice = Self.folderNotice(c.workingDirectory)
            conversation = nil
            transcript = ""
            steps = []
        }
        if conversation == nil {
            conversation = Conversation(harnessID: harnessID, session: nil, projectPath: projectPath,
                                        workingDirectory: workingDirectory.path,
                                        title: String(prompt.prefix(80)), transcript: "", updated: Date())
        }
        if !transcript.isEmpty { transcript += "\n\n" }
        if let notice { transcript += "ℹ︎ \(notice)\n\n" }
        lastPrompt = prompt
        transcript += "› \(prompt)\n\n"
        panelHidden = false
        start(prompt)
    }

    private func start(_ prompt: String, extraAllowed: [String] = [], forceFullAccess: Bool = false) {
        Speaker.shared.stop()
        blocked = []
        lastRunFailed = false
        failure = nil
        lastAnswer = ""
        steps = []
        pendingText = ""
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

    /// Run the last request again (after logging in, or after a stall).
    func retryLastPrompt() {
        guard conversation != nil, let p = lastPrompt else { return }
        transcript += "\n↻ Trying again\n\n"
        start(p)
    }

    /// Next step for a failure: sign in through Terminal.
    func openLogin() { harness.openLogin() }
    func openInstallPage() { NSWorkspace.shared.open(harness.installURL) }
    func chooseAnotherAgent() { showHarnessMenu?() }
    func useNoProject() { projectPath = nil }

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
        Speaker.shared.stop()
        runner.cancel()
        running = false
        status = ""
        transcript += "\n(stopped)"
        persist()
        onChange?()
    }

    /// Stop a running job, else close the conversation (it stays in history). No longer bound to Esc.
    func dismiss() {
        if running { cancel(); return }
        newConversation()
    }

    /// Close button: stop any run, then close the conversation (it stays in history).
    func closeConversation() {
        if running { cancel() }
        newConversation()
    }

    func newConversation() {
        Speaker.shared.stop()
        guard !running else { return }
        conversation = nil
        blocked = []
        failure = nil
        lastAnswer = ""
        unseenResult = false
        transcript = ""
        steps = []
        pendingText = ""
        status = ""
        onChange?()
    }

    func resume(_ c: Conversation) {
        Speaker.shared.stop()
        if running { runner.cancel(); running = false }
        // Assign without triggering newConversation via didSet.
        let target = c
        if harnessID != target.harnessID { harnessID = target.harnessID }
        if projectPath != target.projectPath { projectPath = target.projectPath }
        conversation = target
        failure = nil
        transcript = target.transcript
        steps = []
        pendingText = ""
        panelHidden = false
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
            steps.append(s)
            pendingText = ""
        case .text(let t):
            pendingText += t
        case .blocked(let tools):
            blocked = tools
        case .failure(let f):
            failure = f
            // Nothing ran: give the request back so it can go to another agent.
            if f.kind == .notInstalled, input.isEmpty, let p = lastPrompt { input = p }
        case .finished(let ok, let text, let s):
            if let s { conversation?.session = s }
            running = false
            lastRunFailed = !ok
            status = ""
            // Final answer: Claude's `result` if present, else the text after the last tool step.
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let pending = pendingText.trimmingCharacters(in: .whitespacesAndNewlines)
            pendingText = ""
            let answer = trimmed.isEmpty ? pending : trimmed
            if !answer.isEmpty {
                transcript += (ok ? "" : "✕ ") + answer + "\n"
            } else if !ok {
                transcript += "✕ Failed.\n"
            }
            if ok, !answer.isEmpty { lastAnswer = answer }
            if ok { Speaker.shared.speakReply(lastAnswer) }
            unseenResult = true
            persist()
        }
        onChange?()
    }
}
