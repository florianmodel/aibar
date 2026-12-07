import Cocoa
import ApplicationServices

/// Decides *when* the Dock might be moving so aibar only tracks it frame-by-frame in short bursts.
/// Triggers: mouse entering/leaving the Dock's edge zone, Dock accessibility notifications,
/// Dock preference changes, a Dock restart, and a cheap 2 Hz private-API check as a safety net.
final class DockWatcher {
    var wake: (_ seconds: TimeInterval) -> Void = { _ in }
    /// Dock extent (Cocoa coordinates) from the last full layout, used for the mouse zone.
    var dockFrame: CGRect = .zero

    private var monitors: [Any] = []
    private var observer: AXObserver?
    private var observedPID: pid_t = 0
    private var safetyTimer: Timer?
    private var wasTrusted = AXIsProcessTrusted()
    private var lastPrivateRect: CGRect?
    private var inZone = false
    private var loggedEvents = 0

    func start() {
        let onMouse: (NSEvent) -> Void = { [weak self] _ in self?.mouseMoved() }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: onMouse) {
            monitors.append(m)
        }
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: { e in onMouse(e); return e }) {
            monitors.append(m)
        }

        let dnc = DistributedNotificationCenter.default()
        for name in ["com.apple.dock.prefchanged", "com.apple.dock.autohide"] {
            dnc.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] n in
                self?.log("dnc \(n.name.rawValue)")
                self?.wake(1.0)
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification,
                                                          object: nil, queue: .main) { [weak self] n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.bundleIdentifier == "com.apple.dock" {
                self?.log("Dock relaunched")
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.installAXObserver(); self?.wake(1.5) }
            }
        }

        installAXObserver()

        safetyTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.safetyCheck() }
    }

    // MARK: Triggers

    /// The Dock reveals when the pointer hits its edge and hides after it leaves the Dock,
    /// so wake whenever the pointer is in (or just left) the band the Dock occupies when shown.
    private func mouseMoved() {
        let m = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(m) }) else { return }
        let band = max(dockFrame.height, 40) + 40
        let zone = m.y - screen.frame.minY < band
        if zone || zone != inZone { wake(zone ? 0.8 : 1.2) }
        inZone = zone
    }

    private func safetyCheck() {
        // Accessibility granted or revoked while running: the field must move into (or out of) the
        // Dock now, and the AX observer only installs once trusted. Without this, a fresh grant left
        // the spaces empty until relaunch.
        let trusted = AXIsProcessTrusted()
        if trusted != wasTrusted {
            wasTrusted = trusted
            log("accessibility \(trusted ? "granted" : "revoked")")
            if trusted { installAXObserver() }
            wake(1.5)
        }
        guard let r = PrivateDock.rect else { return }
        if let last = lastPrivateRect, last != r {
            log("private rect \(last) -> \(r)")
            wake(0.8)
        }
        lastPrivateRect = r
    }

    private func installAXObserver() {
        guard AXIsProcessTrusted(),
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return }
        if observer != nil, observedPID == dock.processIdentifier { return }
        if let old = observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(old), .defaultMode)
        }
        observedPID = dock.processIdentifier
        var obs: AXObserver?
        let cb: AXObserverCallback = { _, _, name, ctx in
            let me = Unmanaged<DockWatcher>.fromOpaque(ctx!).takeUnretainedValue()
            me.log("ax \(name)")
            me.wake(0.8)
        }
        guard AXObserverCreate(observedPID, cb, &obs) == .success, let obs else { return }
        let app = AXUIElementCreateApplication(observedPID)
        var targets: [AXUIElement] = [app]
        var kids: AnyObject?
        if AXUIElementCopyAttributeValue(app, kAXChildrenAttribute as CFString, &kids) == .success,
           let list = kids as? [AXUIElement] { targets += list }
        let names = [kAXMovedNotification, kAXResizedNotification, kAXCreatedNotification,
                     kAXUIElementDestroyedNotification, kAXLayoutChangedNotification, kAXTitleChangedNotification]
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        var added: [String] = []
        for t in targets {
            for n in names where AXObserverAddNotification(obs, t, n as CFString, ctx) == .success { added.append(n) }
        }
        log("ax observer installed: \(Set(added).sorted())")
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        observer = obs
    }

    // MARK: Debug log

    /// ~/Library/Application Support/aibar/dock-events.txt — which triggers actually fire.
    func log(_ s: String) {
        guard AppSettings.debugLogging, loggedEvents < 3000 else { return }
        loggedEvents += 1
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/aibar/dock-events.txt")
        let line = String(format: "%.3f ", Date().timeIntervalSince1970) + s + "\n"
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
