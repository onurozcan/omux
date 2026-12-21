import SwiftUI

enum ThreadOrder {
    static func recent(current: UUID?, recent: [UUID], sessions: [UUID], archived: Set<UUID>) -> [UUID] {
        var available = Set(sessions).subtracting(archived)
        if let current, sessions.contains(current) { available.insert(current) }
        return ([current].compactMap { $0 } + recent + sessions).filter { available.remove($0) != nil }
    }
}

enum InboxTarget: Hashable {
    case task(flow: UUID, step: UUID)
    case session(UUID)

    /// Match the Inbox's task-first order. Keep a resolved item as the cursor
    /// so approving or dismissing it doesn't send navigation back to the top.
    static func next(after current: Self?, flows: [Flow], sessions: [UUID], waiting: (UUID) -> Bool) -> Self? {
        var order = [Self]()
        for flow in flows {
            for step in flow.steps {
                let target = Self.task(flow: flow.id, step: step.id)
                if step.phase.needsDecision || current == target { order.append(target) }
            }
        }
        for id in sessions where current == .session(id) || waiting(id) { order.append(.session(id)) }
        guard let current, let index = order.firstIndex(of: current) else { return order.first }
        return order.count > 1 ? order[(index + 1) % order.count] : nil
    }
}

extension Store {
    var inboxTabs: [(tab: TabItem, group: TabGroup)] {
        guard let hq = headquarters else { return allTabs }
        return allTabs + [(hq.tab, hq.group)]
    }

    var recentThreads: [UUID] {
        let layout = WorkspaceSettings.shared.layout
        return ThreadOrder.recent(current: selectedTabID, recent: layout.recent, sessions: allTabs.map(\.tab.id), archived: layout.archived)
    }

    func openInboxTarget(_ target: InboxTarget) {
        let hub = FlowHub.shared
        switch target {
        case .session(let id):
            guard tab(id) != nil else { return }
            showConversation(id)
            showStats = false
        case let .task(flow, step):
            guard let item = hub.flows.first(where: { $0.id == flow }), item.step(step) != nil else { return }
            guard let group = groups.first(where: { $0.id == item.project }) else {
                hub.selected = flow
                hub.selectedStep = step
                hub.show()
                return
            }
            browse(.board, in: group, flow: flow, step: step)
        }
        if hub.isKeyWindow { AppDelegate.showMainWindow() }
    }

    func nextInboxItem(after origin: InboxTarget? = nil) {
        let home = HomeState.shared, hub = FlowHub.shared
        var current = origin
        if current == nil {
            if viewingHQ, let id = headquarters?.tab.id {
                current = .session(id)
            } else if hub.isKeyWindow, let flow = hub.selected, let step = hub.selectedStep {
                current = .task(flow: flow, step: step)
            } else if home.shown, let step = home.step, let group = workspaceGroup,
                      let flow = hub.flows.first(where: { $0.project == group.id && $0.step(step) != nil }) {
                current = .task(flow: flow.id, step: step)
            } else if !home.shown, !showStats {
                current = selectedTabID.map(InboxTarget.session)
            }
        }
        if let next = InboxTarget.next(after: current, flows: hub.flows, sessions: inboxTabs.map(\.tab.id),
                                        waiting: { runtime[$0]?.needsDecision == true }) {
            openInboxTarget(next)
        } else {
            Notices.shared.post("No other Inbox items", detail: "You're caught up.", isError: false)
        }
    }

    func advanceAfterSending(from id: UUID) {
        guard Persistence.workspaceEnabled, foregroundSessionID == id, !HomeState.shared.shown || viewingHQ else { return }
        nextInboxItem(after: .session(id))
    }
}

/// Freeze the order for one keystroke sequence. Only commit when Control is released,
/// so passing a waiting session in the list never clears its attention badge.
@MainActor
final class ThreadNavigator: ObservableObject {
    static let shared = ThreadNavigator()
    @Published private(set) var index: Int?
    private(set) var order: [UUID] = []
    private var origin: UUID?

    func handle(_ event: NSEvent, store: Store) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.type == .flagsChanged {
            if index != nil && !flags.contains(.control) { finish(store: store) }
            return false
        }
        guard event.type == .keyDown, let window = NSApp.keyWindow,
              window.identifier?.rawValue.hasPrefix("main") == true,
              window.attachedSheet == nil, event.window == nil || window == event.window else { return false }
        if index != nil {
            if event.keyCode == 53 { cancel(); return true }
            if event.keyCode == 36 { finish(store: store); return true }
        }
        guard event.keyCode == 48, flags == [.control] || flags == [.control, .shift] else { return false }
        if index == nil {
            order = store.recentThreads
            guard order.count > 1 else { cancel(); return true }
            origin = store.selectedTabID
        }
        let step = flags.contains(.shift) ? -1 : 1
        index = ((index ?? 0) + step + order.count) % order.count
        return true
    }

    func finish(store: Store) {
        defer { cancel() }
        guard let index, order.indices.contains(index), origin == store.selectedTabID, store.tab(order[index]) != nil else { return }
        store.selectedTabID = order[index]
    }

    func cancel() {
        if index != nil { index = nil }
        order = []
        origin = nil
    }
}

struct ThreadSwitcher: View {
    @ObservedObject private var navigator = ThreadNavigator.shared
    @EnvironmentObject private var store: Store

    var body: some View {
        Group {
            if let index = navigator.index {
                let ids = navigator.order
                let first = max(0, min(ids.count - 6, index - 2))
                VStack(spacing: 3) {
                    HStack {
                        Text("Recent sessions").fontWeight(.semibold)
                        Spacer()
                        Text("\(index + 1) / \(ids.count)").monospacedDigit()
                    }
                    .foregroundStyle(WorkspaceStyle.muted).font(.system(size: 11))
                    .padding(9)
                    ForEach(Array(ids.indices.dropFirst(first).prefix(6)), id: \.self) { i in
                        if let tab = store.tab(ids[i]) {
                            let state = store.runtime[tab.id]
                            HStack(spacing: 10) {
                                StatusDot(color: state?.statusColor ?? WorkspaceStyle.muted.opacity(0.45), pulsing: false, size: 7)
                                Text(tab.name).fontWeight(.medium).lineLimit(1).truncationMode(.tail)
                                Spacer(minLength: 6)
                                Text(store.group(containing: tab.id)?.name ?? "").foregroundStyle(WorkspaceStyle.muted)
                                    .font(.system(size: 11)).lineLimit(1).frame(width: 81, alignment: .trailing)
                                Image(systemName: "return").foregroundStyle(WorkspaceStyle.accent).opacity(i == index ? 1 : 0)
                            }
                            .padding(.horizontal, 10).frame(height: 37)
                            .background(i == index ? WorkspaceStyle.accent.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 7))
                        }
                    }
                    Text("Tab to cycle  ·  Release Control to open  ·  Esc to cancel")
                        .font(.caption).foregroundStyle(WorkspaceStyle.muted).padding(.vertical, 7)
                }
                .foregroundStyle(WorkspaceStyle.ink)
                .padding(9).frame(width: 417).workspacePanel()
                .shadow(color: .black.opacity(0.28), radius: 25, y: 9)
                .accessibilityElement(children: .combine)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in navigator.cancel() }
    }
}
