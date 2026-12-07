import Cocoa
import SwiftUI
import Carbon.HIToolbox
import Combine

/// Borderless panel that can take keyboard focus without activating the app (Spotlight-style).
final class KeyPanel: NSPanel {
    /// Key only right after an explicit user action (click in this panel, hotkey, focusField).
    /// Otherwise AppKit promotes a nonactivating panel to key whenever another aibar window closes
    /// or orders out (Settings, onboarding, a menu, the chat panel), and keystrokes meant for
    /// another app land in the field.
    var keyAllowed = false
    override var canBecomeKey: Bool { keyAllowed }
    override var canBecomeMain: Bool { false }

    /// Every way of losing key ends the permission: the next focus needs a new user action.
    override func resignKey() {
        keyAllowed = false
        super.resignKey()
    }

    /// Whether a click should also focus the prompt field (true only for the field's own panel).
    var focusesField = false
    /// Called for Esc when nothing inside the panel handled it (the chat panel uses this to close).
    var onEscape: (() -> Void)?

    /// Take key focus on the very first click, even after the Dock hid and showed again.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, !isKeyWindow {
            keyAllowed = true
            // Typing must only land in the field while aibar is the active app.
            if focusesField, !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
            makeKey()
            if focusesField { NotificationCenter.default.post(name: .aibarFocusField, object: self) }
        }
        // Esc reaches the panel even when selectable text has focus.
        if event.type == .keyDown, event.keyCode == 53, let onEscape {
            onEscape()
            return
        }
        super.sendEvent(event)
    }

    override func cancelOperation(_ sender: Any?) {
        if let onEscape { onEscape() } else { super.cancelOperation(sender) }
    }
}

private func makePanel<V: View>(_ view: V) -> KeyPanel {
    let p = KeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = false
    p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
    p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    p.hidesOnDeactivate = false
    p.isMovable = false
    let host = NSHostingView(rootView: view)
    host.sizingOptions = []
    p.contentView = host
    return p
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let model = BarModel()
    let locator = DockLocator()
    var fieldPanel: KeyPanel!
    var resultPanel: KeyPanel!
    var statusItem: NSStatusItem!
    var displayLink: CADisplayLink?
    var tick = 0
    var hotUntil = Date.distantPast   // keep polling every frame until then

    let watcher = DockWatcher()

    @objc func frameTick() {
        relayout(force: false)
        // Nothing moving any more: stop per-frame work until the next trigger.
        if Date() >= hotUntil { displayLink?.isPaused = true }
    }

    /// Track the Dock every frame for the next `seconds`.
    func wake(_ seconds: TimeInterval) {
        hotUntil = max(hotUntil, Date().addingTimeInterval(seconds))
        displayLink?.isPaused = false
    }
    var lastDockFrame: CGRect = .zero
    var wasMoving = false
    var lastShownField: CGRect?     // field frame the last time the Dock was fully shown
    var fieldFocused = false
    var summoned = false            // opened with the hotkey: stay visible even if the Dock is hidden
    var hotKey: EventHotKeyRef?

    /// The running delegate. With the SwiftUI lifecycle NSApp.delegate is SwiftUI's own object,
    /// so intents and other entry points reach the app through this.
    static private(set) weak var shared: AppDelegate?

    private var sigtermSource: DispatchSourceSignal?
    private var fullAccessSink: AnyCancellable?

    func applicationDidFinishLaunching(_ note: Notification) {
        AppDelegate.shared = self
        NSApp.setActivationPolicy(.accessory)
        fieldPanel = makePanel(FieldView(model: model) { [weak self] f in
            self?.fieldFocused = f
            self?.relayout(force: true)
        })
        fieldPanel.focusesField = true
        resultPanel = makePanel(ResultView(model: model))
        // Esc in the chat panel only tucks it away (Stop/Close are explicit buttons); a run keeps going.
        resultPanel.onEscape = { [weak self] in
            guard let self else { return }
            self.resultPanel.resignKey()
            self.model.hidePanel()
        }
        resultPanel.hasShadow = true
        model.onChange = { [weak self] in self?.relayout(force: true) }
        model.showMenu = { [weak self] in self?.popUpProjectMenu() }
        model.showHarnessMenu = { [weak self] in self?.popUpHarnessMenu() }
        // Clicking anywhere else releases the field so it goes back to riding with the Dock.
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
                                               object: fieldPanel, queue: .main) { [weak self] _ in
            self?.fieldFocused = false
            NotificationCenter.default.post(name: .aibarBlurField, object: nil)
            self?.relayout(force: true)
        }

        // Switching to another app tucks the chat panel away (a run keeps going; the field's chip
        // brings it back) and drops any key permission so nothing can grab focus while inactive.
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.fieldPanel.keyAllowed = false
            self.resultPanel.keyAllowed = false
            NotificationCenter.default.post(name: .aibarBlurField, object: nil)
            self.tuckPanel()
        }
        // Clicks in other apps never reach our windows: a global monitor sees them (outside aibar only).
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] _ in
            guard let self, self.resultPanel.isVisible else { return }
            let p = NSEvent.mouseLocation
            if !self.resultPanel.frame.contains(p), !self.fieldPanel.frame.contains(p) { self.tuckPanel() }
        }

        setupStatusItem()
        registerHotKey()
        DockSpacer.verify()
        DockSpacer.restoreIfWanted()
        quitOnSIGTERM()
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.reconcileDockOrientation() }
        closePlaceholderSettings()
        DispatchQueue.main.async { self.closePlaceholderSettings() }

        if !DockLocator.isTrusted { DockLocator.requestTrust() }

        fieldPanel.orderFrontRegardless()
        // Frame-synced updates so the field moves with the Dock's own animation.
        let link = (NSScreen.screens.first ?? NSScreen.main!).displayLink(target: self, selector: #selector(frameTick))
        link.add(to: .main, forMode: .common)
        displayLink = link
        watcher.wake = { [weak self] secs in self?.wake(secs) }
        watcher.start()
        wake(1.0)
        Onboarding.showIfNeeded(onboardingActions)
        Diagnostics.offerAfterCrash { [weak self] in self?.model.harnessID ?? "?" }

        let wc = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            wc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.relayout(force: true) }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in self?.relayout(force: true) }
    }

    // MARK: Layout

    func relayout(force: Bool) {
        tick += 1
        // Per-frame calls only happen during a wake burst (see DockWatcher); forced calls always run.
        guard force || Date() < hotUntil else { return }

        // Held on screen only while you're typing or a task runs; otherwise it rides with the Dock.
        if !fieldPanel.isKeyWindow { summoned = false }
        let pinned = summoned
        var field: CGRect
        var dockShown = false

        // Per frame while the Dock slides: a single AX read (see quickLayout); otherwise a full layout.
        var quick = DockLocator.isTrusted && !force ? locator.quickLayout() : nil
        // Standing still: refresh fully right after a slide ends (settle) and every 12th frame
        // (icons added/removed), otherwise keep the per-frame cost at one AX call while the
        // pointer waits at the edge, just before the Dock starts to reveal.
        if let q = quick, q.dockFrame == lastDockFrame, wasMoving || tick % 12 == 0 { quick = nil }
        if DockLocator.isTrusted, let layout = quick ?? locator.layout(spacerCount: DockSpacer.installedCount),
           layout.dockFrame.width > layout.dockFrame.height {   // vertical (left/right) Docks have no room: float instead
            let dock = layout.dockFrame
            watcher.dockFrame = dock
            let screen = NSScreen.screens.first { $0.frame.intersects(dock.insetBy(dx: 0, dy: -dock.height)) }
                ?? NSScreen.main!
            let moving = dock != lastDockFrame
            if moving { wake(0.6); traceDock(dock, quick: quick != nil) }
            lastDockFrame = dock
            wasMoving = moving
            dockShown = dock.minY >= screen.frame.minY - 1 && !moving
            // Magnification enlarges icons under the pointer; size the text from the Dock's base tile size.
            // (Skipped on quick frames: the size doesn't change mid-slide and the call goes to the Dock.)
            let baseTile = quick != nil ? model.tileSize
                : PrivateDock.tileSize.map { min($0 + 2, layout.tileSize) } ?? layout.tileSize
            if abs(model.tileSize - baseTile) > 0.5 { model.tileSize = baseTile }

            let h = baseTile * 0.98
            if let slot = layout.slot {
                let inset = layout.tileSize * 0.12
                field = CGRect(x: slot.minX + inset, y: layout.iconCenterY - h / 2, width: slot.width - inset * 2, height: h)
            } else {
                // No room made yet: sit right beside the Dock.
                field = CGRect(x: dock.maxX + 10, y: layout.iconCenterY - h / 2, width: layout.tileSize * 7.7, height: h)
            }
            if dockShown { lastShownField = field }
        } else {
            // No Accessibility access: float as a pill at the bottom centre of the main screen.
            let s = NSScreen.main!.visibleFrame
            field = CGRect(x: s.midX - 190, y: s.minY + 12, width: 380, height: 36)
            lastShownField = field
            dockShown = false
        }

        // When pinned, follow the Dock up but never down: hold at the shown position while it hides.
        var held = false
        if pinned, let shown = lastShownField, field.minY < shown.minY - 0.5 {
            field = shown
            held = true
        }
        let pill = held || !DockLocator.isTrusted
        if model.pinned != pill { model.pinned = pill }

        // Sliding only changes the origin: move the window without making SwiftUI lay out and redraw.
        if fieldPanel.frame.size == field.size {
            if fieldPanel.frame.origin != field.origin { fieldPanel.setFrameOrigin(field.origin) }
        } else {
            fieldPanel.setFrame(field, display: true)
        }
        if !fieldPanel.isVisible { fieldPanel.orderFrontRegardless() }

        if model.showsResult && !model.panelHidden {
            let w = max(field.width, 460)
            let h: CGFloat = min(380, max(140, CGFloat(model.transcript.count) / 2.2 + 80))
            let base = lastShownField ?? field
            let r = CGRect(x: base.midX - w / 2, y: max(base.maxY, lastDockFrame.maxY) + 10, width: w, height: h)
            if resultPanel.frame != r { resultPanel.setFrame(r, display: true) }
            if !resultPanel.isVisible { resultPanel.orderFrontRegardless() }
        } else if resultPanel.isVisible {
            resultPanel.orderOut(nil)
        }
    }

    /// Appends Dock frame changes (with timestamps) to dock-anim.txt for debugging the show/hide animation.
    private var traceLines = 0
    private func traceDock(_ r: CGRect, quick: Bool) {
        guard AppSettings.debugLogging, traceLines < 2000 else { return }
        traceLines += 1
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/aibar/dock-anim.txt")
        let line = String(format: "%.3f x=%.1f y=%.1f w=%.1f h=%.1f%@\n",
                          Date().timeIntervalSince1970, r.minX, r.minY, r.width, r.height, quick ? " quick" : "")
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    // MARK: Focus

    /// Hides the chat panel unless the user must answer an approval in it.
    private func tuckPanel() {
        guard model.showsResult, model.blocked.isEmpty else { return }
        model.hidePanel()
    }

    @objc func focusField() {
        // Explicit user action (hotkey, menu, reopen, URL): the only way the field may become key.
        fieldPanel.keyAllowed = true
        NSApp.activate(ignoringOtherApps: true)
        if model.showsResult { model.showPanel() }
        fieldPanel.makeKeyAndOrderFront(nil)
        NotificationCenter.default.post(name: .aibarFocusField, object: nil)
        fieldFocused = true
        summoned = true
        relayout(force: true)
    }

    private func registerHotKey() {
        // ⌃⌥Space
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, ctx in
            let me = Unmanaged<AppDelegate>.fromOpaque(ctx!).takeUnretainedValue()
            DispatchQueue.main.async { me.focusField() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
        applyHotKey()
        AppSettings.onHotKeyChange = { [weak self] in self?.applyHotKey() }
    }

    /// (Re-)registers the global shortcut from Settings.
    private func applyHotKey() {
        if let old = hotKey { UnregisterEventHotKey(old); hotKey = nil }
        RegisterEventHotKey(AppSettings.hotKeyCode, AppSettings.hotKeyModifiers,
                            EventHotKeyID(signature: OSType(0x6169_6272), id: 1),
                            GetApplicationEventTarget(), 0, &hotKey)
    }

    func showResult() { relayout(force: true) }

    /// Every quit (menu, ⌘Q, `pkill`, `./build.sh run`) takes the spacers out, so a Dock hole only ever
    /// means aibar is running. Exceptions keep them: ⌥-Quit, an update relaunch, and logout/restart/
    /// shutdown while launch at login is on (aibar comes straight back).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // The quit Apple event (and its reason) is only current here, not in applicationWillTerminate.
        if systemQuitWithRelaunch() { DockSpacer.keepOnQuit = true }
        return .terminateNow
    }

    func applicationWillTerminate(_ note: Notification) {
        guard DockSpacer.installedCount > 0, !DockSpacer.keepOnQuit else { return }
        DockSpacer.remove(keepWanted: true)
    }

    /// `pkill`/`kill` send SIGTERM, which would end the process without applicationWillTerminate.
    /// Route it through a normal quit so the spacers come out.
    /// Moving the Dock to the side takes the spaces out (they'd leave a hole between the icons);
    /// moving it back to the bottom puts them back. Waits a few seconds so a setting being
    /// flipped back and forth doesn't restart the Dock repeatedly.
    private var orientationChangedAt: Date?
    private func reconcileDockOrientation() {
        let vertical = DockSpacer.dockIsVertical
        let mismatch = vertical ? DockSpacer.installedCount > 0
                                : DockSpacer.wanted && DockSpacer.installedCount == 0
        guard mismatch else { orientationChangedAt = nil; return }
        let since = orientationChangedAt ?? Date()
        orientationChangedAt = since
        guard Date().timeIntervalSince(since) >= 4 else { return }
        orientationChangedAt = nil
        if vertical { DockSpacer.remove(keepWanted: true) } else { DockSpacer.install(count: AppSettings.spacerCount) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.relayout(force: true) }
    }

    private func quitOnSIGTERM() {
        signal(SIGTERM, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        src.setEventHandler { NSApp.terminate(nil) }
        src.resume()
        sigtermSource = src
    }

    private func systemQuitWithRelaunch() -> Bool {
        guard AppSettings.launchAtLogin,
              let ev = NSAppleEventManager.shared().currentAppleEvent,
              let reason = ev.attributeDescriptor(forKeyword: kAEQuitReason)?.enumCodeValue else { return false }
        return [kAELogOut, kAEReallyLogOut, kAERestart, kAEShowRestartDialog, kAEShutDown, kAEShowShutdownDialog]
            .map { OSType($0) }.contains(reason)
    }

    /// Opening aibar again (Finder, Spotlight, `open`) focuses the field. Without this, SwiftUI
    /// answers the reopen by showing its placeholder Settings scene: an empty window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        focusField()
        return false
    }

    /// SwiftUI opens the `Settings { EmptyView() }` scene from App.swift at launch, since it is the
    /// app's only scene. (`defaultLaunchBehavior(.suppressed)` needs macOS 15.) Close it.
    private func closePlaceholderSettings() {
        for w in NSApp.windows where w.identifier?.rawValue == "com_apple_SwiftUI_Settings_window" { w.close() }
    }

    /// aibar://ask?agent=codex&q=… — lets Raycast, Alfred, Shortcuts or scripts hand prompts over.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "aibar" {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard let q = items.first(where: { $0.name == "q" })?.value, !q.isEmpty else { focusField(); continue }
            model.ask(q, harness: items.first(where: { $0.name == "agent" })?.value)
            showResult()
        }
    }

    // MARK: Projects & history menu (the field's chip)

    private func popUpProjectMenu() {
        let menu = NSMenu()
        addProjectItems(to: menu)
        menu.addItem(.separator())
        addHistoryItems(to: menu, limit: 8)
        let chipPoint = NSPoint(x: fieldPanel.frame.width - model.tileSize * 2.8, y: fieldPanel.frame.height)
        menu.popUp(positioning: nil, at: chipPoint, in: fieldPanel.contentView)
    }

    private func popUpHarnessMenu() {
        let menu = NSMenu()
        menu.addItem(NSMenuItem.sectionHeader(title: "Agent"))
        for h in Harnesses.all {
            let item = NSMenuItem(title: h.isInstalled ? h.name : "\(h.name) — not installed",
                                  action: h.isInstalled ? #selector(pickHarness(_:)) : nil, keyEquivalent: "")
            item.target = self
            item.representedObject = h.id
            item.state = h.id == model.harnessID ? .on : .off
            let img = h.icon.copy() as! NSImage
            img.size = NSSize(width: 18, height: 18)
            item.image = img
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 4, y: fieldPanel.frame.height), in: fieldPanel.contentView)
    }

    private func addProjectItems(to menu: NSMenu) {
        menu.addItem(NSMenuItem.sectionHeader(title: "\(model.harness.name) projects"))
        let none = NSMenuItem(title: "No project (aibar workspace)", action: #selector(pickProject(_:)), keyEquivalent: "")
        none.target = self
        none.state = model.projectPath == nil ? .on : .off
        menu.addItem(none)
        let recent = Projects.recent(for: model.harnessID)
        // A folder picked by hand or from another agent's conversation isn't in this agent's history
        // yet: show it, but marked, so the list stays the agent's own.
        if let cur = model.projectPath, !recent.contains(where: { $0.path == cur }) {
            let item = NSMenuItem(title: (cur as NSString).lastPathComponent, action: #selector(pickProject(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = cur
            item.state = .on
            item.toolTip = cur
            item.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            if #available(macOS 14.4, *) { item.subtitle = "Not used with \(model.harness.name) yet" }
            menu.addItem(item)
            menu.addItem(.separator())
        }
        for p in recent {
            let item = NSMenuItem(title: p.name, action: #selector(pickProject(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = p.path
            item.state = p.path == model.projectPath ? .on : .off
            item.toolTip = p.path + (p.sources.isEmpty ? "" : "  ·  " + p.sources.sorted().joined(separator: ", "))
            item.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            menu.addItem(item)
        }
        menu.addItem(withTitle: "Choose Folder…", action: #selector(chooseFolder), keyEquivalent: "").target = self
    }

    private func addHistoryItems(to menu: NSMenu, limit: Int) {
        menu.addItem(NSMenuItem.sectionHeader(title: "Recent conversations"))
        let all = Projects.recentConversations(for: model.harnessID, limit: limit)
        if all.isEmpty {
            let empty = NSMenuItem(title: "None yet", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        }
        let df = RelativeDateTimeFormatter(); df.unitsStyle = .short
        for c in all {
            let project = c.projectPath.map { ($0 as NSString).lastPathComponent } ?? "workspace"
            let item = NSMenuItem(title: c.title, action: #selector(resumeConversation(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = c
            item.toolTip = "\(Harnesses.byID(c.harnessID).name) · \(project) · \(df.localizedString(for: c.updated, relativeTo: Date()))"
            // Option-click alternate: hand off to Terminal.
            let alt = NSMenuItem(title: "Open in \(History.handoffName(c)): \(c.title)", action: #selector(openConversationInHarness(_:)), keyEquivalent: "")
            alt.target = self
            alt.representedObject = c
            alt.isAlternate = true
            alt.keyEquivalentModifierMask = .option
            menu.addItem(item)
            menu.addItem(alt)
        }
        if let first = all.first {
            let hint = NSMenuItem(title: "Hold ⌥ to open in \(History.handoffName(first))", action: nil, keyEquivalent: "")
            hint.isEnabled = false
            menu.addItem(hint)
        }
    }

    @objc func pickProject(_ sender: NSMenuItem) {
        model.projectPath = sender.representedObject as? String
    }

    @objc func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Use Folder"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url { model.projectPath = url.path }
    }

    private func conversation(_ sender: NSMenuItem) -> Conversation? {
        sender.representedObject as? Conversation
    }

    @objc func resumeConversation(_ sender: NSMenuItem) {
        guard let c = conversation(sender) else { return }
        model.resume(c)
        focusField()
    }

    @objc func openConversationInHarness(_ sender: NSMenuItem) {
        if let c = conversation(sender) { History.openInHarness(c) }
    }

    // MARK: Menu

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        // Full access shows here for as long as it is on: an orange shield instead of the sparkle.
        fullAccessSink = model.$fullAccess.receive(on: DispatchQueue.main).sink { [weak self] on in self?.updateStatusIcon(fullAccess: on) }
        updateStatusIcon(fullAccess: model.fullAccess)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    private func updateStatusIcon(fullAccess on: Bool) {
        guard let button = statusItem?.button else { return }
        if on {
            let cfg = NSImage.SymbolConfiguration(paletteColors: [.white, .systemOrange])
            let img = NSImage(systemSymbolName: "exclamationmark.shield.fill", accessibilityDescription: "aibar: full access is on")?
                .withSymbolConfiguration(cfg)
            img?.isTemplate = false
            button.image = img
            button.toolTip = "aibar: full access is on. Agents run without permission checks."
        } else {
            let img = NSImage(systemSymbolName: "sparkle", accessibilityDescription: "aibar")
            img?.isTemplate = true
            button.image = img
            button.toolTip = nil
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle: "Ask…  \(AppSettings.hotKeyDisplay)", action: #selector(focusField), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Harness", action: nil, keyEquivalent: ""))
        for h in Harnesses.all {
            let item = NSMenuItem(title: h.isInstalled ? h.name : "\(h.name) (not installed)",
                                  action: h.isInstalled ? #selector(pickHarness(_:)) : nil, keyEquivalent: "")
            item.target = self
            item.representedObject = h.id
            item.state = h.id == model.harnessID ? .on : .off
            item.indentationLevel = 1
            menu.addItem(item)
        }
        menu.addItem(.separator())
        addProjectItems(to: menu)
        menu.addItem(.separator())
        let history = NSMenuItem(title: "Recent conversations", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        addHistoryItems(to: sub, limit: 20)
        history.submenu = sub
        menu.addItem(history)
        menu.addItem(.separator())
        let fa = NSMenuItem(title: model.fullAccess ? "Full access is ON: turn off" : "Full access (no permission checks)", action: #selector(toggleFullAccess), keyEquivalent: "")
        fa.target = self
        fa.state = model.fullAccess ? .on : .off
        menu.addItem(fa)
        menu.addItem(.separator())
        if !DockLocator.isTrusted {
            menu.addItem(withTitle: "Grant Accessibility access…", action: #selector(grantAX), keyEquivalent: "").target = self
        }
        if DockSpacer.installedCount > 0 {
            menu.addItem(withTitle: "Remove space from Dock", action: #selector(removeSpace), keyEquivalent: "").target = self
        } else {
            menu.addItem(withTitle: "Make room in Dock", action: #selector(makeSpace), keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Setup…", action: #selector(showSetup), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Check for Updates…", action: Updater.shared.isAvailable ? #selector(checkForUpdates) : nil, keyEquivalent: "").target = self
        menu.addItem(withTitle: "Copy Diagnostics", action: #selector(copyDiagnostics), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Uninstall aibar…", action: #selector(uninstall), keyEquivalent: "").target = self
        // Quit takes the space out so the Dock never shows an empty hole; launch puts it back.
        // ⌥ keeps it (saves a Dock restart when relaunching right away).
        menu.addItem(withTitle: "Quit aibar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        if DockSpacer.installedCount > 0 {
            let alt = NSMenuItem(title: "Quit and Keep Space", action: #selector(quitKeepingSpace), keyEquivalent: "q")
            alt.keyEquivalentModifierMask = [.command, .option]
            alt.isAlternate = true
            alt.target = self
            menu.addItem(alt)
        }
    }

    @objc func pickHarness(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { model.harnessID = id }
    }

    @objc func toggleFullAccess() {
        if !model.fullAccess {
            let a = NSAlert()
            a.alertStyle = .warning
            a.messageText = "Turn on full access?"
            a.informativeText = """
            What changes: the agent no longer asks before it runs shell commands or edits and deletes files, and sandboxing is off. It works from your home folder instead of aibar's own workspace, and it can reach everything your user account can.

            It applies to all agents (Claude Code, Codex, Gemini CLI) and stays on until you turn it off here, also after restarting aibar. While it is on, the menu bar icon shows an orange shield.

            Otherwise: agents can read and edit files in the chosen folder, and anything else, such as shell commands, is blocked. aibar then shows what was blocked and you can allow it once, or always for that folder.

            Text the agent reads from web pages or files could steer it into doing harm. Turn this on only for work you trust.
            """
            a.addButton(withTitle: "Turn On")
            a.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        model.fullAccess.toggle()
    }

    @objc func grantAX() {
        DockLocator.requestTrust()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    @objc func showSettings() { SettingsWindow.show() }
    @objc func checkForUpdates() { Updater.shared.checkForUpdates() }
    @objc func copyDiagnostics() { Diagnostics.copy(selectedAgent: model.harnessID) }

    /// Restores the Dock, turns off launch at login and moves the app to the Trash.
    /// History and settings stay unless the user ticks the box.
    @objc func uninstall() {
        let a = NSAlert()
        a.messageText = "Uninstall aibar?"
        a.informativeText = "This removes aibar's blank spaces from your Dock (the Dock restarts), turns off launch at login and moves aibar to the Trash."
        a.showsSuppressionButton = true
        a.suppressionButton?.title = "Also delete conversation history and settings"
        a.addButton(withTitle: "Uninstall")
        a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        if DockSpacer.installedCount > 0 { DockSpacer.remove() }
        AppSettings.launchAtLogin = false
        if a.suppressionButton?.state == .on {
            let support = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/aibar")
            NSWorkspace.shared.recycle([support]) { _, _ in }
            if let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
        }
        NSWorkspace.shared.recycle([Bundle.main.bundleURL]) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    private var onboardingActions: OnboardingActions {
        OnboardingActions(makeRoomInDock: { [weak self] in self?.makeSpace() },
                          chooseHarness: { [weak self] id in self?.model.harnessID = id })
    }

    @objc func showSetup() { Onboarding.show(onboardingActions) }

    @objc func makeSpace() {
        // Regular spacer tiles are one icon wide; the design's field is ~7.7 icons wide.
        DockSpacer.install(count: AppSettings.spacerCount)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.relayout(force: true) }
    }

    @objc func quitKeepingSpace() {
        DockSpacer.keepOnQuit = true
        NSApp.terminate(nil)
    }

    @objc func removeSpace() {
        DockSpacer.remove()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.relayout(force: true) }
    }
}

