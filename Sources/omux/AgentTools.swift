import SwiftUI
import OmuxCore

enum AgentSection: String, CaseIterable, Identifiable {
    case permissions, skills, plugins, mcp, hooks, agents
    var id: Self { self }
    var label: String { self == .mcp ? "MCP servers" : rawValue.capitalized }
    var icon: String {
        switch self {
        case .permissions: "lock.shield"
        case .skills: "wand.and.stars"
        case .plugins: "puzzlepiece.extension"
        case .mcp: "server.rack"
        case .hooks: "arrow.triangle.branch"
        case .agents: "person.2"
        }
    }
    func label(for provider: SessionProvider) -> String { provider == .gemini && self == .plugins ? "Extensions" : label }
    static func command(_ input: String) -> Self? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard text.first == "/" else { return nil }
        return text == "/plugin" || text == "/extensions" ? .plugins : Self(rawValue: String(text.dropFirst()))
    }
}

/// What the buttons of the lists are called, in the panel as in the chat.
enum ToolVerb {
    static func label(_ verb: String) -> String {
        switch verb {
        case "login": "Sign in"
        case "logout": "Sign out"
        case "retry": "Try again"
        case "enable": "Turn on"
        case "disable": "Turn off"
        case "reconsider": "Ask again"
        case "restart": "Restart session"
        default: verb.capitalized
        }
    }

    /// Asked once more before it is done: it takes something away, or ends what runs.
    static func question(_ verb: String) -> String? {
        switch verb {
        case "remove", "uninstall": "\(label(verb))?"
        case "restart", "reconsider": "Restart this session?"
        default: nil
        }
    }

    /// What helps right now stands in the row; the rest waits behind "…".
    static func leads(_ verb: String) -> Bool { ["login", "retry", "enable", "restart", "reconsider"].contains(verb) }

    static func first(of row: AgentConfig.Row) -> String? {
        // One that works needs nothing.
        row.state == "on" ? nil : row.actions.first.flatMap { leads($0) || row.state == "ask" ? $0 : nil }
    }
}

/// What the session's agent has at hand, from the message box: how each thing is, and what can be
/// done about it. Nothing is added to the message unless it is asked for.
struct AgentTools: View {
    let project: String
    let tabID: UUID
    let provider: SessionProvider
    @State var section: AgentSection
    let insert: (String) -> Void
    /// Opens the list in the chat, with the form for a new entry or without.
    let manage: (AgentConfig.Overview, _ adding: Bool) -> Void
    @ObservedObject private var desk = AgentDesk.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSettings) private var openSettings
    @State private var loaded: AgentConfig.Overview?
    @State private var filter = ""
    @State private var refresh = 0
    @State private var confirming: String?
    @State private var working: String?

    private var overview: AgentConfig.Overview? { section == .mcp ? desk.lists[tabID] : loaded }

    private var rows: [AgentConfig.Row] {
        let rows = overview?.rows ?? []
        guard !filter.isEmpty else { return rows }
        return rows.filter { ($0.name + " " + $0.detail + " " + $0.note + " " + $0.status).localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            WorkspaceStyle.hairline.frame(height: 1)
            if let overview { list(overview) } else { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity) }
            WorkspaceStyle.hairline.frame(height: 1)
            footer
        }
        .frame(width: 440, height: 430)
        .foregroundStyle(WorkspaceStyle.ink)
        // Past its edges, so the popover's arrow has the same colour.
        .background(WorkspaceStyle.paper.padding(-40))
        .task(id: "\(section.rawValue)/\(refresh)") { await load() }
        .onExitCommand { if confirming != nil { confirming = nil } else { dismiss() } }
    }

    private func load() async {
        confirming = nil
        if section == .mcp { await desk.look(tabID, fresh: refresh > 0, in: Store.shared); return }
        let result = await HarnessCatalog.load(section.rawValue, project: project, provider: provider, tab: tabID)
        guard !Task.isCancelled else { return }
        loaded = result ?? AgentConfig.Overview(title: section.label, summary: "Not available for this session.", rows: [], command: "")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                ProviderLogo(provider: provider, size: 15)
                Menu {
                    ForEach(AgentSection.allCases) { item in
                        Button(item.label(for: provider), systemImage: item.icon) {
                            guard item != section else { return }
                            loaded = nil; filter = ""; refresh = 0; section = item
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(section.label(for: provider)).font(.system(size: 13, weight: .semibold))
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(WorkspaceStyle.muted)
                    }.contentShape(Rectangle())
                }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                Spacer(minLength: 8)
                if desk.checking.contains(tabID), section == .mcp { ProgressView().controlSize(.mini).help("Asking \(provider.label) how they are") }
                Button { refresh += 1 } label: { Image(systemName: "arrow.clockwise") }.named("Check again")
                    .disabled(section == .mcp && desk.checking.contains(tabID))
                Button { dismiss() } label: { Image(systemName: "xmark") }.named("Close")
            }.buttonStyle(IconButtonStyle(size: 24))
            if let summary = overview?.summary, !summary.isEmpty {
                Text(summary).font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            if (overview?.rows.count ?? 0) > 6 {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(WorkspaceStyle.faint)
                    TextField("Filter", text: $filter).textFieldStyle(.plain).font(.system(size: 12))
                    if !filter.isEmpty {
                        Button { filter = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(WorkspaceStyle.faint) }
                            .buttonStyle(.plain).named("Clear the filter")
                    }
                }
                .padding(.horizontal, 9).frame(height: 28)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(.horizontal, 14).padding(.top, 11).padding(.bottom, 10)
    }

    private func list(_ overview: AgentConfig.Overview) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if rows.isEmpty {
                    Text(filter.isEmpty ? overview.empty ?? "Nothing set up." : "Nothing matches “\(filter)”.")
                        .font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted).fixedSize(horizontal: false, vertical: true).padding(14)
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    if index > 0 { WorkspaceStyle.hairline.frame(height: 1).padding(.leading, 30) }
                    line(row)
                }
            }.padding(.vertical, 3)
        }.frame(maxHeight: .infinity)
    }

    // MARK: A row

    private func key(_ row: AgentConfig.Row) -> String { row.name + "\n" + row.arg + "\n" + row.detail }

    private func line(_ row: AgentConfig.Row) -> some View {
        let rule = section == .permissions && !row.arg.isEmpty
        let title = rule ? row.detail : row.name
        // How it is comes first, in the colour of its dot; where it is from stands behind it.
        let state = rule ? ["allow": "Allowed", "deny": "Denied", "ask": "Asks first"][row.name] ?? row.name : row.status
        let words = section == .mcp || rule ? "" : row.detail
        return HStack(alignment: .center, spacing: 9) {
            ToolDot(state: row.state)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(row.state == "off" ? WorkspaceStyle.muted : WorkspaceStyle.ink)
                if !words.isEmpty { Text(words).font(.system(size: 12)).foregroundStyle(WorkspaceStyle.text).lineLimit(2) }
                HStack(spacing: 5) {
                    if !state.isEmpty { Text(state).foregroundStyle(ToolDot.ink(row.state)).lineLimit(1).layoutPriority(1) }
                    if !state.isEmpty, !row.note.isEmpty { Text("·").foregroundStyle(WorkspaceStyle.faint) }
                    if !row.note.isEmpty { Text(row.note).foregroundStyle(WorkspaceStyle.faint).lineLimit(1) }
                }.font(.system(size: 11))
            }
            .help([row.detail, row.advice].filter { !$0.isEmpty }.joined(separator: "\n"))
            Spacer(minLength: 6)
            buttons(row)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func buttons(_ row: AgentConfig.Row) -> some View {
        if working == key(row) {
            ProgressView().controlSize(.small)
        } else if let asked = confirming, asked.hasPrefix(key(row) + "\n"), let verb = asked.split(separator: "\n").last.map(String.init), let question = ToolVerb.question(verb) {
            Text(question).font(.system(size: 11)).foregroundStyle(WorkspaceStyle.muted).lineLimit(1).fixedSize()
            Button("No") { confirming = nil }.buttonStyle(PromptButtonStyle(.ghost, .row))
            Button("Yes") { confirming = nil; perform(verb, row) }.buttonStyle(PromptButtonStyle(["remove", "uninstall"].contains(verb) ? .danger : .primary, .row))
        } else if section == .skills, row.state != "off", !row.status.hasPrefix("Only the agent"), let token = HarnessCatalog.skillToken(row.name, provider: provider) {
            Button("Use") { dismiss(); insert(token) }.buttonStyle(PromptButtonStyle(.secondary, .row)).help("Put \(token) in the message")
        } else {
            let first = ToolVerb.first(of: row), rest = row.actions.filter { $0 != first }
            if let first {
                Button(ToolVerb.label(first)) { ask(first, row) }.buttonStyle(PromptButtonStyle(first == "login" ? .primary : .secondary, .row)).fixedSize()
                    .accessibilityLabel("\(ToolVerb.label(first)): \(row.name)")
            }
            if !rest.isEmpty {
                Menu {
                    ForEach(rest, id: \.self) { verb in
                        Button(ToolVerb.label(verb) + (ToolVerb.question(verb) == nil ? "" : "…"), role: ["remove", "uninstall"].contains(verb) ? .destructive : nil) { ask(verb, row) }
                    }
                } label: { Image(systemName: "ellipsis").font(.system(size: 12, weight: .medium)).frame(width: 24, height: 24).contentShape(Rectangle()) }
                    .menuStyle(.button).buttonStyle(IconButtonStyle(size: 24)).menuIndicator(.hidden).fixedSize().named("More for \(row.name)")
            }
        }
    }

    private func ask(_ verb: String, _ row: AgentConfig.Row) {
        if ToolVerb.question(verb) != nil { confirming = key(row) + "\n" + verb } else { perform(verb, row) }
    }

    private func perform(_ verb: String, _ row: AgentConfig.Row) {
        let kind = section
        if kind == .mcp {
            // The card of the sign-in stands over the message box, behind this panel.
            if verb == "login" { dismiss() }
            Task { await desk.perform(verb, row, in: tabID, store: Store.shared) }
        } else if kind == .plugins {
            working = key(row)
            Task {
                await desk.plugin(verb, row, in: tabID, store: Store.shared)
                working = nil
                if section == kind { refresh += 1 }
            }
        } else if kind == .permissions, verb == "remove", AgentConfig.isSettingsFile(row.arg, project: project) {
            if let error = AgentConfig.editPermission(kind: row.name, rule: row.detail, file: row.arg, add: false) {
                PromptDelivery.shared.flash("Couldn’t remove the rule: " + error, tabID, for: 6)
            }
            refresh += 1
        }
    }

    // MARK: Below

    private var footer: some View {
        HStack(spacing: 6) {
            if let overview {
                if overview.form != nil { Button("Add…") { dismiss(); manage(overview, true) }.buttonStyle(PromptButtonStyle(.secondary, .row)) }
                if section == .mcp {
                    Button("Shared servers…") {
                        UserDefaults.standard.set(SettingsView.Pane.mcp.rawValue, forKey: SettingsView.paneKey)
                        openSettings()
                        dismiss()
                    }.buttonStyle(PromptButtonStyle(.ghost, .row)).help("Servers omux gives to the agents and projects you choose")
                } else if provider != .gemini, !overview.command.isEmpty {
                    Button("Manage in terminal") { dismiss(); Store.shared.openInTerminal(overview.command, tabID) }
                        .buttonStyle(PromptButtonStyle(.ghost, .row)).help("Opens \(overview.command) of \(provider.label)")
                }
                Spacer()
                Button("Show in chat") { dismiss(); manage(overview, false) }.buttonStyle(PromptButtonStyle(.ghost, .row))
            }
        }.padding(.horizontal, 12).frame(height: 42)
    }
}

/// How something is, at a look: works, needs the user, fails, is off, or isn't known.
struct ToolDot: View {
    let state: String

    static func ink(_ state: String) -> Color {
        switch state {
        case "ask": WorkspaceStyle.amber
        case "bad": WorkspaceStyle.red
        case "busy": WorkspaceStyle.ice
        default: WorkspaceStyle.muted
        }
    }

    var body: some View {
        Group {
            switch state {
            case "busy": ProgressView().controlSize(.mini)
            case "off", "": Circle().strokeBorder(WorkspaceStyle.faint.opacity(0.7), lineWidth: 1.2)
            default: Circle().fill(state == "on" ? WorkspaceStyle.mint : Self.ink(state))
            }
        }.frame(width: 7, height: 7).frame(width: 9).accessibilityHidden(true)
    }
}

/// A sign-in to an MCP server, over the message box until it is done: the page is open in the
/// browser, and the session goes on here by itself.
struct SignInCard: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var desk = AgentDesk.shared
    let tabID: UUID
    let signIn: AgentDesk.SignIn
    @State private var copied = false

    private var failed: Bool { signIn.isOver }

    var body: some View {
        Card(color: failed ? WorkspaceStyle.red : WorkspaceStyle.amber, title: failed ? "Couldn’t sign in to \(signIn.server)" : "Sign in to \(signIn.server)",
             icon: failed ? "exclamationmark.triangle" : "person.badge.key") {
            HStack(spacing: 7) {
                if signIn.stage == .opening || signIn.stage == .connecting { ProgressView().controlSize(.small) }
                Text(words).font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        } actions: { if signIn.stage != .connecting { buttons } }
    }

    private var words: String {
        switch signIn.stage {
        case .opening: "Opening the page in your browser…"
        case .waiting: "Finish in your browser. Then this session connects by itself."
        case .connecting: "Signed in. Connecting this session…"
        case .elsewhere: "This one is connected on claude.ai. Do that in your browser, then come back here."
        case .failed(let why): why
        }
    }

    @ViewBuilder private var buttons: some View {
        switch signIn.stage {
        case .opening, .connecting:
            Button("Cancel") { desk.drop(tabID) }.buttonStyle(PromptButtonStyle(.ghost, .card))
        case .waiting(let page):
            Button("Cancel") { desk.drop(tabID) }.buttonStyle(PromptButtonStyle(.ghost, .card))
            if let page {
                Button(copied ? "Copied" : "Copy link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(page.absoluteString, forType: .string)
                    copied = true
                }.buttonStyle(PromptButtonStyle(.secondary, .card)).help("For another browser")
                Button("Open page again") { NSWorkspace.shared.open(page) }.buttonStyle(PromptButtonStyle(.secondary, .card))
            }
        case .elsewhere(let page):
            Button("Close") { desk.drop(tabID) }.buttonStyle(PromptButtonStyle(.ghost, .card))
            Button("Open claude.ai") { NSWorkspace.shared.open(page) }.buttonStyle(PromptButtonStyle(.secondary, .card))
            Button("It’s connected") { again() }.buttonStyle(PromptButtonStyle(.primary, .card))
        case .failed:
            Button("Close") { desk.drop(tabID) }.buttonStyle(PromptButtonStyle(.ghost, .card))
            Button("Try again") { again() }.buttonStyle(PromptButtonStyle(.primary, .card))
        }
    }

    private func again() { Task { await desk.again(tabID, in: store) } }
}
