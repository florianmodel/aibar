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

    static func isOurs(_ tile: [String: Any]) -> Bool {
        guard let t = tile["tile-type"] as? String, t.hasSuffix("spacer-tile") else { return false }
        return (tile["tile-data"] as? [String: Any])?[marker] != nil
    }

    private static func isSpacer(_ tile: [String: Any]) -> Bool {
        (tile["tile-type"] as? String)?.hasSuffix("spacer-tile") == true
    }

    // Pure tile-list logic (no preferences, no Dock restart); unit-tested.

    /// `tiles` without any aibar spacers, plus `count` new ones at the end.
    static func tilesByInstalling(_ count: Int, into tiles: [[String: Any]]) -> [[String: Any]] {
        var out = tiles.filter { !isOurs($0) }
        for _ in 0..<max(count, 0) {
            out.append(["tile-type": "spacer-tile", "tile-data": [marker: 1]])
        }
        return out
    }

    /// `tiles` without aibar's spacers. If the Dock stripped the marker, drops up to
    /// `installedCount` trailing spacer tiles instead.
    static func tilesByRemoving(from tiles: [[String: Any]], installedCount: Int) -> [[String: Any]] {
        var out = tiles
        if out.contains(where: isOurs) {
            out.removeAll(where: isOurs)
        } else {
            var n = installedCount
            while n > 0, let last = out.last, isSpacer(last) {
                out.removeLast(); n -= 1
            }
        }
        return out
    }

    /// What `installedCount` should be given the tiles actually in the Dock: unchanged while our
    /// marked tiles are there, else the number of trailing spacers (the Dock stripped the marker).
    static func verifiedCount(_ installedCount: Int, tiles: [[String: Any]]) -> Int {
        guard installedCount > 0, !tiles.contains(where: isOurs) else { return installedCount }
        return tiles.reversed().prefix { isSpacer($0) }.count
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
        write(tilesByInstalling(count, into: apps()))
        installedCount = count
        wanted = true
    }

    /// `keepWanted`: quitting, not the user turning the room off; launch puts it back.
    static func remove(keepWanted: Bool = false) {
        wanted = keepWanted
        write(tilesByRemoving(from: apps(), installedCount: installedCount))
        installedCount = 0
    }

    /// Quitting took the spacers out; put them back.
    static func restoreIfWanted() {
        if wanted && installedCount == 0 && !dockIsVertical { install(count: AppSettings.spacerCount) }
    }

    /// A Dock on the left or right has no room for the field (it floats instead), so spacers there
    /// would only leave a hole between the icons.
    static var dockIsVertical: Bool {
        CFPreferencesAppSynchronize(domain)
        let o = CFPreferencesCopyAppValue("orientation" as CFString, domain) as? String
        return o == "left" || o == "right"
    }

    /// The Dock may strip unknown tile-data keys; reconcile with what is actually there.
    static func verify() {
        let tiles = apps()
        let n = verifiedCount(installedCount, tiles: tiles)
        if n != installedCount { installedCount = n }
    }
}
