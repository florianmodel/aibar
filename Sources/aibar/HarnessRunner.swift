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

    /// Seconds without any output (stdout or stderr) before a run is treated as hung. Long silent tool calls
    /// (builds, installs) exist, so this is generous. `AIBAR_STALL_SECONDS` overrides it (testing).
    static var inactivityTimeout: TimeInterval {
        ProcessInfo.processInfo.environment["AIBAR_STALL_SECONDS"].flatMap(TimeInterval.init) ?? 300
    }
    private var watchdog: Timer?

    func run(_ harness: Harness, prompt: String, fullAccess: Bool, resume: String?, cwd: URL, allowed: [String] = []) {
        cancel()
        buffer = Data()
        func fail(_ f: RunFailure) {
            onEvent?(.failure(f))
            onEvent?(.finished(ok: false, text: f.message, session: nil))
        }
        guard let exe = harness.executable else {
            fail(RunFailure(kind: .notInstalled, message: "\(harness.name) isn't installed."))
            return
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: cwd.path, isDirectory: &isDir), isDir.boolValue else {
            fail(RunFailure(kind: .missingFolder, message: "The folder “\(cwd.lastPathComponent)” no longer exists."))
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
        var lastActivity = Date()
        // A failing result from stdout waits for the process to exit, so stderr is complete when we classify it.
        var held: (text: String, session: String?)?

        func emitHeld(exit: Int32?) {
            guard !finished, let h = held else { return }
            finished = true
            let f = harness.classify(text: h.text, stderr: errText, exit: exit)
            onEvent?(.failure(f))
            onEvent?(.finished(ok: false, text: f.message, session: h.session))
        }

        // Main-queue only: feed stdout bytes through the harness parser.
        func ingest(_ d: Data) {
            lastActivity = Date()
            buffer.append(d)
            while let nl = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer[buffer.startIndex..<nl]
                buffer.removeSubrange(buffer.startIndex...nl)
                guard let line = String(data: lineData, encoding: .utf8) else { continue }
                for e in harness.parse(line: line) {
                    if finished || held != nil { continue }
                    if case .finished(let ok, let text, let session) = e {
                        if ok {
                            finished = true
                        } else {
                            held = (text, session)
                            // Normally the process exits right after; don't wait forever if it doesn't.
                            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                                if self?.process === p { emitHeld(exit: nil) }
                            }
                            continue
                        }
                    }
                    onEvent?(e)
                }
            }
        }
        out.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            guard !d.isEmpty else { return }
            DispatchQueue.main.async { ingest(d) }
        }
        err.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if let s = String(data: d, encoding: .utf8), !s.isEmpty {
                DispatchQueue.main.async { lastActivity = Date(); errText += s }
            }
        }
        p.terminationHandler = { [weak self] proc in
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
            // The handlers can lag behind the exit: pick up whatever is still in the pipes.
            let restOut = Self.drain(out.fileHandleForReading), restErr = Self.drain(err.fileHandleForReading)
            DispatchQueue.main.async {
                ingest(restOut)
                errText += String(data: restErr, encoding: .utf8) ?? ""
                guard let self, self.process === proc else { return }
                self.process = nil
                self.watchdog?.invalidate()
                guard !finished else { return }
                if held != nil { emitHeld(exit: proc.terminationStatus); return }
                if proc.terminationStatus == 0 {
                    finished = true
                    self.onEvent?(.finished(ok: true, text: "", session: nil))
                } else {
                    finished = true
                    let f = harness.classify(text: "", stderr: errText, exit: proc.terminationStatus)
                    self.onEvent?(.failure(f))
                    self.onEvent?(.finished(ok: false, text: f.message, session: nil))
                }
            }
        }
        do {
            try p.run()
            process = p
        } catch {
            fail(RunFailure(kind: .error, message: "Couldn't start \(harness.name): \(error.localizedDescription)"))
            return
        }

        // Inactivity watchdog: a hung CLI ends with a clear message instead of spinning forever.
        let limit = Self.inactivityTimeout
        let t = Timer(timeInterval: max(0.5, min(5, limit / 4)), repeats: true) { [weak self] timer in
            guard let self, self.process === p, !finished else { timer.invalidate(); return }
            guard Date().timeIntervalSince(lastActivity) > limit else { return }
            finished = true
            self.process = nil
            timer.invalidate()
            Self.kill(p)
            let mins = limit >= 120 ? "\(Int(limit / 60)) minutes" : "\(Int(limit)) seconds"
            let f = RunFailure(kind: .stalled, message: "\(harness.name) gave no output for \(mins), so aibar stopped it.",
                               detail: errText.split(separator: "\n").suffix(8).joined(separator: "\n"))
            self.onEvent?(.failure(f))
            self.onEvent?(.finished(ok: false, text: f.message, session: nil))
        }
        RunLoop.main.add(t, forMode: .common)
        watchdog = t
    }

    /// Reads what is buffered without blocking (a grandchild may keep the pipe open past the exit).
    private static func drain(_ h: FileHandle) -> Data {
        let fd = h.fileDescriptor
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { break }
            data.append(chunk, count: n)
        }
        return data
    }

    /// Ask nicely, then insist: a hung CLI may ignore SIGINT and even SIGTERM.
    private static func kill(_ p: Process) {
        guard p.isRunning else { return }
        p.interrupt()
        let pid = p.processIdentifier
        func killChildren(_ sig: String) {   // sub-processes (tools, node) would otherwise be orphaned
            let k = Process()
            k.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
            k.arguments = ["-\(sig)", "-P", "\(pid)"]
            try? k.run(); k.waitUntilExit()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if p.isRunning { killChildren("TERM"); p.terminate() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { if p.isRunning { killChildren("KILL"); Darwin.kill(pid, SIGKILL) } }
    }

    func cancel() {
        watchdog?.invalidate()
        guard let p = process, p.isRunning else { return }
        process = nil
        Self.kill(p)
    }
}
