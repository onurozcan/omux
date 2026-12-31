import SwiftUI
import OmuxCore

/// Gemini's ACP stream reports a delegation as one tool call. Keep the status
/// here and read its output from the transcript only when the user opens it.
struct GeminiDelegate: Identifiable, Equatable {
    enum State: String { case running = "Running", waiting = "Waiting", completed = "Completed", failed = "Failed", stopped = "Stopped" }
    let id: String
    let name: String
    var state: State
    var finished: Bool { state != .running && state != .waiting }

    static func name(in call: [String: Any]) -> String? {
        guard let id = call["toolCallId"] as? String, !id.isEmpty else { return nil }
        let title = call["title"] as? String ?? ""
        let raw = call["rawInput"] as? [String: Any]
        let explicit = call["kind"] as? String == "agent" || id.hasPrefix("invoke_agent-")
        // The CLI maps its Agent tool to "think". Ordinary thinking is not a child.
        let prefix = "Delegating to agent '"
        if title.hasPrefix(prefix), title.hasSuffix("'"), call["kind"] as? String == "think" || explicit {
            let name = title.dropFirst(prefix.count).dropLast()
            if !name.isEmpty { return String(name.prefix(120)) }
        }
        guard explicit else { return nil }
        return String((raw?["agent_name"] as? String ?? (title.isEmpty ? "Gemini agent" : title)).prefix(120))
    }

    static func apply(_ call: [String: Any], to list: inout [Self]) {
        guard let id = call["toolCallId"] as? String, !id.isEmpty else { return }
        let index: Int
        if let i = list.lastIndex(where: { $0.id == id }) { index = i }
        else {
            guard let name = name(in: call) else { return }
            index = list.count
            list.append(Self(id: id, name: name, state: .running))
        }
        guard !list[index].finished else { return }
        switch call["status"] as? String {
        case "completed": list[index].state = .completed
        case "failed": list[index].state = .failed
        case "cancelled": list[index].state = .stopped
        case "in_progress": list[index].state = .running
        default: break
        }
    }
}

enum BackgroundAgent: Identifiable, Equatable {
    case claude(SubAgent), codex(CodexAgent), gemini(GeminiDelegate)
    var id: String {
        switch self { case .claude(let a): a.id; case .codex(let a): a.id; case .gemini(let a): a.id }
    }
    var name: String {
        switch self { case .claude(let a): a.description; case .codex(let a): a.name; case .gemini(let a): a.name }
    }
    var label: String {
        switch self { case .claude(let a): a.shortActivity; case .codex(let a): a.label; case .gemini(let a): a.state.rawValue }
    }
    var blocked: Bool {
        switch self { case .claude(let a): a.blocked; case .codex(let a): a.state == "waiting"; case .gemini(let a): a.state == .waiting }
    }
    var finished: Bool {
        switch self { case .claude(let a): a.finished; case .codex(let a): a.finished; case .gemini(let a): a.finished }
    }
    var failed: Bool {
        switch self { case .claude: false; case .codex(let a): a.state == "errored"; case .gemini(let a): a.state == .failed }
    }
    var elapsed: String { if case .claude(let a) = self { return a.elapsedText }; return "" }
    /// The workflow of Claude Code's that it works for.
    var run: SubAgent.Run? { if case .claude(let a) = self { return a.run }; return nil }
    /// The tooltip: all of what a row may cut short.
    var about: String {
        if case .claude(let a) = self { return "\(a.description)\n\(a.type) · \(a.activity ?? "starting")" }
        return name + " · " + label
    }
    /// Steps to the right for one that another agent started.
    var indent: Int { if case .claude(let a) = self { return min(a.depth, 3) - 1 }; return 0 }
}

/// Subscribe to child lists only. Token, quota and model updates shouldn't
/// invalidate all the sidebar rows. A provider switch hides the old children.
@MainActor
final class BackgroundAgents: ObservableObject {
    static let shared = BackgroundAgents()
    @Published private var claude: [UUID: [SubAgent]] = [:]
    @Published private var codex: [UUID: [CodexAgent]] = [:]
    @Published private(set) var gemini: [UUID: [GeminiDelegate]] = [:]

    private init() {
        AgentMonitor.shared.$agents.assign(to: &$claude)
        CodexManager.shared.$agents.assign(to: &$codex)
    }

    func list(_ tab: UUID, _ provider: SessionProvider) -> [BackgroundAgent] {
        switch provider {
        case .claude: (claude[tab] ?? []).map(BackgroundAgent.claude)
        case .codex: (codex[tab] ?? []).map(BackgroundAgent.codex)
        case .gemini: (gemini[tab] ?? []).map(BackgroundAgent.gemini)
        default: []
        }
    }

    func forSession(_ id: UUID, in store: Store) -> [BackgroundAgent] {
        guard let tab = store.tab(id) else { return [] }
        return list(id, store.transcriptProvider(of: tab))
    }

    func updateGemini(_ tab: UUID, calls: [[String: Any]] = [], waiting: Set<String> = [], ended: Bool = false, replay: Bool = false) {
        var agents = replay ? [] : gemini[tab] ?? []
        for call in calls { GeminiDelegate.apply(call, to: &agents) }
        for i in agents.indices where !agents[i].finished {
            agents[i].state = ended || replay ? .stopped : (waiting.contains(agents[i].id) ? .waiting : .running)
        }
        if agents != (gemini[tab] ?? []) { gemini[tab] = agents.isEmpty ? nil : agents }
    }

    func forgetGemini(_ tab: UUID) {
        if gemini[tab] != nil { gemini[tab] = nil }
    }
}

struct GeminiAgentDetail: View {
    @EnvironmentObject private var store: Store
    @ObservedObject var model: SessionTranscript
    @ObservedObject private var agents = BackgroundAgents.shared
    let id: String
    var body: some View {
        let agent = agents.gemini[model.tabID]?.first { $0.id == id }
        let row = model.blocks.reversed().lazy.flatMap(\.tools).first { $0.id == id }
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(agent?.name ?? "Gemini agent").font(.system(size: 11, weight: .semibold)).lineLimit(1)
                Text(agent?.state.rawValue ?? "Stopped").font(.caption2).lineLimit(1)
                Spacer()
                Button { store.openGeminiAgent = nil } label: { Image(systemName: "xmark") }
                    .named("Back to the agents")
            }
            .panelHeader()
            ScrollView {
                Text(row?.output ?? row?.result ?? (agent?.finished == false
                     ? "Waiting for Gemini to return the result…" : "Gemini returned no separate result."))
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
        }
    }
}
