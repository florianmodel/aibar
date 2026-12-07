import AppKit
import Security
import ServiceManagement

/// A plain-text report the user can paste into a GitHub issue. Nothing is sent anywhere:
/// it only goes to the clipboard when the user asks. No prompts, conversation text or folder
/// paths; home-relative paths only, the user name masked.
enum Diagnostics {
    static let issuesURL = URL(string: "https://github.com/florianmodel/aibar/issues/new")!
    private static let lastCrashKey = "diagnostics.lastSeenCrash"
    private static let home = FileManager.default.homeDirectoryForCurrentUser.path

    // MARK: Report

    /// Builds the report off the main thread (agent `--version` calls can take a moment), then hands it back on main.
    static func build(selectedAgent: String, completion: @escaping (String) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let agents = Harnesses.all.map { h -> String in
                guard let exe = h.executable else { return "  \(h.name): not found" }
                let v = version(of: exe).map { " (\($0))" } ?? ""
                return "  \(h.name): \(exe.path)\(v)"
            }
            let pasteable = report(agentLines: agents, selectedAgent: selectedAgent)
            DispatchQueue.main.async { completion(pasteable) }
        }
    }

    static func copy(selectedAgent: String, then done: (() -> Void)? = nil) {
        build(selectedAgent: selectedAgent) { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            done?()
        }
    }

    static func report(agentLines: [String], selectedAgent: String) -> String {
        var out: [String] = []
        let info = Bundle.main.infoDictionary ?? [:]
        let df = ISO8601DateFormatter()
        out.append("aibar diagnostics (\(df.string(from: Date())))")
        out.append("")
        out.append("App")
        out.append("  version: \(info["CFBundleShortVersionString"] ?? "?") (build \(info["CFBundleVersion"] ?? "?"))")
        out.append("  signature: \(signingKind())")
        out.append("  accessibility trusted: \(DockLocator.isTrusted ? "yes" : "no")")
        out.append("  launch at login: \(launchStatus())")
        out.append("")
        out.append("System")
        out.append("  macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)")
        out.append("  chip: \(sysctl("machdep.cpu.brand_string") ?? "?") (\(sysctl("hw.machine") ?? "?"))")
        out.append("")
        out.append("Dock")
        let dock = dockPrefs()
        out.append("  orientation: \(dock["orientation"] as? String ?? "bottom (default)")")
        out.append("  autohide: \(boolText(dock["autohide"]))")
        out.append("  magnification: \(boolText(dock["magnification"]))")
        out.append("  tile size: \(dock["tilesize"].map { "\($0)" } ?? "64 (default)")")
        let tiles = dock["persistent-apps"] as? [[String: Any]] ?? []
        out.append("  persistent apps: \(tiles.count)")
        let spacers = tiles.filter { ($0["tile-type"] as? String)?.hasSuffix("spacer-tile") == true }
        let ours = spacers.filter { ($0["tile-data"] as? [String: Any])?["aibar"] != nil }
        out.append("")
        out.append("Space in the Dock")
        out.append("  installedCount: \(DockSpacer.installedCount)")
        out.append("  wanted: \(DockSpacer.wanted)")
        out.append("  spacer tiles present: \(ours.count) aibar, \(spacers.count) in total")
        out.append("  configured count: \(AppSettings.spacerCount)")
        out.append("")
        out.append("Agents (selected: \(selectedAgent))")
        out.append(contentsOf: agentLines)
        out.append("")
        out.append("Recent aibar crash reports")
        let crashes = crashReports().prefix(5)
        if crashes.isEmpty { out.append("  none") }
        for c in crashes { out.append("  \(c.name)  \(df.string(from: c.date))") }
        out.append("")
        out.append("Debug logs \(AppSettings.debugLogging ? "(on)" : "(off)")")
        let support = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/aibar")
        var anyLog = false
        for name in ["dock-layout.txt", "dock-anim.txt", "dock-events.txt"] {
            guard let text = try? String(contentsOf: support.appendingPathComponent(name), encoding: .utf8), !text.isEmpty else { continue }
            anyLog = true
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false).suffix(50)
            out.append("--- \(name) (last \(lines.count) lines)")
            out.append(contentsOf: lines.map { String($0.prefix(300)) })
        }
        if !anyLog { out.append("  none") }
        return mask(out.joined(separator: "\n"))
    }

    /// Home folder becomes `~`; a bare user name left anywhere becomes `~` too.
    static func mask(_ s: String) -> String {
        var t = s.replacingOccurrences(of: home, with: "~")
        let user = NSUserName()
        if user.count > 2 { t = t.replacingOccurrences(of: user, with: "~") }
        return t
    }

    // MARK: Pieces

    private static func boolText(_ v: Any?) -> String {
        (v as? Bool).map { $0 ? "on" : "off" } ?? (v as? NSNumber).map { $0.boolValue ? "on" : "off" } ?? "off (default)"
    }

    private static func dockPrefs() -> [String: Any] {
        let domain = "com.apple.dock" as CFString
        CFPreferencesAppSynchronize(domain)
        var d: [String: Any] = [:]
        for k in ["orientation", "autohide", "magnification", "tilesize", "persistent-apps"] {
            if let v = CFPreferencesCopyAppValue(k as CFString, domain) { d[k] = v }
        }
        return d
    }

    private static func launchStatus() -> String {
        switch SMAppService.mainApp.status {
        case .enabled: return "enabled"
        case .notRegistered: return "not registered"
        case .requiresApproval: return "requires approval (System Settings > Login Items)"
        case .notFound: return "not found"
        @unknown default: return "unknown"
        }
    }

    private static func sysctl(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        return String(cString: buf)
    }

    /// Developer ID, Apple Development, self-signed or ad-hoc, from the running app's own code signature.
    static func signingKind() -> String {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return "unknown" }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return "unknown" }
        var cfInfo: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &cfInfo) == errSecSuccess,
              let info = cfInfo as? [String: Any] else { return "unsigned" }
        let flags = (info[kSecCodeInfoFlags as String] as? UInt32) ?? 0
        let certs = info[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? []
        if flags & 0x2 != 0 || certs.isEmpty { return "ad-hoc" }   // kSecCodeSignatureAdhoc
        var cn: CFString?
        SecCertificateCopyCommonName(certs[0], &cn)
        let name = (cn as String?) ?? ""
        if name.hasPrefix("Developer ID Application") { return "Developer ID" }
        if name.hasPrefix("Apple Development") || name.hasPrefix("Mac Developer") { return "Apple Development" }
        return "self-signed"
    }

    private static func version(of exe: URL) -> String? {
        let p = Process()
        p.executableURL = exe
        p.arguments = ["--version"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: killer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        killer.cancel()
        guard p.terminationStatus == 0 else { return nil }
        let line = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return line.isEmpty ? nil : String(line.prefix(80))
    }

    // MARK: Crash reports

    static func crashReports() -> [(name: String, date: Date)] {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")
        let files = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files
            .filter { $0.lastPathComponent.lowercased().hasPrefix("aibar") && ["ips", "crash"].contains($0.pathExtension) }
            .compactMap { u -> (String, Date)? in
                guard let d = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return nil }
                return (u.lastPathComponent, d)
            }
            .sorted { $0.1 > $1.1 }
    }

    /// On launch: offer diagnostics once per new crash report. The first ever launch only sets the baseline.
    static func offerAfterCrash(selectedAgent: @escaping () -> String) {
        let d = UserDefaults.standard
        let newest = crashReports().first?.date
        defer { d.set(max(newest ?? .distantPast, d.object(forKey: lastCrashKey) as? Date ?? .distantPast), forKey: lastCrashKey) }
        guard let seen = d.object(forKey: lastCrashKey) as? Date else {
            if newest == nil { d.set(Date(), forKey: lastCrashKey) }   // baseline: only crashes from now on count
            return
        }
        guard let newest, newest > seen else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            let a = NSAlert()
            a.messageText = "aibar quit unexpectedly last time"
            a.informativeText = "If you want to report it, aibar can copy a diagnostics report to the clipboard and open the GitHub issues page. The report has versions, Dock settings and crash file names, no prompts or conversations. Nothing is sent automatically."
            a.addButton(withTitle: "Copy Diagnostics and Open GitHub")
            a.addButton(withTitle: "Dismiss")
            NSApp.activate(ignoringOtherApps: true)
            if a.runModal() == .alertFirstButtonReturn {
                copy(selectedAgent: selectedAgent()) { NSWorkspace.shared.open(issuesURL) }
            }
        }
    }
}
