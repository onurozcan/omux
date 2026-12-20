import SwiftUI

struct SessionAgents: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var manager = BackgroundAgents.shared
    let tabID: UUID
    var compact = false
    var activeOnly = false
    @State private var open = false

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
        VStack(alignment: .leading, spacing: 3) {
            ForEach(agents) { agent in
                Button {
                    store.openAgentTranscript(agent, in: tabID)
                    open = false
                } label: {
                    HStack(spacing: 5) {
                        StatusDot(color: agent.blocked ? Palette.needs : agent.failed ? Palette.error :
                            agent.finished ? .secondary : Palette.working, pulsing: !agent.finished, size: 6)
                        Text(agent.name).lineLimit(1)
                        Spacer(minLength: 2)
                        Text(agent.label).foregroundStyle(.secondary).fixedSize()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(agent.name + " · " + agent.label)
            }
        }
        .font(.caption)
    }
}

struct CodexAgentTranscriptView: View {
    @EnvironmentObject var store: Store
    let ref: CodexAgentRef
    @State private var text = ""
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(ref.agent.name).lineLimit(1)
                Text("Recent activity · up to 100 items").foregroundStyle(.secondary)
                Spacer()
                Button { store.openCodexAgent = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
            }
            .font(.caption)
            .padding(10)
            Divider()
            if let error {
                Text(error).font(.caption).foregroundStyle(.secondary).padding()
            } else if text.isEmpty {
                Text("Waiting for the agent's transcript…").font(.caption).foregroundStyle(.secondary).padding()
            } else { MarkdownView(text: text) }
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
