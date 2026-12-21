import SwiftUI
import OmuxCore

enum WorkspacePage: String, CaseIterable, Identifiable, Codable {
    case workspace = "Workspace", inbox = "Inbox", agents = "Agents", hq = "HQ"
    case overview = "Overview", board = "Board", canvas = "Canvas", notes = "Notes", workflows = "Workflows"
    case activity = "Activity"
    var id: Self { self }
    // Keep the original raw value for saved workspace layouts.
    var title: String { self == .overview ? "Home" : rawValue }
    static let tools: [Self] = [.workflows, .notes, .activity]
    var global: Bool { self == .workspace || self == .inbox || self == .agents || self == .hq }
    var destination: Self { self == .board || self == .canvas ? .workflows : self }
    var icon: String {
        switch self {
        case .workspace: "square.grid.2x2"
        case .inbox: "tray"
        case .agents: "square.3.layers.3d"
        case .hq: "building.2"
        case .overview: "house"
        case .board: "rectangle.split.3x1"
        case .canvas: "point.3.connected.trianglepath.dotted"
        case .notes: "note.text"
        case .workflows: "arrow.triangle.branch"
        case .activity: "chart.bar"
        }
    }
}

/// The editor and the library share one sidebar destination. Explicit links
/// (e.g. a task in Inbox) can still request a particular view.
struct WorkflowNavigation: Codable, Equatable {
    var selected: [UUID: UUID] = [:]
    private var views: [UUID: WorkspacePage] = [:]

    func view(in project: UUID) -> WorkspacePage { views[project] == .canvas ? .canvas : .board }

    mutating func visit(_ page: WorkspacePage, project: UUID, flow: UUID?) {
        if let flow { selected[project] = flow }
        if page == .board || page == .canvas { views[project] = page }
    }
}

/// Presentation preferences only. Archiving a session never closes the terminal.
struct WorkspaceLayout: Codable, Equatable {
    var pinned: Set<UUID> = []
    var archived: Set<UUID> = []
    var recent: [UUID] = []
    var hidden: [UUID: Set<WorkspacePage>] = [:]
    var collapsed: Set<String> = []
    var order: [UUID] = []

    func visibleTools(in project: UUID) -> [WorkspacePage] {
        WorkspacePage.tools.filter { hidden[project]?.contains($0) != true }
    }

    /// Background output must not displace the session the user last visited.
    func lastSession(in group: TabGroup, selected: UUID?, remembered: UUID?, runtime: [UUID: TabRuntime]) -> UUID? {
        let ids = group.tabs.map(\.id).filter { !archived.contains($0) }
        guard !ids.isEmpty else { return nil }
        if let selected, ids.contains(selected) { return selected }
        if let remembered, ids.contains(remembered) { return remembered }
        let available = Set(ids)
        if let previous = recent.first(where: available.contains) { return previous }
        return ids.max { (runtime[$0]?.lastActivity ?? .distantPast) < (runtime[$1]?.lastActivity ?? .distantPast) }
    }

    mutating func visit(_ id: UUID) {
        guard recent.first != id else { return }
        recent.removeAll { $0 == id }
        recent.insert(id, at: 0)
        if recent.count > 100 { recent.removeLast() }
    }

    mutating func togglePin(_ id: UUID) {
        archived.remove(id)
        if !pinned.insert(id).inserted { pinned.remove(id) }
    }

    mutating func toggleArchive(_ id: UUID) {
        pinned.remove(id)
        if !archived.insert(id).inserted { archived.remove(id) }
    }

    func arranged(_ groups: [TabGroup]) -> [TabGroup] {
        let lookup = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
        var listed = Set<UUID>()
        let sorted = order.compactMap { listed.insert($0).inserted ? lookup[$0] : nil }
            + groups.filter { !listed.contains($0.id) }
        return sorted.filter(\.pinned) + sorted.filter { !$0.pinned }
    }

    /// A drag stays on its own side of the pinned divider.
    mutating func move(_ id: UUID, onto target: UUID, groups: [TabGroup]) {
        var rows = arranged(groups)
        guard let a = rows.firstIndex(where: { $0.id == id }),
              let b = rows.firstIndex(where: { $0.id == target }), a != b else { return }
        let count = rows.prefix(while: \.pinned).count
        let dest = rows[a].pinned ? min(b, count - 1) : max(b, count)
        guard dest != a else { return }
        rows.insert(rows.remove(at: a), at: dest)
        order = rows.map(\.id)
    }

    mutating func prune(groups: [TabGroup]) {
        let ids = Set(groups.map(\.id)), tabs = Set(groups.flatMap { $0.tabs.map(\.id) })
        pinned.formIntersection(tabs)
        archived.formIntersection(tabs)
        recent.removeAll { !tabs.contains($0) }
        hidden = hidden.filter { ids.contains($0.key) }
        order.removeAll { !ids.contains($0) }
    }
}

@MainActor
final class WorkspaceSettings: ObservableObject {
    static let shared = WorkspaceSettings()
    private let key = "workspaceLayout.v1"
    @Published var layout: WorkspaceLayout {
        didSet {
            if oldValue != layout, let data = try? JSONEncoder().encode(layout) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    private init() {
        layout = UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode(WorkspaceLayout.self, from: $0) } ?? WorkspaceLayout()
    }
}

extension TabGroup {
    var workflowRoot: String? {
        guard !isRemote, let directory, !directory.isEmpty else { return nil }
        return (directory as NSString).expandingTildeInPath
    }
}

extension TabRuntime {
    var needsDecision: Bool { needsAttention || statusState == .blocked || statusState == .error || statusKind == "optionalQuestion" }

    /// Return in a terminal dialog can approve a change or select a default.
    var hasInputDialog: Bool {
        statusState == .blocked && (provider == .codex || provider == .claude)
    }

    var awaitsQuestion: Bool {
        statusKind == "optionalQuestion" || statusState == .blocked &&
            (statusKind == "question" || statusDetail?.hasPrefix("approve AskUserQuestion:") == true)
    }
}

extension Store {
    var workspaceGroup: TabGroup? {
        RailState.shared.shownGroup(in: groups, selected: selectedGroup)
    }

    /// Browsing another project's notes or plan must not start a terminal or clear a pending approval.
    func browse(_ page: WorkspacePage, in group: TabGroup? = nil, flow: UUID? = nil, step: UUID? = nil) {
        let rail = RailState.shared, home = homeState
        if let group { rail.shownGroupID = group.id }
        rail.open = false
        if page.destination == .workflows, let id = (group ?? workspaceGroup)?.id {
            home.workflows.visit(page, project: id, flow: flow)
        }
        home.showWorkflowList = false
        home.step = step
        home.page = page.destination
        home.shown = true
        showStats = false
    }

    func switchProject(_ project: TabGroup) {
        // A menu can outlive a move or close. Resolve its project against the current tabs.
        guard let group = groups.first(where: { $0.id == project.id }) else { return }
        let rail = RailState.shared, layout = WorkspaceSettings.shared.layout
        // A replacement selected behind Home or HQ may never have been on screen.
        let remembered = rail.lastSession(in: group.id) ?? selectedTabID
        guard let id = layout.lastSession(in: group, selected: visibleSelection?.tab, remembered: remembered, runtime: runtime) else {
            browse(.overview, in: group)
            return
        }
        rail.shownGroupID = group.id
        rail.open = false
        showConversation(id)
    }

    func presentPlan(_ flow: Flow, page: WorkspacePage = .canvas) {
        guard let group = groups.first(where: { $0.id == flow.project && $0.workflowRoot == flow.root }) else { return }
        FlowHub.shared.add(flow)
        browse(page, in: group, flow: flow.id)
    }
}

/// Plans are editable local workflow definitions. Only the queue can launch a command.
enum WorkspacePlan {
    static let defaultTeam: [FlowAgent] = [.claude, .codex, .claude]

    enum Command: String, CaseIterable {
        case plan = "/plan", review = "/review", test = "/test", workflow = "/workflow"

        init?(_ input: String) {
            guard let first = input.split(maxSplits: 1, whereSeparator: \.isWhitespace).first else { return nil }
            self.init(rawValue: first.lowercased())
        }
    }

    static func mentions(_ text: String) -> [FlowAgent] {
        var result: [FlowAgent] = []
        for word in text.split(whereSeparator: \.isWhitespace) {
            guard word.first == "@",
                  let agent = FlowAgent.allCases.first(where: { $0.rawValue.lowercased() == word.dropFirst().lowercased() }),
                  !result.contains(agent) else { continue }
            result.append(agent)
        }
        return result
    }

    static func make(_ text: String, in group: TabGroup, agents: [FlowAgent] = [], template: Flow? = nil) -> Flow? {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let command = Command(input)
        let brief = String(input.dropFirst(command?.rawValue.count ?? 0)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let root = group.workflowRoot, !brief.isEmpty else { return nil }
        let line = brief.prefix(while: { !$0.isNewline }).drop(while: { $0 == "#" || $0.isWhitespace })
        let title = (line.isEmpty ? "New task" : String(line.prefix(52))) + (line.count > 52 ? "…" : "")
        if let template {
            guard template.project == group.id, !template.steps.isEmpty,
                  var copy = template.template(project: group.id, root: root) else { return nil }
            copy.name = title
            copy.notes = brief
            return copy
        }
        let team = agents.isEmpty ? mentions(brief) : agents
        if team.isEmpty, command == nil || command == .plan || command == .workflow,
           let creative = CreativeTemplate.suggest(for: brief),
           var flow = try? creative.plan(count: creative.count(in: brief))
            .build(brief: brief, project: group.id, root: root, writer: group.provider == .claude ? .claude : .codex) {
            flow.name = title
            return flow
        }
        let review = command == .review
        let test = command == .test
        if team.count == 1 || (review || test) && team.isEmpty {
            let provider = team.first ?? .codex
            let prompt = review ? "Review for defects, regressions and missing tests. Cite files and lines.\n\n" :
                test ? "Run the relevant tests and report the commands, results and causes of any failures.\n\n" : ""
            let task = FlowStep(name: title, prompt: prompt + brief, agent: provider,
                                readOnly: review && provider.native, isolated: !review)
            return Flow(name: title, project: group.id, root: root, steps: [task])
        }
        let providers = team.isEmpty ? defaultTeam : team
        let plan = FlowStep(name: "Plan", prompt: "Inspect the project and outline the changes and checks for the brief.",
                            agent: providers[0], readOnly: providers[0].native, isolated: false)
        var steps = [plan]
        for (index, provider) in providers.enumerated().dropFirst() {
            let implement = index == 1 && !review
            let action = test ? "Run the relevant tests and report results." : "Implement the plan and run the relevant tests."
            steps.append(FlowStep(name: implement ? (test ? "Test" : "Implement") : "Review",
                                  prompt: implement ? action : "Inspect the upstream work. Report risks, file and line references, and test gaps.",
                                  agent: provider, readOnly: !implement && provider.native, isolated: implement,
                                  after: [steps[index - 1].id]))
        }
        return Flow(name: title, project: group.id, root: root, steps: steps, notes: brief)
    }

    static func briefing(in project: TabGroup, scope: String, updates: [String]) -> Flow? {
        guard let root = project.workflowRoot else { return nil }
        let prompt = """
        Summarize \(scope) from the attached status snapshot only. Use three short bullets covering progress, decisions and the best next action. Say when information is missing. Do not execute any commands.
        """
        let task = FlowStep(name: "Catch me up", prompt: prompt, agent: .codex, readOnly: true,
                            isolated: false, attachment: String(updates.joined(separator: "\n").prefix(12000)))
        return Flow(name: "Briefing · " + scope, project: project.id, root: root, steps: [task])
    }
}
