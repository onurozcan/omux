import SwiftUI

/// The live mode of the receiving agent. Project Control authorizes delegation,
/// while automatic approvals require a separate decision about the specific prompt.
enum CoordinatorMode: String, Codable {
    case manual = "Manual"
    case readOnly = "Read only"
    case plan = "Plan"
    case ask = "Ask first"
    case autoEdit = "Accept edits"
    case auto = "Auto mode"
    case autoReview = "Auto review"
    case full = "Full access"
    case bypass = "Bypass permissions"
    case unknown = "Mode unverified"

    enum Policy { case send, review, hold }

    var policy: Policy {
        switch self {
        case .manual, .readOnly, .plan, .ask: .send
        case .autoEdit, .auto, .autoReview, .full: .review
        case .bypass, .unknown: .hold
        }
    }

    var explanation: String {
        switch self {
        case .bypass: "Turn off permission bypass and requeue the prompt."
        case .unknown: "Check the agent’s permissions and requeue when a supported mode is visible."
        case .full: "This session has full access and can run commands without asking you."
        case .autoEdit: "This session can edit files without asking you."
        case .auto, .autoReview: "This agent can approve actions without asking you."
        default: ""
        }
    }

    static func codex(_ permission: CodexSettings.Permission?) -> Self {
        switch permission {
        case .readOnly: .readOnly
        case .ask: .ask
        case .review: .autoReview
        case .full: .full
        case .custom, nil: .unknown
        }
    }

    static func gemini(_ mode: String?) -> Self {
        switch mode {
        case "default": .manual
        case "plan": .plan
        case "autoEdit", "auto_edit": .autoEdit
        case "yolo": .full
        default: .unknown
        }
    }

    static func claude(_ lines: [String]) -> Self {
        switch ClaudeScreen.reportedPermissionMode(lines) {
        case "default": .manual
        case "plan": .plan
        case "accept edits": .autoEdit
        case "auto": .auto
        case "bypass": .bypass
        default: .unknown
        }
    }

    @MainActor static func current(_ id: UUID, in store: Store) -> Self {
        guard let rt = store.runtime[id], !rt.exited else { return .unknown }
        switch rt.provider {
        case .codex: return codex(CodexManager.shared.settings[id]?.permission)
        case .gemini:
            guard let agent = store.gemini[id], agent.ready, !agent.changing, agent.modeReported else { return .unknown }
            return gemini(agent.mode)
        case .claude: return claude(store.screenLines(id, count: 10))
        default: return .unknown
        }
    }
}

struct CoordinatorSessions: View {
    @EnvironmentObject private var store: Store
    let group: TabGroup
    let owner: UUID
    @State private var expanded = false

    var body: some View {
        let targets = group.tabs.filter {
            $0.id != owner && $0.resolvedProvider(in: group).isAgent && CoordinatorHub.shared.state.access[$0.id] == nil
        }
        if !targets.isEmpty {
            DisclosureGroup("Agent permissions · \(targets.count)", isExpanded: $expanded) {
                if expanded {
                    TimelineView(.periodic(from: .now, by: 3)) { _ in
                        ForEach(targets) { tab in
                            let live = store.runtime[tab.id]?.exited == false
                            let mode = CoordinatorMode.current(tab.id, in: store)
                            HStack {
                                Text(tab.name).lineLimit(1)
                                Spacer(minLength: 5)
                                Text(live ? mode.rawValue : "Stopped")
                                    .foregroundStyle(live && mode.policy != .send ? WorkspaceStyle.amber : WorkspaceStyle.muted)
                            }.help(live ? mode.explanation : "Permissions are checked when this agent starts.")
                        }
                    }
                }
            }.font(.caption).foregroundStyle(WorkspaceStyle.muted)
        }
    }
}
