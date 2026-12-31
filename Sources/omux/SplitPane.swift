import SwiftUI

struct PaneTree: View {
    @EnvironmentObject var store: Store
    let node: PaneLayout
    let theme: Theme
    var path: [Bool] = []
    /// The pointer is over this level's divider.
    @State private var resizing = false

    var body: some View {
        switch node {
        case .session(let id):
            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            let selected = store.selectedTabID == id
            SplitPane(tabID: id, theme: theme)
                .clipShape(shape)
                .overlay(shape.strokeBorder(selected ? WorkspaceStyle.accent.opacity(0.66) : WorkspaceStyle.stroke, lineWidth: 1).allowsHitTesting(false))
                .padding(4)
                .animation(.easeOut(duration: 0.12), value: selected)
        case .split(let axis, _, let first, let second):
            GeometryReader { geo in
                let total = axis == .horizontal ? geo.size.width : geo.size.height
                let firstSize = node.dividerPosition(total: total)
                let handle = Rectangle().fill(Color.clear).contentShape(Rectangle())
                    .frame(width: axis == .horizontal ? 10 : nil, height: axis == .vertical ? 10 : nil)
                    .onHover { inside in
                        guard inside != resizing else { return }
                        resizing = inside
                        if inside { (axis == .horizontal ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push() } else { NSCursor.pop() }
                    }
                    .onDisappear { if resizing { NSCursor.pop(); resizing = false } }
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("pane-split"))
                        .onChanged { value in
                            let position = axis == .horizontal ? value.location.x : value.location.y
                            store.resizePane(path: path, fraction: position / max(total, 1))
                        })
                ZStack(alignment: .topLeading) {
                    if axis == .horizontal {
                        HStack(spacing: 0) {
                            PaneTree(node: first, theme: theme, path: path + [false]).frame(width: firstSize)
                            PaneTree(node: second, theme: theme, path: path + [true])
                        }
                        handle.frame(maxHeight: .infinity).offset(x: firstSize - 5)
                    } else {
                        VStack(spacing: 0) {
                            PaneTree(node: first, theme: theme, path: path + [false]).frame(height: firstSize)
                            PaneTree(node: second, theme: theme, path: path + [true])
                        }
                        handle.frame(maxWidth: .infinity).offset(y: firstSize - 5)
                    }
                }
                .coordinateSpace(name: "pane-split")
            }
        }
    }
}

/// One session in the layout: a slim header with its controls, then its terminal. A click
/// anywhere selects it; the header can be dragged onto another pane's edge to move it.
struct SplitPane: View {
    @EnvironmentObject var store: Store
    let tabID: UUID
    let theme: Theme
    var body: some View { WithRuntime(tabID) { _ in sessionBody } }

    /// Drawn again whenever this session's live state changes; see `WithRuntime`.
    @ViewBuilder private var sessionBody: some View {
        DropIntoPane(target: tabID) { hooks in
        VStack(spacing: 0) {
            PaneHeader(tabID: tabID)
                .contentShape(Rectangle())
                .onTapGesture { focus() }
                .onDrag { NSItemProvider(object: tabID.uuidString as NSString) }
            if let term = store.terminal(for: tabID) {
                SessionSurface(tabID: tabID, theme: theme, slot: tabID.uuidString, hooks: hooks) {
                    TerminalHost(termView: term, theme: theme, onClick: {
                        if store.selectedTabID != tabID { store.selectedTabID = tabID }
                    }, onDragEdge: hooks.edgeChanged, onDropSession: hooks.dropped)
                    .terminalMargin(theme)
                }
                .onTapGesture { if store.selectedTabID != tabID { store.selectedTabID = tabID } }
            } else {
                Color(nsColor: theme.background)
            }
        }
        }
        .onChange(of: store.selectedTabID) { _, id in
            if id == tabID, !SessionViewMode.showsTranscript(tabID, store: store),
               let term = store.terminal(for: tabID), term.window?.firstResponder !== term {
                term.window?.makeFirstResponder(term)
            }
        }
    }

    private func focus() {
        store.selectedTabID = tabID
        if !SessionViewMode.showsTranscript(tabID, store: store), let term = store.terminal(for: tabID) {
            term.window?.makeFirstResponder(term)
        }
    }
}

/// The number also appears on the composer, even when two panes have the same name.
struct PaneNumber: View {
    let index: Int
    var selected = true

    var body: some View {
        Text(String(index + 1))
            .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
            .foregroundStyle(selected ? WorkspaceStyle.accent : WorkspaceStyle.muted)
            .frame(width: 18, height: 18)
            .background(selected ? WorkspaceStyle.accent.opacity(0.13) : WorkspaceStyle.hover,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .accessibilityLabel("Pane " + String(index + 1))
    }
}

private struct PaneHeader: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var peek = TerminalPeek.shared
    @AppStorage(Prefs.sessionView) private var view = "terminal"
    let tabID: UUID

    private var transcript: Bool { SessionViewMode.showsTranscript(tabID, store: store, setting: view) }

    var body: some View {
        let selected = store.selectedTabID == tabID
        let ids = store.splitIDs
        let name = store.tab(tabID)?.name ?? "Session"
        let state = store.runtime[tabID] ?? TabRuntime()
        let peeking = peek.tabs.contains(tabID)
        GeometryReader { geo in
            let width = geo.size.width
            HStack(spacing: 5) {
                if let index = ids.firstIndex(of: tabID), width >= 130 {
                    PaneNumber(index: index, selected: selected)
                }
                if let color = state.statusColor ?? store.tab(tabID)?.color.color {
                    StatusDot(color: color, pulsing: state.shownState == .working, size: 6)
                }
                Text(name)
                    .lineLimit(1).truncationMode(.tail)
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? WorkspaceStyle.ink : WorkspaceStyle.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help([name, state.statusLine(showFolder: false)].compactMap { $0 }.joined(separator: " · "))
                if state.awaitsPermission, width >= 360, !(selected && transcript && !peeking) {
                    PermissionButtons(tabID: tabID)
                } else if width > 530, transcript, let model = TranscriptModels.shared.existing(tabID) {
                    SessionReadout(tabID: tabID, model: model).fixedSize()
                } else if width >= 410, let line = state.statusLine(showFolder: false) {
                    Text(line).font(.caption2).lineLimit(1).frame(maxWidth: 85, alignment: .trailing)
                }
                HStack(spacing: 1) {
                    if transcript && width >= 256 {
                        action(peeking ? "text.bubble" : "terminal", peeking ? "Show chat" : "Show terminal") { toggleTerminal() }
                    }
                    if width >= 460 {
                        action("rectangle.split.2x1", "New shell to the right") { store.splitWithShell(tabID, axis: .horizontal) }
                            .disabled(ids.count >= PaneLayout.maxPanes)
                        action("rectangle.split.1x2", "New shell below") { store.splitWithShell(tabID, axis: .vertical) }
                            .disabled(ids.count >= PaneLayout.maxPanes)
                    }
                    if width >= 210 {
                        action("arrow.up.left.and.arrow.down.right", "Maximize pane") { store.maximize(tabID) }
                    }
                    Menu {
                        Text(name)
                        if let line = state.statusLine(showFolder: false) { Text(line) }
                        if let model = TranscriptModels.shared.existing(tabID), let used = model.lastContext {
                            Text(TranscriptPanel.tokens(used) + " context tokens")
                        }
                        Divider()
                        if transcript {
                            Button(peeking ? "Show Chat" : "Show Terminal") { toggleTerminal() }
                        }
                        Button("New Shell to the Right", systemImage: "rectangle.split.2x1") { store.splitWithShell(tabID, axis: .horizontal) }
                            .disabled(ids.count >= PaneLayout.maxPanes)
                        Button("New Shell Below", systemImage: "rectangle.split.1x2") { store.splitWithShell(tabID, axis: .vertical) }
                            .disabled(ids.count >= PaneLayout.maxPanes)
                        Button("Maximize Pane") { store.maximize(tabID) }
                        Button("Balance Panes") { store.tidyPanes() }
                        Divider()
                        Button("Remove from Panes", systemImage: "xmark") { store.removeFromSplit(tabID) }
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 23, height: 23).contentShape(Rectangle())
                    }
                    .menuIndicator(.hidden).menuStyle(.button).buttonStyle(.plain)
                    .help("Pane options").accessibilityLabel("Pane options for " + name)
                    if width >= 360 {
                        action("xmark", "Remove from panes and keep the session running") { store.removeFromSplit(tabID) }
                    }
                }
                .font(.system(size: 11, weight: .medium)).fixedSize()
            }
            .padding(.leading, 10).padding(.trailing, 6)
            .frame(width: width, height: geo.size.height)
            .foregroundStyle(WorkspaceStyle.muted)
        }
        .frame(height: 34)
        .clipped()
        .background(selected ? WorkspaceStyle.selected : WorkspaceStyle.well)
        .overlay(alignment: .bottom) { WorkspaceStyle.hairline.frame(height: 1).allowsHitTesting(false) }
    }

    private func action(_ symbol: String, _ title: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) { Image(systemName: symbol) }
            .buttonStyle(IconButtonStyle(size: 23)).help(title).accessibilityLabel(title)
    }

    private func toggleTerminal() {
        store.selectedTabID = tabID
        peek.toggle(tabID, store: store)
    }
}
