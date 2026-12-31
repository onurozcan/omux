import SwiftUI

/// A session's agents: under its row in the list the ones at work, in the header a button with
/// their number, in the right panel all of them.
struct SessionAgents: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var manager = BackgroundAgents.shared
    let tabID: UUID
    var compact = false
    var activeOnly = false
    @State private var open = false
    @State private var showAll = false

    private var agents: [BackgroundAgent] {
        let agents = manager.forSession(tabID, in: store)
        let running = agents.filter { !$0.finished }
        return activeOnly ? running : running + agents.reversed().filter(\.finished)
    }

    var body: some View {
        if !agents.isEmpty {
            if compact {
                let count = agents.filter { !$0.finished }.count
                Button { open.toggle() } label: {
                    Label(count == 1 ? "1 agent" : "\(count) agents", systemImage: "person.2")
                }
                .popover(isPresented: $open) { rows.padding(10).frame(width: 320) }
            } else { rows }
        }
    }

    private var rows: some View {
        // Many agents at once would push the other sessions out of the list.
        let rest = activeOnly && !compact ? agents.count - 3 : 0
        return VStack(alignment: .leading, spacing: 3) {
            ForEach(rest > 0 && !showAll ? Array(agents.prefix(3)) : agents) { agent in
                Button {
                    store.openAgentTranscript(agent, in: tabID)
                    open = false
                } label: {
                    HStack(spacing: 5) {
                        StatusDot(color: agent.blocked ? Palette.needs : agent.failed ? Palette.error :
                            agent.finished ? .secondary : Palette.working, pulsing: !agent.finished, size: 6)
                        Text(agent.name).lineLimit(1)
                        Spacer(minLength: 2)
                        Text(agent.label).foregroundStyle(agent.blocked ? Palette.needs : .secondary).lineLimit(1)
                            .layoutPriority(agent.blocked ? 1 : 0)
                    }
                    .padding(.leading, CGFloat(agent.indent) * 10)
                    .background {
                        if agent.id == shownID {
                            RoundedRectangle(cornerRadius: 6).fill(Color.accent.opacity(0.22)).padding(.horizontal, -4).padding(.vertical, -1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(agent.about)
            }
            if rest > 0 {
                Button(showAll ? "Show less" : "+\(rest) more") { showAll.toggle() }
                    .buttonStyle(.plain).foregroundStyle(.secondary).padding(.leading, 11)
            }
        }
        .font(.caption)
    }

    /// The one whose work the right panel shows.
    private var shownID: String? { store.openAgent?.agentID ?? store.openCodexAgent?.agent.id ?? store.openGeminiAgent?.id }
}

struct CodexAgentTranscriptView: View {
    @EnvironmentObject var store: Store
    let ref: CodexAgentRef
    let theme: Theme
    @StateObject private var reader = MarkdownReader()
    @State private var text = ""
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(ref.agent.name).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                Text("Recent activity · up to 100 items").font(.caption2).lineLimit(1)
                Spacer()
                Button { store.openCodexAgent = nil } label: { Image(systemName: "xmark") }
                    .named("Back to the agents")
            }
            .panelHeader()
            if let error {
                Text(error).font(.caption).foregroundStyle(.secondary).padding()
            } else if text.isEmpty {
                Text("Waiting for the agent's transcript…").font(.caption).foregroundStyle(.secondary).padding()
            } else {
                // Files it names are in the folder it works in.
                let folder = URL(fileURLWithPath: store.runtime[ref.tabID]?.cwd ?? store.group(containing: ref.tabID)?.directory ?? NSHomeDirectory())
                MarkdownPage(reader: reader, url: folder.appendingPathComponent(ref.agent.id), text: text, root: folder, wrapCode: true, theme: theme)
                    .padding(.leading, RightPanel.gutter)
                    .onAppear { reader.open = { _, file in Store.shared.preview(file.path) } }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task {
            while !Task.isCancelled {
                do {
                    let result = try await CodexManager.shared.transcript(threadID: ref.agent.id, tabID: ref.tabID)
                    guard !Task.isCancelled else { return }
                    text = result; error = nil
                } catch {
                    guard !Task.isCancelled else { return }
                    self.error = error.localizedDescription
                }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }
}
