import AppIntents
import AppKit

/// System Settings → Focus → <a Focus> → Focus filters → aibar: pick the agent and project
/// to use while that Focus is on. When it ends, aibar returns to what you had before.

enum AgentChoice: String, AppEnum {
    case claude, codex, gemini
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Agent"
    static let caseDisplayRepresentations: [AgentChoice: DisplayRepresentation] = [
        .claude: "Claude Code",
        .codex: "ChatGPT",
        .gemini: "Gemini CLI",
    ]
}

struct ProjectEntity: AppEntity {
    /// Folder path; empty string means "No project".
    let id: String
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Project"
    static let defaultQuery = ProjectQuery()
    var displayRepresentation: DisplayRepresentation {
        id.isEmpty ? "No project" : DisplayRepresentation(title: "\((id as NSString).lastPathComponent)", subtitle: "\(id)")
    }
}

struct ProjectQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [ProjectEntity] {
        identifiers.map(ProjectEntity.init(id:))
    }
    func suggestedEntities() async throws -> [ProjectEntity] {
        var seen = Set<String>()
        let paths = (Projects.recent(for: "claude") + Projects.recent(for: "codex"))
            .sorted { $0.lastUsed > $1.lastUsed }
            .map(\.path)
            .filter { seen.insert($0).inserted }
        return [ProjectEntity(id: "")] + paths.map(ProjectEntity.init(id:))
    }
}

struct AibarFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Set agent and project"
    static let description = IntentDescription("Use a specific agent and project in aibar while this Focus is on.")

    @Parameter(title: "Agent") var agent: AgentChoice?
    @Parameter(title: "Project") var project: ProjectEntity?

    var displayRepresentation: DisplayRepresentation {
        let a = agent.map { AgentChoice.caseDisplayRepresentations[$0]?.title ?? "" } ?? "Unchanged"
        let p = project.map { $0.id.isEmpty ? "No project" : ($0.id as NSString).lastPathComponent } ?? "Unchanged"
        return DisplayRepresentation(title: "\(a)", subtitle: "\(p)")
    }

    private static let savedKey = "focus.saved"     // what was selected before the Focus started
    private static let appliedKey = "focus.applied" // what the filter set
    private static let filterKey = "focus.filter"   // which filter that was

    /// Never overrides a choice made by hand: the system also re-sends the filter while a Focus
    /// is on (e.g. at launch), and when the Focus ends only what the filter set is put back.
    @MainActor
    func perform() async throws -> some IntentResult {
        guard let model = AppDelegate.shared?.model else { return .result() }
        let d = UserDefaults.standard
        let current = ["harness": model.harnessID, "project": model.projectPath ?? ""]
        if agent == nil && project == nil {
            // Focus ended (the system calls us with the filter cleared).
            if let saved = d.dictionary(forKey: Self.savedKey) as? [String: String],
               let applied = d.dictionary(forKey: Self.appliedKey) as? [String: String] {
                if let h = saved["harness"], applied["harness"] == current["harness"] { model.harnessID = h }
                if let p = saved["project"], applied["project"] == current["project"] { model.projectPath = p.isEmpty ? nil : p }
            }
            d.removeObject(forKey: Self.savedKey)
            d.removeObject(forKey: Self.appliedKey)
            d.removeObject(forKey: Self.filterKey)
            return .result()
        }
        // Same filter delivered again: the user may have changed things since; leave them.
        let filter = "\(agent?.rawValue ?? "-")|\(project?.id ?? "-")"
        if d.string(forKey: Self.filterKey) == filter { return .result() }
        var wanted = current
        if let agent, Harnesses.byID(agent.rawValue).isInstalled { wanted["harness"] = agent.rawValue }
        if let project { wanted["project"] = project.id }
        if d.dictionary(forKey: Self.savedKey) == nil { d.set(current, forKey: Self.savedKey) }
        d.set(wanted, forKey: Self.appliedKey)
        d.set(filter, forKey: Self.filterKey)
        if let h = wanted["harness"], h != model.harnessID { model.harnessID = h }
        if let p = wanted["project"], p != current["project"] { model.projectPath = p.isEmpty ? nil : p }
        return .result()
    }
}
