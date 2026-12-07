import AppKit
import AVFoundation
import NaturalLanguage

/// Reads agent replies aloud (Settings → Read replies aloud). None of the agent CLIs has a voice
/// output of its own in headless mode, so aibar sends the final reply to the localTTS service
/// (Supertonic 3, github.com/florianmodel/localTTS) on 127.0.0.1:8456 and plays the WAV it returns.
/// Text is split into sentence-sized chunks; the next chunk is synthesized while one plays.
/// Everything runs on the main thread.
final class Speaker: NSObject, AVAudioPlayerDelegate {
    static let shared = Speaker()

    static let voices = ["F1", "F2", "F3", "F4", "F5", "M1", "M2", "M3", "M4", "M5"]
    static let defaultVoice = "F5"
    private static let service = URL(string: "http://127.0.0.1:8456")!
    private static let launchAgent = "com.localtts.voice-service"
    private static let chunkChars = 240          // what the localTTS extension uses (220) plus a little
    private static let maxChars = 1200           // server limit per request

    private var generation = 0
    private var chunks: [String] = []
    private var audio: [Int: Data] = [:]
    private var requested: Set<Int> = []
    private var playing = -1                     // index of the chunk being played (or awaited)
    private var player: AVAudioPlayer?
    private var language = "na"
    private var triedLaunch = false

    /// Speaks `text` if the setting is on, replacing anything still being spoken.
    func speakReply(_ text: String) {
        guard AppSettings.speakReplies else { return }
        let plain = Self.plainText(text)
        let parts = Self.chunks(plain)
        guard !parts.isEmpty else { return }
        stop()
        chunks = parts
        language = Self.language(of: plain)
        playing = 0
        fetch(0)
    }

    func stop() {
        generation += 1
        chunks = []
        audio = [:]
        requested = []
        playing = -1
        player?.stop()
        player = nil
    }

    // MARK: Playback

    private func play(_ i: Int) {
        guard i == playing else { return }
        guard i < chunks.count else { stop(); return }
        guard let data = audio.removeValue(forKey: i) else { fetch(i); return }   // calls back when ready
        fetch(i + 1)
        let p: AVAudioPlayer
        do { p = try AVAudioPlayer(data: data) } catch {
            if !data.isEmpty { NSLog("aibar: localTTS chunk \(i) unplayable (\(data.count) bytes): \(error)") }
            advance(); return
        }
        p.delegate = self
        player = p
        if !p.play() { NSLog("aibar: localTTS chunk \(i) did not start"); advance() }
    }

    private func advance() {
        player = nil
        playing += 1
        play(playing)
    }

    func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully _: Bool) {
        DispatchQueue.main.async { if p === self.player { self.advance() } }
    }

    // MARK: localTTS service

    private func fetch(_ i: Int) {
        guard i < chunks.count, !requested.contains(i) else { return }
        requested.insert(i)
        let gen = generation
        synthesize(chunks[i]) { [weak self] result in
            guard let self, gen == self.generation else { return }
            switch result {
            case .success(let data):
                self.triedLaunch = false
                self.audio[i] = data
                self.play(i)
            case .failure(let error):
                if (error as? URLError)?.code == .cannotConnectToHost, !self.triedLaunch {
                    self.triedLaunch = true
                    self.startService { [weak self] in
                        guard let self, gen == self.generation else { return }
                        self.requested.remove(i)
                        self.fetch(i)
                    }
                    return
                }
                NSLog("aibar: localTTS chunk \(i) failed: \(error.localizedDescription)")
                self.audio[i] = Data()   // empty → skipped when its turn comes
                self.play(i)
            }
        }
    }

    /// POST /v1/audio/speech returns `audioUrl`; GET it for the WAV.
    private func synthesize(_ text: String, done: @escaping (Result<Data, Error>) -> Void) {
        var req = URLRequest(url: Self.service.appendingPathComponent("v1/audio/speech"), timeoutInterval: 120)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "input": text, "language": language,
            "voice": AppSettings.ttsVoice, "speed": AppSettings.ttsSpeed,
        ])
        func finish(_ r: Result<Data, Error>) { DispatchQueue.main.async { done(r) } }
        URLSession.shared.dataTask(with: req) { data, _, error in
            if let error { return finish(.failure(error)) }
            guard let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let link = json["audioUrl"] as? String, let url = URL(string: link) else {
                let msg = (data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })?["error"] as? String
                return finish(.failure(NSError(domain: "localTTS", code: 1,
                                               userInfo: [NSLocalizedDescriptionKey: msg ?? "Unexpected response"])))
            }
            URLSession.shared.dataTask(with: url) { wav, _, error in
                if let wav, error == nil { finish(.success(wav)) } else { finish(.failure(error ?? URLError(.badServerResponse))) }
            }.resume()
        }.resume()
    }

    /// The service isn't answering: load its LaunchAgent (installed by localTTS's
    /// install-macos-launch-agent.sh) and wait up to 30 s for /health.
    private func startService(then: @escaping () -> Void) {
        let plist = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(Self.launchAgent).plist")
        guard FileManager.default.fileExists(atPath: plist.path) else {
            NSLog("aibar: localTTS service is not running and its LaunchAgent is not installed")
            NSSound.beep()
            return
        }
        let domain = "gui/\(getuid())"
        for args in [["bootstrap", domain, plist.path], ["kickstart", "\(domain)/\(Self.launchAgent)"]] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            p.arguments = args
            try? p.run()
            p.waitUntilExit()
        }
        Self.waitForHealth(tries: 30) { ok in if ok { then() } else { NSSound.beep() } }
    }

    static func checkHealth(_ done: @escaping (Bool) -> Void) {
        let req = URLRequest(url: service.appendingPathComponent("health"), timeoutInterval: 2)
        URLSession.shared.dataTask(with: req) { data, _, _ in
            let ok = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["ok"] as? Bool ?? false
            DispatchQueue.main.async { done(ok) }
        }.resume()
    }

    private static func waitForHealth(tries: Int, done: @escaping (Bool) -> Void) {
        checkHealth { ok in
            if ok || tries <= 1 { return done(ok) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { waitForHealth(tries: tries - 1, done: done) }
        }
    }

    // MARK: Text

    /// Reply language as an ISO code; the service falls back to auto ("na") for ones it lacks.
    /// Short replies ("pong") are often misdetected, so only a confident guess beats English.
    static func language(of text: String) -> String {
        let r = NLLanguageRecognizer()
        r.processString(text)
        guard let (lang, p) = r.languageHypotheses(withMaximum: 1).first, p >= 0.8 else { return "en" }
        return String(lang.rawValue.prefix { $0 != "-" })
    }

    /// Sentences merged up to `chunkChars`; overlong sentences are cut at spaces.
    static func chunks(_ text: String) -> [String] {
        var out: [String] = []
        var current = ""
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            var sentence = text[range].split(whereSeparator: \.isWhitespace).joined(separator: " ")
            while sentence.count > maxChars {
                let head = sentence.prefix(maxChars)
                let cut = head.lastIndex(of: " ") ?? head.endIndex
                out.append(String(sentence[..<cut]))
                sentence = String(sentence[cut...]).trimmingCharacters(in: .whitespaces)
            }
            if !current.isEmpty, current.count + sentence.count + 1 > chunkChars {
                out.append(current)
                current = ""
            }
            current += current.isEmpty ? sentence : " " + sentence
            return true
        }
        if !current.isEmpty { out.append(current) }
        return out.filter { !$0.isEmpty }
    }

    /// Strips Markdown so the voice doesn't read out symbols; code blocks are skipped entirely.
    static func plainText(_ md: String) -> String {
        var s = md.replacingOccurrences(of: "```[\\s\\S]*?```", with: " (code) ", options: .regularExpression)
        let rules: [(String, String)] = [
            ("!?\\[([^\\]]*)\\]\\([^)]*\\)", "$1"),      // links and images → their text
            ("(?m)^\\s{0,3}#{1,6}\\s*", ""),            // headings
            ("(?m)^\\s*>\\s?", ""),                     // quotes
            ("(?m)^\\s*([-*+]|\\d+\\.)\\s+", ""),       // list markers
            ("(?m)^\\s*([-*_]\\s*){3,}$", ""),          // rules
            ("[*_~`]+", ""),                            // emphasis, inline code
            ("\\|", " "),                               // table pipes
        ]
        for (pattern, template) in rules {
            s = s.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

