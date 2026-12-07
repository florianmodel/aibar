import SwiftUI
import AppKit
import ApplicationServices

struct OnboardingActions {
    var makeRoomInDock: () -> Void
    var chooseHarness: (String) -> Void
}

enum Onboarding {
    private static let key = "onboarding.complete"
    private static var window: NSWindow?

    static var isComplete: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    static func showIfNeeded(_ actions: OnboardingActions) {
        if !isComplete { show(actions) }
    }

    static func show(_ actions: OnboardingActions) {
        if let w = window {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let model = OnboardingModel(actions: actions)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 540),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Welcome to aibar"
        w.isReleasedWhenClosed = false
        model.close = { [weak w] in w?.close() }
        w.contentView = NSHostingView(rootView: OnboardingView(model: model))
        w.center()
        let obs = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            model.stop()
            window = nil
        }
        model.closeObserver = obs
        window = w
        model.start()
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }
}

enum HarnessState: Equatable {
    case notInstalled, checking, ready
    case failed(String)
    case needsSignIn(String)
}

final class OnboardingModel: ObservableObject {
    let actions: OnboardingActions
    @Published var accessibility = AXIsProcessTrusted()
    @Published var roomMade = DockSpacer.installedCount > 0
    @Published var states: [String: HarnessState] = [:]
    @Published var selected: String?
    /// On by default on first run, so the space normally just stays; setup re-opened later shows the real setting.
    @Published var launchAtLogin = Onboarding.isComplete ? AppSettings.launchAtLogin : true
    var close: () -> Void = {}
    var closeObserver: Any?
    private var timer: Timer?
    private var runners: [String: HarnessRunner] = [:]
    private var timeouts: [String: DispatchWorkItem] = [:]

    init(actions: OnboardingActions) { self.actions = actions }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.accessibility = AXIsProcessTrusted()
            self.roomMade = DockSpacer.installedCount > 0
        }
        for h in Harnesses.all {
            if h.isInstalled { check(h) } else { states[h.id] = .notInstalled }
        }
    }

    func stop() {
        timer?.invalidate(); timer = nil
        timeouts.values.forEach { $0.cancel() }
        timeouts = [:]
        runners.values.forEach { $0.onEvent = nil; $0.cancel() }
        runners = [:]
        if let o = closeObserver { NotificationCenter.default.removeObserver(o); closeObserver = nil }
    }

    private func check(_ h: Harness) {
        states[h.id] = .checking
        let runner = HarnessRunner()
        runners[h.id] = runner
        let id = h.id
        var done = false
        let finish: (HarnessState) -> Void = { [weak self] st in
            guard let self, !done else { return }
            done = true
            self.timeouts[id]?.cancel()
            self.timeouts[id] = nil
            self.states[id] = st
            if st == .ready, self.selected == nil {
                self.selected = id
                self.actions.chooseHarness(id)
            }
        }
        runner.onEvent = { ev in
            if case let .finished(ok, text, _) = ev {
                if ok { finish(.ready); return }
                let lower = text.lowercased()
                let isAuth = ["auth", "login", "log in", "oauth"].contains { lower.contains($0) }
                let first = text.split(whereSeparator: \.isNewline).first.map(String.init)?
                    .trimmingCharacters(in: .whitespaces) ?? "Unknown error"
                finish(isAuth ? .needsSignIn(first) : .failed(first))
            }
        }
        let work = DispatchWorkItem { [weak runner] in
            runner?.onEvent = nil
            runner?.cancel()
            finish(.failed("Timed out after 60 s"))
        }
        timeouts[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: work)
        runner.run(h, prompt: "Reply with just: ok", fullAccess: false, resume: nil,
                   cwd: HarnessRunner.workingDirectory(fullAccess: false))
    }

    func select(_ id: String) {
        guard states[id] == .ready else { return }
        selected = id
        actions.chooseHarness(id)
    }

    func openAccessibility() {
        DockLocator.requestTrust()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func setLaunchAtLogin(_ on: Bool) {
        launchAtLogin = on
        AppSettings.launchAtLogin = on
    }

    func done() {
        AppSettings.launchAtLogin = launchAtLogin
        Onboarding.isComplete = true
        close()
    }
}

private func signInHint(_ id: String) -> String {
    switch id {
    case "claude": return "Run `claude /login`"
    case "codex": return "Open the ChatGPT app and sign in"
    case "gemini": return "Run `gemini` once to sign in"
    default: return "Sign in to the CLI"
    }
}

private func installHint(_ id: String) -> String {
    switch id {
    case "claude": return "npm i -g @anthropic-ai/claude-code"
    case "codex": return "Install the ChatGPT app"
    case "gemini": return "npm i -g @google/gemini-cli"
    default: return "Install the CLI"
    }
}

struct OnboardingView: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            stepRow(done: model.accessibility, title: "Allow Accessibility",
                    detail: "aibar reads the Dock's layout to sit inside it.") {
                Button("Open Settings") { model.openAccessibility() }
            }
            stepRow(done: model.roomMade, title: "Make room in the Dock",
                    detail: "Adds blank spaces after your apps. Changing the space restarts the Dock once. Quitting aibar removes the space again (another Dock restart); opening it puts it back. Minimized windows are re-minimized once Accessibility is granted. Remove the space any time from the menu bar.") {
                Button("Make Room") { model.actions.makeRoomInDock() }
            }
            Toggle("Launch at login, so the space normally just stays", isOn: Binding(
                get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                .toggleStyle(.checkbox)
                .padding(.leading, 34)
            stepRow(done: model.selected != nil, title: "Pick your agent",
                    detail: "Choose a ready agent to answer your prompts.") { EmptyView() }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Harnesses.all, id: \.id) { h in harnessRow(h) }
            }
            .padding(.leading, 34)
            Spacer(minLength: 0)
            Divider()
            HStack {
                Text("Shortcut ⌃⌥Space opens the field anywhere.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { model.done() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520, height: 540)
    }

    private func stepRow<A: View>(done: Bool, title: String, detail: String,
                                  @ViewBuilder action: () -> A) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(done ? Color.green : Color.secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            action()
        }
    }

    private func harnessRow(_ h: Harness) -> some View {
        let st = model.states[h.id] ?? .checking
        let ready = st == .ready
        return HStack(spacing: 8) {
            Image(systemName: model.selected == h.id ? "largecircle.fill.circle" : "circle")
                .foregroundStyle(ready ? Color.accentColor : Color.secondary.opacity(0.5))
            Image(nsImage: h.icon).resizable().frame(width: 18, height: 18)
            Text(h.name)
            Spacer()
            stateLabel(h, st)
        }
        .contentShape(Rectangle())
        .onTapGesture { model.select(h.id) }
    }

    @ViewBuilder private func stateLabel(_ h: Harness, _ st: HarnessState) -> some View {
        switch st {
        case .notInstalled:
            Text("Not installed · \(installHint(h.id))").font(.caption).foregroundStyle(.secondary)
        case .checking:
            Text("Checking…").font(.caption).foregroundStyle(.secondary)
        case .ready:
            Text("Ready").font(.caption).foregroundStyle(.green)
        case .failed(let msg):
            Text(msg).font(.caption).foregroundStyle(.orange).lineLimit(1)
        case .needsSignIn(let msg):
            Text("Needs sign-in: \(msg) — \(signInHint(h.id))")
                .font(.caption).foregroundStyle(.orange).lineLimit(2).multilineTextAlignment(.trailing)
        }
    }
}
