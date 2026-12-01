import Cocoa
import ApplicationServices

/// Restarting the Dock (needed to apply spacer changes) puts every minimized window back on
/// screen, since the Dock owns them. Capture them first, then minimize them again afterwards.
/// Needs Accessibility; without it this does nothing.
enum MinimizedWindows {
    static func capture() -> [AXUIElement] {
        guard AXIsProcessTrusted() else { return [] }
        var result: [AXUIElement] = []
        for app in NSWorkspace.shared.runningApplications
        where app.activationPolicy == .regular && app.processIdentifier != getpid() {
            let el = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(el, 0.3)   // a hung app must not stall quitting
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, kAXWindowsAttribute as CFString, &ref) == .success,
                  let windows = ref as? [AXUIElement] else { continue }
            for w in windows where isMinimized(w) { result.append(w) }
        }
        return result
    }

    /// Call after the Dock has been killed. Waits for the new Dock, then re-minimizes (max ~4 s).
    static func restore(_ windows: [AXUIElement], oldDockPID: pid_t?) {
        guard !windows.isEmpty else { return }
        let deadline = Date().addingTimeInterval(4)
        while Date() < deadline {
            let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
            if let d = dock, d.processIdentifier != oldDockPID, d.isFinishedLaunching { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))   // let the Dock settle
        var pending = windows
        while !pending.isEmpty && Date() < deadline {
            for w in pending { AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanTrue) }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            pending.removeAll(where: isMinimized)
        }
    }

    static var dockPID: pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier
    }

    private static func isMinimized(_ w: AXUIElement) -> Bool {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(w, kAXMinimizedAttribute as CFString, &v) == .success
            && (v as? Bool) == true
    }
}
