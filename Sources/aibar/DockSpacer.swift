import Foundation

/// Inserts / removes the spacer tiles that make room for the field inside the Dock.
/// Every change backs up com.apple.dock first and is reversible from the menu.
enum DockSpacer {
    private static let domain = "com.apple.dock" as CFString
    private static let key = "persistent-apps" as CFString
    private static let countKey = "dockSpacerCount"
    private static let wantedKey = "dockSpacerWanted"
    private static let marker = "aibar"   // stored in tile-data so we can find our tiles again

    static var installedCount: Int {
        get { UserDefaults.standard.integer(forKey: countKey) }
        set { UserDefaults.standard.set(newValue, forKey: countKey) }
    }

    /// Whether the user asked for room in the Dock. Survives quitting, which takes the
    /// spacers out so the Dock has no empty hole while aibar isn't running.
    static var wanted: Bool {
        get { UserDefaults.standard.object(forKey: wantedKey) as? Bool ?? (installedCount > 0) }
        set { UserDefaults.standard.set(newValue, forKey: wantedKey) }
    }

    /// Set just before quitting when the space should stay (⌥-Quit, an update relaunch, logout with
    /// launch at login on): aibar is coming right back, so skip the Dock restart.
    static var keepOnQuit = false

    private static func apps() -> [[String: Any]] {
        CFPreferencesAppSynchronize(domain)
        return (CFPreferencesCopyAppValue(key, domain) as? [[String: Any]]) ?? []
    }

    private static func isOurs(_ tile: [String: Any]) -> Bool {
        guard let t = tile["tile-type"] as? String, t.hasSuffix("spacer-tile") else { return false }
        return (tile["tile-data"] as? [String: Any])?[marker] != nil
    }

    private static func write(_ tiles: [[String: Any]]) {
        backup()
        CFPreferencesSetAppValue(key, tiles as CFArray, domain)
        CFPreferencesAppSynchronize(domain)
        let minimized = MinimizedWindows.capture()
        let oldDock = MinimizedWindows.dockPID
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        p.arguments = ["Dock"]
        try? p.run()
        p.waitUntilExit()
        MinimizedWindows.restore(minimized, oldDockPID: oldDock)
    }

    private static func backup() {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/aibar", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let src = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/com.apple.dock.plist")
        let dst = dir.appendingPathComponent("com.apple.dock.backup.plist")
        if !FileManager.default.fileExists(atPath: dst.path) {   // keep the very first, pristine backup
            try? FileManager.default.copyItem(at: src, to: dst)
        }
    }

    /// Appends `count` spacers at the end of the pinned apps (replacing any previous aibar spacers).
    static func install(count: Int) {
        var tiles = apps().filter { !isOurs($0) }
        for _ in 0..<count {
            tiles.append(["tile-type": "spacer-tile", "tile-data": [marker: 1]])
        }
        write(tiles)
        installedCount = count
        wanted = true
    }

    /// `keepWanted`: quitting, not the user turning the room off; launch puts it back.
    static func remove(keepWanted: Bool = false) {
        wanted = keepWanted
        var tiles = apps()
        if tiles.contains(where: isOurs) {
            tiles.removeAll(where: isOurs)
        } else {
            // Marker was stripped by the Dock: drop up to `installedCount` trailing spacers.
            var n = installedCount
            while n > 0, let last = tiles.last, (last["tile-type"] as? String)?.hasSuffix("spacer-tile") == true {
                tiles.removeLast(); n -= 1
            }
        }
        write(tiles)
        installedCount = 0
    }

    /// Quitting took the spacers out; put them back.
    static func restoreIfWanted() {
        if wanted && installedCount == 0 { install(count: AppSettings.spacerCount) }
    }

    /// The Dock may strip unknown tile-data keys; reconcile with what is actually there.
    static func verify() {
        if installedCount > 0 && !apps().contains(where: isOurs) {
            // Fall back to counting trailing spacers.
            let trailing = apps().reversed().prefix { ($0["tile-type"] as? String)?.hasSuffix("spacer-tile") == true }.count
            installedCount = trailing
        }
    }
}
