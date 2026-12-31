import AppKit
import SwiftUI

/// "Close" and "Cancel" on the row of a session that is about to be closed. See `Store.requestClose`.
struct CloseQuestion: View {
    @EnvironmentObject var store: Store
    /// What the buttons close, for VoiceOver and the tooltip.
    let name: String
    let close: () -> Void
    @State private var escape: Any?

    var body: some View {
        HStack(spacing: 2) {
            Button("Close", action: close)
                .buttonStyle(PromptButtonStyle(.danger, .row))
                .help("Close \(name)").accessibilityLabel("Close \(name)")
            Button("Cancel") { store.closingID = nil }
                .buttonStyle(PromptButtonStyle(.ghost, .row))
                .help("Keep it open (Esc)")
        }
        .fixedSize()
        // The terminal keeps the keyboard, and an Escape meant for the question would interrupt its agent.
        .onAppear {
            escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard event.keyCode == 53, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty,
                      event.window?.sheetParent == nil, store.closingID != nil else { return event }
                store.closingID = nil
                return nil
            }
        }
        .onDisappear {
            if let escape { NSEvent.removeMonitor(escape) }
            escape = nil
        }
    }
}

/// Knows which sessions' and projects' rows can be seen, so a question or a name field opens where the user looks.
@MainActor
enum SessionRows {
    private static let views = NSMapTable<NSView, NSUUID>.weakToStrongObjects()

    static func mark(_ view: NSView, _ id: UUID) { views.setObject(id as NSUUID, forKey: view) }

    static func isVisible(_ id: UUID) -> Bool {
        for case let view as NSView in views.keyEnumerator() where views.object(forKey: view) as UUID? == id {
            // Half a row under the list's edge would hide the buttons.
            if let window = view.window, window.isVisible, !view.isHiddenOrHasHiddenAncestor,
               view.visibleRect.width > 100, view.visibleRect.height >= view.bounds.height * 0.8 { return true }
        }
        return false
    }

    /// Laid behind a session's or project's row.
    struct Marker: NSViewRepresentable {
        let id: UUID
        func makeNSView(context: Context) -> NSView { NSView() }
        func updateNSView(_ view: NSView, context: Context) { SessionRows.mark(view, id) }
    }
}

extension Store {
    /// What closing the session would stop, or nil when nothing is going on in it.
    func closeWarning(_ id: UUID) -> String? {
        guard let tab = tab(id), let live = runtime[id] else { return nil }
        // A command of the user's own runs in a shell too.
        let provider = provider(of: tab)
        return Self.closeWarning(live, provider: provider == .custom ? .shell : provider)
    }

    static func closeWarning(_ live: TabRuntime, provider: SessionProvider) -> String? {
        guard !live.exited else { return nil }
        if live.statusState == .working { return provider.isAgent ? "\(provider.label) is still working" : "Still working" }
        if live.statusKind == TabRuntime.background, let command = live.statusDetail { return "“\(command)” is still running" }
        return provider == .shell && live.busy ? "A program is still running" : nil
    }

    /// Asks before closing: on the session's row, or in a dialog when the row can't be seen.
    /// Asked again while the row asks (⌘W twice), it closes.
    func askToClose(_ id: UUID, onRow: Bool) {
        guard let tab = tab(id) else { return }
        // Only where the question can still be seen: the sidebar may have been closed since.
        if closingID == id, onRow {
            // ⌘W held down is one request.
            if NSApp?.currentEvent?.type == .keyDown, NSApp?.currentEvent?.isARepeat == true { return }
            closeTab(id)
            return
        }
        refreshBusy(id)
        closingID = onRow ? id : nil
        if onRow { return }
        let alert = NSAlert()
        alert.messageText = "Close “\(tab.name)”?"
        alert.informativeText = closeWarning(id).map { $0 + ". Closing stops it." } ?? ""
        alert.addButton(withTitle: "Close").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { closeTab(id) }
    }

    /// Whether Restart or Kill in a menu may go ahead. They sit right beside Close, so they ask
    /// too while a turn or a program would be stopped; omux's own restarts don't come this way.
    func confirmsStop(_ id: UUID, _ verb: String, ask: @MainActor (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }) -> Bool {
        guard let tab = tab(id) else { return false }
        let provider = provider(of: tab)
        // On another machine only the connection ends and the session goes on. Not Codex's: its
        // server there stops with the connection.
        if provider != .codex, group(containing: id)?.isRemote == true { return true }
        if !provider.isAgent { refreshBusyNow(id) }
        // A turn that waits for permission is lost as well.
        let inTurn = runtime[id]?.statusState == .blocked && runtime[id]?.workingSince != nil
        let waiting = inTurn ? "\(provider.isAgent ? provider.label : "A program") is waiting for your answer" : nil
        guard let warning = closeWarning(id) ?? waiting else { return true }
        let alert = NSAlert()
        alert.messageText = "\(verb) “\(tab.name)”?"
        alert.informativeText = warning + ". This stops it."
        alert.addButton(withTitle: verb).hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        return ask(alert) == .alertFirstButtonReturn
    }

    /// The answer to "Close idle shells", asked on their stack's row. One in a worktree still asks what to do with it.
    func closeIdleShells(_ tabs: [TabItem]) {
        closingID = nil
        for tab in tabs { if tab.worktree == nil { closeTab(tab.id) } else { requestClose(tab.id) } }
    }
}

extension NSAlert {
    /// `runModal` for code in a task. Called there, or in a block of the main queue, `runModal`
    /// holds that queue up until the answer: no chat moves, no status comes in and no agent gets
    /// a reply, in any session. Asked from the run loop, everything goes on behind the question,
    /// so what the answer is about has to be looked up again.
    @MainActor func answer() async -> NSApplication.ModalResponse {
        await withCheckedContinuation { answer in
            RunLoop.main.perform { MainActor.assumeIsolated { answer.resume(returning: self.runModal()) } }
        }
    }
}
