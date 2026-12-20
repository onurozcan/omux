import SwiftUI

// One compose box for a set of panes. No pane carries a box of its own: the one under them all
// writes to the active pane, and names it.

/// What the shared box needs from a pane's transcript to write to it.
@MainActor
final class PaneCompose: ObservableObject {
    static let shared = PaneCompose()

    struct Route {
        let provider: SessionProvider
        let model: SessionTranscript
        let notice: Binding<String?>
        let send: (String, Bool) -> Void
        let queue: (String, Int) -> Void
    }

    @Published private(set) var routes: [UUID: Route] = [:]

    // Terminal drafts never leave memory.
    var terminalDrafts: [UUID: String] = [:]

    func set(_ route: Route, for id: UUID) { routes[id] = route }
    func remove(_ id: UUID) { routes[id] = nil }
}

/// The box under the panes, addressed to the selected one.
struct PaneComposeBar: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var peek = TerminalPeek.shared
    @ObservedObject private var compose = PaneCompose.shared
    let theme: Theme

    var body: some View {
        if let id = store.selectedTabID, let tab = store.tab(id) {
            if let route = compose.routes[id], !peek.tabs.contains(id) {
                ComposeBox(tabID: id, name: tab.name, provider: route.provider, theme: theme, model: route.model,
                           notice: route.notice, send: route.send, addressed: true, onQueue: route.queue)
                    .id(id)
            } else {
                // A pane showing its terminal: what is typed here goes to it as a line.
                TerminalComposeBar(tabID: id, name: tab.name, theme: theme).id(id)
            }
        }
    }
}

/// Who the shared box writes to: the pane's state and name.
struct RecipientChip: View {
    @EnvironmentObject var store: Store
    let tabID: UUID
    let name: String

    var body: some View {
        let ids = store.splitIDs
        Menu {
            ForEach(Array(ids.enumerated()), id: \.element) { index, id in
                if let tab = store.tab(id) {
                    Button { store.selectedTabID = id } label: {
                        if id == tabID { Label("\(index + 1)  \(tab.name)", systemImage: "checkmark") }
                        else { Text("\(index + 1)  \(tab.name)") }
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                if let index = ids.firstIndex(of: tabID) { PaneNumber(index: index) }
                Text(name).font(.system(size: 11, weight: .medium)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.muted)
            }
            .foregroundStyle(WorkspaceStyle.text)
            .padding(.leading, 3).padding(.trailing, 8).frame(height: 24)
            .background(WorkspaceStyle.raised, in: RoundedRectangle(cornerRadius: 7))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .frame(maxWidth: 230, alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("Send to " + name)
        .help("Sending to " + name + ". Choose another pane.")
    }
}

/// The shared box for a pane that shows a terminal: one line, sent to it as typed.
private struct TerminalComposeBar: View {
    @EnvironmentObject var store: Store
    let tabID: UUID
    let name: String
    let theme: Theme
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        let empty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        HStack(spacing: 8) {
            RecipientChip(tabID: tabID, name: name)
            TextField("Type a command for \(name)…", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 13, design: .monospaced))
                .focused($focused)
                .onSubmit(submit)
            Button(action: submit) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(empty ? Color.secondary : WorkspaceStyle.onAccent)
                    .frame(width: 26, height: 26)
                    .background(empty ? Color.primary.opacity(0.08) : WorkspaceStyle.accent, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(empty)
        }
        .padding(.leading, 9)
        .padding(.trailing, 9)
        .frame(height: 44)
        .onAppear { draft = PaneCompose.shared.terminalDrafts[tabID] ?? "" }
        .onChange(of: draft) { _, value in PaneCompose.shared.terminalDrafts[tabID] = value.isEmpty ? nil : value }
        .background(Persistence.workspaceEnabled ? WorkspaceStyle.paper : Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(focused ? WorkspaceStyle.accent.opacity(0.55) : WorkspaceStyle.stroke))
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 12)
    }

    private func submit() {
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !store.inputDialogOpen(tabID) else { return }
        store.sendKeys(draft + "\r", to: tabID)
        draft = ""
    }
}
