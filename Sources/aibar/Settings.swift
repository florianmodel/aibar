import Cocoa
import SwiftUI
import Carbon.HIToolbox
import ServiceManagement

enum AppSettings {
    private static let d = UserDefaults.standard

    static var hotKeyCode: UInt32 {
        get { d.object(forKey: "settings.hotKeyCode") == nil ? UInt32(kVK_Space) : UInt32(d.integer(forKey: "settings.hotKeyCode")) }
        set { d.set(Int(newValue), forKey: "settings.hotKeyCode") }
    }

    static var hotKeyModifiers: UInt32 {
        get { d.object(forKey: "settings.hotKeyModifiers") == nil ? UInt32(controlKey | optionKey) : UInt32(d.integer(forKey: "settings.hotKeyModifiers")) }
        set { d.set(Int(newValue), forKey: "settings.hotKeyModifiers") }
    }

    static var hotKeyDisplay: String {
        modifierSymbols(hotKeyModifiers) + keyName(code: hotKeyCode, characters: nil)
    }

    static var spacerCount: Int {
        get { d.object(forKey: "settings.spacerCount") == nil ? 7 : min(12, max(4, d.integer(forKey: "settings.spacerCount"))) }
        set { d.set(min(12, max(4, newValue)), forKey: "settings.spacerCount") }
    }

    static var debugLogging: Bool {
        get { d.bool(forKey: "settings.debugLogging") }
        set { d.set(newValue, forKey: "settings.debugLogging") }
    }

    /// Read agent replies aloud when a run finishes (off by default).
    static var speakReplies: Bool {
        get { d.bool(forKey: "settings.speakReplies") }
        set { d.set(newValue, forKey: "settings.speakReplies"); if !newValue { Speaker.shared.stop() } }
    }

    /// localTTS (Supertonic) voice style, F1–F5 / M1–M5.
    static var ttsVoice: String {
        get { d.string(forKey: "settings.ttsVoice").flatMap { Speaker.voices.contains($0) ? $0 : nil } ?? Speaker.defaultVoice }
        set { d.set(newValue, forKey: "settings.ttsVoice") }
    }

    /// Playback speed sent to localTTS (it accepts 0.7–2.0).
    static var ttsSpeed: Double {
        get { d.object(forKey: "settings.ttsSpeed") == nil ? 1.0 : min(2.0, max(0.7, d.double(forKey: "settings.ttsSpeed"))) }
        set { d.set(newValue, forKey: "settings.ttsSpeed") }
    }

    static var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("aibar: launch at login \(newValue ? "register" : "unregister") failed: \(error)")
            }
        }
    }

    static var onHotKeyChange: (() -> Void)?
    static var onSpacerCountChange: (() -> Void)?

    // MARK: Hotkey formatting

    fileprivate static func modifierSymbols(_ m: UInt32) -> String {
        var s = ""
        if m & UInt32(controlKey) != 0 { s += "⌃" }
        if m & UInt32(optionKey) != 0 { s += "⌥" }
        if m & UInt32(shiftKey) != 0 { s += "⇧" }
        if m & UInt32(cmdKey) != 0 { s += "⌘" }
        return s
    }

    fileprivate static func keyName(code: UInt32, characters: String?) -> String {
        switch Int(code) {
        case kVK_Space: return "Space"
        case kVK_Return, kVK_ANSI_KeypadEnter: return "Return"
        case kVK_Tab: return "Tab"
        case kVK_Delete: return "Delete"
        case kVK_ForwardDelete: return "Fwd Delete"
        case kVK_Escape: return "Esc"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_Home: return "Home"
        case kVK_End: return "End"
        case kVK_PageUp: return "Page Up"
        case kVK_PageDown: return "Page Down"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        default: break
        }
        if let c = characters, !c.isEmpty { return c.uppercased() }
        return keyNameFromLayout(code) ?? "Key \(code)"
    }

    /// Looks up the character a key code produces in the current keyboard layout (used when no event is at hand).
    private static func keyNameFromLayout(_ code: UInt32) -> String? {
        guard let src = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        var dead: UInt32 = 0
        var len = 0
        var chars = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { raw -> OSStatus in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return -1 }
            return UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0,
                                  UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                  &dead, 4, &len, &chars)
        }
        guard status == noErr, len > 0 else { return nil }
        return String(utf16CodeUnits: chars, count: len).uppercased()
    }

    fileprivate static func carbonModifiers(_ f: NSEvent.ModifierFlags) -> UInt32 {
        var m = 0
        if f.contains(.command) { m |= cmdKey }
        if f.contains(.option) { m |= optionKey }
        if f.contains(.control) { m |= controlKey }
        if f.contains(.shift) { m |= shiftKey }
        return UInt32(m)
    }
}

// MARK: - Recorder

private final class HotKeyRecorder: ObservableObject {
    @Published var recording = false
    @Published var display = AppSettings.hotKeyDisplay
    private var monitor: Any?

    func toggle() { recording ? stop() : start() }

    func start() {
        guard monitor == nil else { return }
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == UInt16(kVK_Escape) { self.stop(); return nil }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard !flags.intersection([.control, .option, .command]).isEmpty else { NSSound.beep(); return nil }
            AppSettings.hotKeyCode = UInt32(event.keyCode)
            AppSettings.hotKeyModifiers = AppSettings.carbonModifiers(flags)
            // Display from the event's own characters so non-US layouts read correctly.
            self.display = AppSettings.modifierSymbols(AppSettings.hotKeyModifiers)
                + AppSettings.keyName(code: UInt32(event.keyCode), characters: event.charactersIgnoringModifiers)
            self.stop()
            AppSettings.onHotKeyChange?()
            return nil
        }
    }

    func stop() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        recording = false
    }

    deinit { if let m = monitor { NSEvent.removeMonitor(m) } }
}

// MARK: - View

private struct SettingsView: View {
    @StateObject private var recorder = HotKeyRecorder()
    @State private var spacers = AppSettings.spacerCount
    @State private var launchAtLogin = AppSettings.launchAtLogin
    @State private var debug = AppSettings.debugLogging
    @State private var speak = AppSettings.speakReplies
    @State private var voice = AppSettings.ttsVoice
    @State private var speed = AppSettings.ttsSpeed
    @State private var ttsReady: Bool?
    @State private var autoUpdate = Updater.shared.automaticallyChecksForUpdates

    var body: some View {
        Form {
            Section {
                LabeledContent("Shortcut") {
                    Button(recorder.recording ? "Type shortcut…" : recorder.display) { recorder.toggle() }
                        .frame(minWidth: 110)
                }
            } footer: {
                Text("Press a combination with ⌃, ⌥ or ⌘. Esc cancels.")
            }

            Section {
                Stepper(value: $spacers, in: 4...12) {
                    LabeledContent("Room in Dock", value: "\(spacers) spaces")
                }
                .onChange(of: spacers) { _, new in
                    AppSettings.spacerCount = new
                    AppSettings.onSpacerCountChange?()
                }
            } footer: {
                Text("Blank Dock spaces reserved for the field. Applied when you click Make room in Dock.")
            }

            Section {
                Toggle("Read replies aloud", isOn: $speak)
                    .onChange(of: speak) { _, new in AppSettings.speakReplies = new }
                Picker("Voice", selection: $voice) {
                    ForEach(Speaker.voices, id: \.self) { v in
                        Text("\(v.hasPrefix("F") ? "Female" : "Male") \(v.dropFirst())").tag(v)
                    }
                }
                .disabled(!speak)
                .onChange(of: voice) { _, new in AppSettings.ttsVoice = new }
                LabeledContent("Speed") {
                    Slider(value: $speed, in: 0.7...2.0, step: 0.1)
                        .frame(width: 140)
                    Text(String(format: "%.1f×", speed)).monospacedDigit().frame(width: 34, alignment: .trailing)
                }
                .disabled(!speak)
                .onChange(of: speed) { _, new in AppSettings.ttsSpeed = new }
            } footer: {
                Text("Speaks the agent's final reply with localTTS (Supertonic) on this Mac. Stops when you close the result or send a new prompt. "
                     + (ttsReady == nil ? "" : ttsReady! ? "Voice service: ready." : "Voice service: not running (aibar tries to start it)."))
            }
            .onAppear { Speaker.checkHealth { ttsReady = $0 } }

            Section {
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, new in
                        AppSettings.launchAtLogin = new
                        launchAtLogin = AppSettings.launchAtLogin
                    }
            }

            Section {
                Toggle("Automatically check for updates", isOn: $autoUpdate)
                    .disabled(!Updater.shared.isAvailable)
                    .onChange(of: autoUpdate) { _, new in Updater.shared.automaticallyChecksForUpdates = new }
            }

            Section {
                Toggle("Debug logs", isOn: $debug)
                    .onChange(of: debug) { _, new in AppSettings.debugLogging = new }
            } footer: {
                Text("Writes Dock tracking logs to ~/Library/Application Support/aibar")
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
        .onDisappear { recorder.stop() }
    }
}

// MARK: - Window

enum SettingsWindow {
    private static var window: NSWindow?

    static func show() {
        if window == nil {
            let host = NSHostingController(rootView: SettingsView())
            let w = NSWindow(contentViewController: host)
            w.title = "aibar Settings"
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.isReleasedWhenClosed = false
            w.setContentSize(host.view.fittingSize)
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
