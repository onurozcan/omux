import SwiftUI

// Once a session or a project is opened in a new tab, a strip over the main area lists the tabs:
// first the main view, which shows whatever the sidebar picks, then each tab with its panes.
// Without tabs there is no strip. Not to be confused with `SessionTabs`, a project's sessions
// drawn in the header while the session list is closed.

struct CanvasTabStrip: View {
    @EnvironmentObject var store: Store

    var body: some View {
        let tabs = store.tabCanvases
        if !tabs.isEmpty {
            let active = store.activeCanvasID
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    if let main = store.mainSessionID {
                        CanvasTabItem(title: mainTitle(main), sessions: [main], icon: "sidebar.leading", active: active == nil,
                                      help: "The main view: what you pick in the sidebar", close: nil) { store.selectCanvas(nil) }
                    }
                    ForEach(tabs) { canvas in
                        CanvasTabItem(title: store.title(of: canvas), sessions: canvas.layout.ids,
                                      icon: canvas.layout.ids.count > 1 ? "square.grid.2x2" : nil, active: active == canvas.id,
                                      help: help(for: canvas), close: { store.closeCanvas(canvas.id) }) { store.selectCanvas(canvas.id) }
                            .contextMenu {
                                Button("Close Tab") { store.closeCanvas(canvas.id) }
                                Button("Close Other Tabs") { store.closeOtherCanvases(than: canvas.id) }
                                    .disabled(tabs.count < 2)
                            }
                    }
                }
                .padding(.horizontal, Glass.gap)
            }
            .frame(height: 26)
            .padding(.bottom, 4)
        }
    }

    /// The main view's name: its panes' when the session is among some, else the session's.
    private func mainTitle(_ id: UUID) -> String {
        if let index = store.canvases.index(containing: id) { return store.title(of: store.canvases[index]) }
        return store.tab(id)?.name ?? "Main"
    }

    private func help(for canvas: PaneCanvas) -> String {
        let names = canvas.layout.ids.compactMap { store.tab($0)?.name }
        return names.count > 1 ? names.joined(separator: ", ") : names.first ?? ""
    }
}

/// One item of the strip: the state of its sessions, its name, and on hover a way to close it.
private struct CanvasTabItem: View {
    @EnvironmentObject var store: Store
    let title: String
    let sessions: [UUID]
    let icon: String?
    let active: Bool
    let help: String
    let close: (() -> Void)?
    let select: () -> Void
    @State private var hovering = false

    var body: some View {
        // The store announces a session starting or stopping work and asking for you, which is
        // all the strip shows; the rest of a session's life redraws only its own views.
        let states = sessions.map { store.runtime[$0] ?? TabRuntime() }
        let waiting = states.contains { $0.statusState == .blocked || $0.needsAttention }
        let working = states.contains { $0.statusState == .working }
        let failed = states.contains { $0.statusState == .error }
        HStack(spacing: 6) {
            if let icon {
                Image(systemName: icon).font(.system(size: 9.5, weight: .medium)).foregroundStyle(.tertiary)
            }
            if waiting || working || failed {
                StatusDot(color: waiting ? Palette.needs : failed ? Palette.error : Palette.working, pulsing: working && !waiting, size: 7)
            }
            Text(title)
                .font(.system(size: 11, weight: active ? .semibold : .medium))
                .foregroundStyle(active || waiting ? .primary : .secondary)
                .lineLimit(1)
                .frame(maxWidth: 200, alignment: .leading)
                .fixedSize()
            if let close {
                Button(action: close) { Image(systemName: "xmark").font(.system(size: 7.5, weight: .bold)) }
                    .buttonStyle(IconButtonStyle(size: 16))
                    .foregroundStyle(.secondary)
                    .opacity(hovering || active ? 1 : 0)
                    .help("Close tab (its sessions keep running)")
            }
        }
        .padding(.leading, 9)
        .padding(.trailing, close == nil ? 9 : 3)
        .frame(height: 22)
        .background(.primary.opacity(active ? 0.13 : hovering ? 0.06 : 0), in: Capsule())
        .contentShape(Capsule())
        .onTapGesture(perform: select)
        .onHover { hovering = $0 }
        .help(help)
    }
}
