import SwiftUI

/// The multicolour sparkle from the design.
struct SparkleIcon: View {
    var size: CGFloat
    var spinning: Bool
    @State private var angle: Double = 0

    var body: some View {
        Image(systemName: "sparkle")
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(AngularGradient(
                colors: [.orange, .pink, .purple, .blue, .cyan, .yellow, .orange], center: .center))
            .rotationEffect(.degrees(angle))
            .onChange(of: spinning) { _, on in updateSpin(on) }
            .onAppear { updateSpin(spinning) }
    }

    private func updateSpin(_ on: Bool) {
        if on {
            withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false)) { angle = 360 }
        } else {
            withAnimation(.easeOut(duration: 0.2)) { angle = 0 }
        }
    }
}

/// The text field that lives inside the Dock.
struct FieldView: View {
    @ObservedObject var model: BarModel
    @FocusState private var focused: Bool
    @State private var dropTargeted = false
    @State private var pulse: Double = 1
    var onFocusChange: (Bool) -> Void

    private var font: CGFloat { max(11, model.tileSize * 0.38) }

    private var placeholder: String {
        if model.running { return model.status }
        if model.session != nil { return "Follow up…" }
        return "Ask \(model.harness.name)…"
    }

    var body: some View {
        HStack(spacing: font * 0.55) {
            agentButton
            statusChip
            inputArea
            micButton
            projectChip
            accessBadge
        }
        .padding(.horizontal, font * 0.8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { well }
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
        // Drop files or folders onto the field to mention their paths in the request.
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted, perform: handleDrop)
        .overlay { if dropTargeted { Capsule().strokeBorder(Color.accentColor, lineWidth: 2) } }
        .onChange(of: focused) { _, f in onFocusChange(f); if f { model.markSeen() } }
        .onReceive(NotificationCenter.default.publisher(for: .aibarFocusField)) { _ in focused = true }
        .onReceive(NotificationCenter.default.publisher(for: .aibarBlurField)) { _ in focused = false }
    }

    /// The current agent's icon; click to switch agents.
    private var agentButton: some View {
        Button { model.showHarnessMenu?() } label: {
            ZStack {
                Image(nsImage: model.harness.icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: font * 1.6, height: font * 1.6)
                    .opacity(model.running ? 0.55 : 1)
                if model.running { SparkleIcon(size: font * 0.95, spinning: true) }
            }
        }
        .buttonStyle(.plain)
        .help("\(model.harness.name) — click to switch agent")
    }

    /// Running / needs approval / done / failed, at a glance even when the chat panel is closed.
    @ViewBuilder private var statusChip: some View {
        let state = model.agentState
        if state != .idle {
            let (label, color): (String, Color) = switch state {
            case .working: ("Working", .blue)
            case .needsApproval: ("Approve", .orange)
            case .done: ("Done", .green)
            case .failed: ("Failed", .red)
            case .idle: ("", .clear)
            }
            Button { focused = true; model.markSeen() } label: {
                HStack(spacing: font * 0.3) {
                    Circle().fill(color).frame(width: font * 0.45, height: font * 0.45)
                        .opacity(state == .working ? pulse : 1)
                    Text(label)
                }
                .font(.system(size: font * 0.7, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
                .padding(.horizontal, font * 0.45)
                .padding(.vertical, font * 0.15)
                .background(Capsule().fill(color.opacity(0.22)))
                .fixedSize()
            }
            .buttonStyle(.plain)
            .help(state == .needsApproval ? "The agent is waiting for your approval" : label)
            .onAppear { withAnimation(.easeInOut(duration: 0.8).repeatForever()) { pulse = 0.35 } }
        }
    }

    private var inputArea: some View {
        ZStack(alignment: .leading) {
            if model.input.isEmpty {
                Text(placeholder)
                    .foregroundStyle(.white.opacity(model.running ? 0.75 : 0.45))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .allowsHitTesting(false)
            }
            TextField("", text: $model.input)
                .textFieldStyle(.plain)
                .foregroundStyle(.white)
                .focused($focused)
                .onSubmit { model.submit() }
                .onExitCommand { model.dismiss(); if !model.showsResult { focused = false } }
        }
        .font(.system(size: font))
    }

    /// Which folder the agent works in, plus history.
    private var projectChip: some View {
        Button { model.showMenu?() } label: {
            HStack(spacing: 3) {
                Image(systemName: "folder")
                Text(model.projectName).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: font * 0.55, weight: .semibold))
            }
            .font(.system(size: font * 0.72))
            .foregroundStyle(.white.opacity(0.7))
            .padding(.horizontal, font * 0.5)
            .padding(.vertical, font * 0.18)
            .background(Capsule().fill(.white.opacity(0.1)))
            .frame(maxWidth: model.tileSize * 2.6)
        }
        .buttonStyle(.plain)
        .help("Project folder and recent conversations")
    }

    @ViewBuilder private var micButton: some View {
        if focused && model.input.isEmpty && !model.running {
            Button {
                NSApp.sendAction(Selector(("startDictation:")), to: nil, from: nil)
            } label: {
                Image(systemName: "mic").font(.system(size: font * 0.85)).foregroundStyle(.white.opacity(0.7))
            }
            .buttonStyle(.plain)
            .help("Dictate (uses macOS Dictation)")
        }
    }

    @ViewBuilder private var accessBadge: some View {
        if model.fullAccess {
            Image(systemName: "exclamationmark.shield.fill")
                .font(.system(size: font * 0.85))
                .foregroundStyle(.orange)
                .help("Full access is on: the agent runs without permission checks.")
        }
    }

    @ViewBuilder private var well: some View {
        if model.pinned {
            Capsule().fill(.ultraThinMaterial)
                .overlay(Capsule().strokeBorder(.white.opacity(0.18)))
                .environment(\.colorScheme, .dark)
        } else {
            // A recessed well so the field reads as its own control on the Dock's glass.
            Capsule().fill(.black.opacity(focused ? 0.28 : 0.18))
                .overlay(Capsule().strokeBorder(.white.opacity(focused ? 0.35 : 0.16), lineWidth: 1))
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        for p in providers {
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                DispatchQueue.main.async {
                    let path = url.path.contains(" ") ? "\"\(url.path)\"" : url.path
                    let sep = model.input.isEmpty || model.input.hasSuffix(" ") ? "" : " "
                    model.input += sep + path + " "
                    focused = true
                }
            }
        }
        return true
    }
}

/// The conversation panel that grows above the field.
struct ResultView: View {
    @ObservedObject var model: BarModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    Text(model.transcript)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                    Color.clear.frame(height: 1).id("end")
                }
                .onChange(of: model.transcript) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            }
            if !model.running && (!model.blocked.isEmpty || (model.lastRunFailed && model.session != nil)) {
                ApprovalBar(model: model)
            }
            Divider().opacity(0.4)
            HStack(spacing: 8) {
                if model.running {
                    ProgressView().controlSize(.mini)
                    Text(model.status).lineLimit(1).truncationMode(.middle)
                } else {
                    Text("\(model.harness.name) · \(model.projectName)")
                }
                Spacer()
                if !model.running, !model.lastAnswer.isEmpty {
                    Button("Copy answer") { model.copyLastAnswer() }
                        .buttonStyle(.plain)
                        .foregroundStyle(.white.opacity(0.85))
                    Text("·")
                }
                if !model.running, let c = model.conversation, c.session != nil {
                    Button("Open in Terminal") { History.openInTerminal(c) }
                        .buttonStyle(.plain)
                        .foregroundStyle(.white.opacity(0.85))
                    Text("·")
                }
                Text(model.running ? "esc to stop" : "esc to close · ↩ to follow up")
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.12)))
        .environment(\.colorScheme, .dark)
    }
}

/// Shown when the agent was blocked: approve the tools and continue, or retry with full access.
struct ApprovalBar: View {
    @ObservedObject var model: BarModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                Text(model.blocked.isEmpty
                     ? "\(model.harness.name) couldn't finish. It may have needed more access."
                     : "\(model.harness.name) wants to use: \(model.blocked.joined(separator: ", "))")
                    .font(.system(size: 12, weight: .medium))
            }
            HStack(spacing: 8) {
                if !model.blocked.isEmpty {
                    Button("Allow once & continue") { model.allowOnce() }
                        .keyboardShortcut(.defaultAction)
                    Button("Always allow in \(model.projectName)") { model.allowAlways() }
                }
                Button("Retry with full access") { model.retryWithFullAccess() }
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.08))
    }
}

extension Notification.Name {
    static let aibarFocusField = Notification.Name("aibarFocusField")
    static let aibarBlurField = Notification.Name("aibarBlurField")
}
