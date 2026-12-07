import Cocoa
import ApplicationServices

/// Reads the Dock's geometry through the Accessibility API.
/// All rects returned are in Cocoa screen coordinates (origin bottom-left of the primary screen).
final class DockLocator {
    struct Layout {
        var dockFrame: CGRect      // the AXList (icon strip) frame
        var slot: CGRect?          // the gap reserved by aibar's spacer tiles, if found
        var tileSize: CGFloat
        var iconCenterY: CGFloat   // vertical centre of the icons (the list also covers the running dots)
    }

    private var dockApp: AXUIElement?
    private var dockPID: pid_t = 0

    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func requestTrust() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    private func app() -> AXUIElement? {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return nil }
        if dock.processIdentifier != dockPID || dockApp == nil {
            dockPID = dock.processIdentifier
            dockApp = AXUIElementCreateApplication(dockPID)
        }
        return dockApp
    }

    private func attr(_ e: AXUIElement, _ name: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }

    private func axFrame(_ e: AXUIElement) -> CGRect? {
        guard let p = attr(e, kAXPositionAttribute), let s = attr(e, kAXSizeAttribute) else { return nil }
        var pt = CGPoint.zero, sz = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &pt)
        AXValueGetValue(s as! AXValue, .cgSize, &sz)
        return CGRect(origin: pt, size: sz)
    }

    /// AX coordinates are top-left based on the primary screen; convert to Cocoa.
    private func toCocoa(_ r: CGRect) -> CGRect {
        let h = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
    }

    private var lastDump = ""

    /// Writes the Dock's AX layout to ~/Library/Application Support/aibar/dock-layout.txt when it changes.
    private func debugDump(lists: [CGRect], entries: [(subrole: String, frame: CGRect)]) {
        var s = "lists: \(lists)\n"
        for e in entries { s += "\(e.subrole) \(e.frame)\n" }
        guard AppSettings.debugLogging, s != lastDump else { return }
        lastDump = s
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/aibar/dock-layout.txt")
        try? s.write(to: url, atomically: true, encoding: .utf8)
    }

    private var stripList: AXUIElement?   // the icon list the last full layout came from
    private var lastLayout: Layout?
    private var lastAXOrigin: CGPoint?

    /// One AX call instead of dozens: while the Dock slides only its vertical position changes,
    /// so shift the last full layout by that amount. Returns nil when a full layout is needed
    /// (no layout yet, or the strip moved sideways). Unmoved: the last layout as is.
    func quickLayout() -> Layout? {
        guard let list = stripList, var l = lastLayout, let o = lastAXOrigin,
              let p = attr(list, kAXPositionAttribute) else { return nil }
        var pt = CGPoint.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &pt)
        guard pt.x == o.x else { return nil }
        if pt.y == o.y { return l }
        let dy = pt.y - o.y   // AX y points down, Cocoa y up
        l.dockFrame.origin.y -= dy
        l.slot?.origin.y -= dy
        l.iconCenterY -= dy
        lastLayout = l
        lastAXOrigin = pt
        return l
    }

    func layout(spacerCount: Int) -> Layout? {
        guard let app = app(),
              let kids = attr(app, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
        // The Dock may expose one list or several (apps / folders); treat them as one strip.
        // Stack popups, menus and full-screen overlays are lists too: keep only the lowest list
        // (the shortest on a tie) and the lists sharing its row.
        let framed = kids.filter { (attr($0, kAXRoleAttribute) as? String) == kAXListRole }
            .compactMap { l in axFrame(l).map { (list: l, frame: $0) } }
        guard let strip = framed.max(by: { a, b in
            a.frame.maxY != b.frame.maxY ? a.frame.maxY < b.frame.maxY : a.frame.height > b.frame.height
        }) else { return nil }
        let row = framed.filter { abs($0.frame.minY - strip.frame.minY) < 2 && abs($0.frame.height - strip.frame.height) < 2 }
        let lists = row.map(\.list)
        let listFrames = row.map(\.frame)
        stripList = strip.list
        lastAXOrigin = strip.frame.origin
        guard var listFrame = listFrames.first else { return nil }
        for f in listFrames.dropFirst() { listFrame = listFrame.union(f) }
        let rowY = listFrame.minY, rowH = listFrame.height   // vertical position comes from the list only

        var entries: [(subrole: String, frame: CGRect)] = []
        for list in lists {
            for item in (attr(list, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
                guard let f = axFrame(item) else { continue }
                entries.append(((attr(item, kAXSubroleAttribute) as? String) ?? "", f))
            }
        }
        // Include item frames too: some Dock builds report a list frame narrower than its items.
        for e in entries where e.frame.width > 0 { listFrame = listFrame.union(e.frame) }
        listFrame.origin.y = rowY
        listFrame.size.height = rowH
        debugDump(lists: listFrames, entries: entries)
        let firstApp = entries.first(where: { $0.subrole == "AXApplicationDockItem" })?.frame
        let tile = firstApp?.width ?? 50
        // Icons are drawn centred in each item (measured against a screenshot), and items sit
        // slightly lower than the list frame, so centre on the item, not the list.
        let itemTop = min(max((firstApp?.minY ?? rowY) - rowY, 0), tile * 0.5)
        let iconCenterAX = rowY + itemTop + (firstApp?.height ?? rowH) / 2
        let screenH = NSScreen.screens.first?.frame.height ?? 0

        var slot: CGRect?
        if spacerCount > 0 {
            // Case 1: spacers are exposed as items. Find the longest run of spacer items.
            var best: CGRect?, run: CGRect?, runLen = 0, bestLen = 0
            for e in entries {
                if e.subrole.localizedCaseInsensitiveContains("spacer") {
                    run = run.map { $0.union(e.frame) } ?? e.frame
                    runLen += 1
                    if runLen > bestLen { bestLen = runLen; best = run }
                } else { run = nil; runLen = 0 }
            }
            if let b = best, bestLen >= max(2, spacerCount / 2) {
                slot = b
            } else {
                // Case 2: spacers are invisible to AX. Take the widest horizontal gap between neighbours.
                let sorted = entries.map(\.frame).sorted { $0.minX < $1.minX }
                var widest: CGRect?
                for (a, b) in zip(sorted, sorted.dropFirst()) {
                    let gap = b.minX - a.maxX
                    if gap > tile * 2, gap > (widest?.width ?? 0) {
                        widest = CGRect(x: a.maxX, y: listFrame.minY, width: gap, height: listFrame.height)
                    }
                }
                slot = widest
            }
        }

        // Normalise slot vertically to the icon row.
        if var s = slot {
            s.origin.y = listFrame.minY
            s.size.height = listFrame.height
            slot = toCocoa(s)
        }
        let result = Layout(dockFrame: toCocoa(listFrame), slot: slot, tileSize: tile, iconCenterY: screenH - iconCenterAX)
        lastLayout = result
        return result
    }
}
