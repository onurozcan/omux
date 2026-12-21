import SwiftUI

/// One handoff at a time, owned by the workspace so visiting another project
/// doesn't lose a pending send. The provider owns the turn once it acknowledges it.
@MainActor @Observable
final class HQDelivery {
    enum Phase: Equatable {
        case starting, checking, unsent(String), uncertain, stopped(SessionProvider)
    }

    private(set) var phase: Phase?
    private(set) var owner: UUID?
    private var task: Task<Void, Never>?
    private var unconfirmed: String?
    var busy: Bool { phase == .starting || phase == .checking }

    func stopped(_ id: UUID, provider: SessionProvider) {
        guard phase == nil, task == nil else { return }
        owner = id
        phase = .stopped(provider)
    }

    func dismiss() {
        guard phase != .checking else { return }
        task?.cancel()
        task = nil
        unconfirmed = nil
        phase = nil
    }

    func restore() {
        guard let owner, let text = unconfirmed else { return }
        PromptShelf.shared.reuse(text, in: owner)
        dismiss()
    }

    enum Readiness: Equatable {
        case wait, send, failed(String)
    }

    static func readiness(_ rt: TabRuntime, launching: Bool, foreground: Bool, prompt: Bool,
                          dialog: Bool, elapsed: TimeInterval) -> Readiness {
        if rt.exited { return .failed("The HQ terminal closed.") }
        if dialog { return .failed("Answer the agent’s question first, then send again.") }
        if rt.statusState == .error && !foreground {
            return .failed(rt.statusDetail ?? "The agent couldn’t start.")
        }
        let ready = rt.provider == .codex ? rt.agentConnected && (rt.tuiReady || prompt) : rt.statusState != nil || prompt
        if foreground && ready { return .send }
        if !foreground && !launching && elapsed >= 3 {
            return .failed("The agent isn’t running in the HQ terminal.")
        }
        if elapsed >= 25 { return .failed("The agent didn’t become ready. Check the terminal and try again.") }
        return .wait
    }

    /// Record a receipt against this echo only. Codex can reorder blocks
    /// during a history refresh, keeping the echo's timestamp but not its ID.
    static func pendingEcho(_ time: Date, in model: SessionTranscript) -> Int? {
        model.blocks.last { $0.pending == .sent && $0.time == time }?.id
    }

    func send(_ text: String, id: UUID, store: Store, model: SessionTranscript, submitted: @escaping () -> Void) {
        guard task == nil else { return }
        guard let hq = store.headquarters, hq.tab.id == id else { return }
        owner = id
        unconfirmed = nil
        // Leave the draft and attachments in place until the paste actually
        // happens. An edit while starting cancels the pending submission.
        let original = ComposeDrafts.text[id] ?? ""
        let files = ComposeDrafts.attachments[id] ?? []
        let context = PromptShelf.shared.items[id] ?? []
        let provider = hq.group.provider
        let started = ContinuousClock.now
        phase = .starting
        store.start(id)
        let intended = store.terminal(ifRunning: id)
        task = Task { @MainActor in
            defer { if !Task.isCancelled { task = nil } }
            while !Task.isCancelled {
                guard store.headquarters?.tab.id == id, let intended, store.terminal(ifRunning: id) === intended,
                      let rt = store.runtime[id], !rt.exited else {
                    phase = .unsent("The HQ terminal closed.")
                    return
                }
                guard original == (ComposeDrafts.text[id] ?? ""), files == (ComposeDrafts.attachments[id] ?? []),
                      context == (PromptShelf.shared.items[id] ?? []) else {
                    phase = .unsent("The draft changed. Send it when you’re ready.")
                    return
                }
                let pid = store.hqAgentPID(id)
                let lines = store.screenLines(id, count: 14)
                let dialog = store.inputDialogOpen(id) || Store.showsChoice(lines)
                let prompt = provider == .codex ? Store.showsComposer(lines) : ClaudeScreen.showsPrompt(lines)
                switch Self.readiness(rt, launching: store.hqLaunching(id), foreground: pid != nil, prompt: prompt,
                                      dialog: dialog, elapsed: Double(started.duration(to: .now).components.seconds)) {
                case .wait:
                    try? await Task.sleep(for: .milliseconds(250))
                    continue
                case .failed(let reason):
                    phase = .unsent(reason)
                    return
                case .send: break
                }
                guard let pid, store.sendText(text, to: id, submit: true) else {
                    phase = .unsent("The HQ terminal changed. Check it before trying again.")
                    return
                }
                submitted()
                // Slash commands open the terminal. Follow-ups to a busy
                // agent use its existing queue, whose wait can be much longer.
                guard !text.hasPrefix("/"), rt.statusState != .working,
                      let echo = model.blocks.last, echo.pending == .sent, let time = echo.time else {
                    phase = nil
                    return
                }
                phase = .checking
                TranscriptModels.shared.show(model)
                defer { TranscriptModels.shared.hide(model) }
                for _ in 0..<40 {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard Self.pendingEcho(time, in: model) != nil else { phase = nil; return }
                    let current = store.runtime[id]
                    guard store.terminal(ifRunning: id) === intended, store.hqAgentPID(id) == pid else { break }
                    if current?.statusState == .working || current?.statusState == .blocked {
                        phase = nil
                        return
                    }
                    if current?.statusState == .error && current?.lastActivity != rt.lastActivity { break }
                }
                if let index = Self.pendingEcho(time, in: model) { model.dismissEcho(index) }
                unconfirmed = text
                phase = .uncertain
                return
            }
        }
    }
}

struct HQDeliveryBar: View {
    @EnvironmentObject private var store: Store
    private var delivery: HQDelivery { store.hqDelivery }
    let id: UUID
    let provider: SessionProvider
    @State private var showProgress = false

    var body: some View {
        VStack(spacing: 0) {
            if delivery.owner == id, let phase = delivery.phase, !delivery.busy || showProgress {
                row(phase)
            }
        }
        // Avoid moving the conversation on normal, fast handoffs.
        .task(id: delivery.busy) {
            showProgress = false
            guard delivery.busy else { return }
            try? await Task.sleep(for: .milliseconds(450))
            if !Task.isCancelled { showProgress = true }
        }
    }

    private func row(_ phase: HQDelivery.Phase) -> some View {
        HStack(spacing: 10) {
            switch phase {
            case .starting:
                ProgressView().controlSize(.small)
                Text("Waiting for \(provider.label) to start…")
                Spacer(minLength: 0)
                Button("Cancel", action: delivery.dismiss)
            case .checking:
                ProgressView().controlSize(.small)
                Text("Waiting for \(provider.label) to confirm…")
                Spacer(minLength: 0)
            case .unsent(let reason):
                warning("Not sent. " + reason)
            case .stopped(let agent):
                warning("The \(agent.label) terminal closed.")
                Button("Reconnect") { store.start(id) }
            case .uncertain:
                warning("Delivery unconfirmed. Check the terminal before resending.")
                Button("Restore draft", action: delivery.restore)
            }
            if store.terminal(ifRunning: id) != nil {
                Button("Terminal") { TerminalPeek.shared.show(id, store: store) }
                    .help("Show the HQ terminal")
            }
            if !delivery.busy {
                Button { delivery.dismiss() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).help("Dismiss").accessibilityLabel("Dismiss")
            }
        }
        .buttonStyle(.bordered).controlSize(.small).font(.system(size: 12))
        .padding(.vertical, 7).padding(.horizontal, 14)
    }

    private func warning(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle")
            .foregroundStyle(WorkspaceStyle.amber).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
