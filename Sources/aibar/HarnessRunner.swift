import Foundation

/// Runs one harness invocation and streams parsed events back on the main queue.
final class HarnessRunner {
    private var process: Process?
    private var buffer = Data()
    var onEvent: ((HarnessEvent) -> Void)?

    var isRunning: Bool { process?.isRunning == true }

    /// Full access works from the home folder; safe mode is confined to a dedicated workspace
    /// so `acceptEdits` cannot touch the rest of the home folder.
    static func workingDirectory(fullAccess: Bool) -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        if fullAccess { return home }
        let ws = home.appendingPathComponent("Library/Application Support/aibar/workspace", isDirectory: true)
        try? FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
        return ws
    }

    func run(_ harness: Harness, prompt: String, fullAccess: Bool, resume: String?, cwd: URL, allowed: [String] = []) {
        cancel()
        guard let exe = harness.executable else {
            onEvent?(.finished(ok: false, text: "\(harness.name) is not installed (looked for `\(harness.binary)`).", session: nil))
            return
        }
        let p = Process()
        p.executableURL = exe
        p.arguments = harness.arguments(prompt: prompt, fullAccess: fullAccess, resume: resume, allowed: allowed)
        p.currentDirectoryURL = cwd
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = (type(of: harness).searchPath).joined(separator: ":")
        env["TERM"] = "dumb"
        p.environment = env
        p.standardInput = FileHandle.nullDevice

        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        var errText = ""
        var finished = false

        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard let self, !d.isEmpty else { return }
            DispatchQueue.main.async {
                self.buffer.append(d)
                while let nl = self.buffer.firstIndex(of: 0x0A) {
                    let lineData = self.buffer[self.buffer.startIndex..<nl]
                    self.buffer.removeSubrange(self.buffer.startIndex...nl)
                    guard let line = String(data: lineData, encoding: .utf8) else { continue }
                    for e in harness.parse(line: line) {
                        if case .finished = e { finished = true }
                        self.onEvent?(e)
                    }
                }
            }
        }
        err.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if let s = String(data: d, encoding: .utf8) { DispatchQueue.main.async { errText += s } }
        }
        p.terminationHandler = { [weak self] proc in
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async {
                guard let self, self.process === proc else { return }
                self.process = nil
                if !finished {
                    let ok = proc.terminationStatus == 0
                    let msg = ok ? "" : (errText.isEmpty ? "Exited with status \(proc.terminationStatus)." : errText)
                    self.onEvent?(.finished(ok: ok, text: msg, session: nil))
                }
            }
        }
        do {
            try p.run()
            process = p
        } catch {
            onEvent?(.finished(ok: false, text: "Could not start \(harness.name): \(error.localizedDescription)", session: nil))
        }
    }

    func cancel() {
        guard let p = process, p.isRunning else { return }
        process = nil
        p.interrupt()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if p.isRunning { p.terminate() } }
    }
}
