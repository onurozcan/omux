import SwiftUI

enum ThreadOrder {
    static func recent(current: UUID?, recent: [UUID], sessions: [UUID], archived: Set<UUID>) -> [UUID] {
        var available = Set(sessions).subtracting(archived)
        if let current, sessions.contains(current) { available.insert(current) }
        return ([current].compactMap { $0 } + recent + sessions).filter { available.remove($0) != nil }
    }

    /// The next session waiting for the user, round from `current`. nil when no other one waits.
    static func waiting(after current: UUID?, sessions: [UUID], waits: (UUID) -> Bool) -> UUID? {
        let start = current.flatMap(sessions.firstIndex).map { $0 + 1 } ?? 0
        return (sessions[start...] + sessions[..<start]).first { $0 != current && waits($0) }
    }

    /// The place one step on, round the end. With no session on show, as after closing a
    /// project's last one, the first step goes to the first or the last place.
    static func step(_ step: Int, from index: Int?, of count: Int) -> Int {
        guard let index else { return step > 0 ? 0 : count - 1 }
        return (index + step + count) % count
    }
}

extension Store {
    var recentThreads: [UUID] {
        let layout = WorkspaceSettings.shared.layout
        return ThreadOrder.recent(current: selectedTabID, recent: layout.recent, sessions: allTabs.map(\.tab.id), archived: layout.archived)
    }

    /// Whoever asks something comes first, then what has finished or failed and wasn't seen.
    func nextWaitingSession(after id: UUID? = nil) {
        let sessions = allTabs.map(\.tab.id), start = id ?? selectedTabID
        guard let next = ThreadOrder.waiting(after: start, sessions: sessions, waits: { runtime[$0]?.needsDecision == true })
                ?? ThreadOrder.waiting(after: start, sessions: sessions, waits: { runtime[$0]?.needsAttention == true }) else {
            Notices.shared.post("No other session is waiting", detail: "You're caught up.", isError: false)
            return
        }
        selectedTabID = next
    }

    func advanceAfterSending(from id: UUID) {
        guard selectedTabID == id else { return }
        nextWaitingSession(after: id)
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
            origin = store.selectedTabID
            guard order.contains(where: { $0 != origin }) else { cancel(); return true }
        }
        index = ThreadOrder.step(flags.contains(.shift) ? -1 : 1, from: index ?? (origin == nil ? nil : 0), of: order.count)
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
                            .background(i == index ? WorkspaceStyle.accent.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 8))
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
