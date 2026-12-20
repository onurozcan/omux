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
    static func command(_ input: String) -> Self? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard text.first == "/" else { return nil }
        return text == "/plugin" || text == "/extensions" ? .plugins : Self(rawValue: String(text.dropFirst()))
    }
}

/// Shared by Workspace and the session composer. Only an explicit action opens a session or adds a skill.
struct AgentTools: View {
    let project: String
    let tabID: UUID?
    @State var provider: SessionProvider
    @State var section: AgentSection
    let insert: (SessionProvider, String) -> Void
    let manage: (SessionProvider, AgentConfig.Overview) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSettings) private var openSettings
    @State private var overview: AgentConfig.Overview?
    @State private var filter = ""
    @State private var refresh = 0

    private var rows: [AgentConfig.Row] {
        guard let overview else { return [] }
        guard !filter.isEmpty else { return overview.rows }
        return overview.rows.filter { ($0.name + " " + $0.detail + " " + $0.note).localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if tabID == nil {
                    Picker("Provider", selection: $provider) {
                        Text("Claude Code").tag(SessionProvider.claude)
                        Text("Codex").tag(SessionProvider.codex)
                        Text("Gemini").tag(SessionProvider.gemini)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 284)
                } else {
                    ProviderLogo(provider: provider, size: 16)
                    Text(provider.label).fontWeight(.semibold)
                }
                Spacer()
                Button { refresh += 1 } label: { Image(systemName: "arrow.clockwise") }.help("Refresh")
                Button { dismiss() } label: { Image(systemName: "xmark") }.help("Close")
            }.buttonStyle(IconButtonStyle(size: 24))
            HStack {
                Menu {
                    ForEach(AgentSection.allCases) { item in
                        Button(provider == .gemini && item == .plugins ? "Extensions" : item.label, systemImage: item.icon) { section = item }
                    }
                } label: { Label(provider == .gemini && section == .plugins ? "Extensions" : section.label, systemImage: section.icon) }.fixedSize()
                TextField("Filter", text: $filter).textFieldStyle(.roundedBorder)
            }
            if let overview {
                Text(overview.summary).font(.callout).foregroundStyle(.secondary).lineLimit(3)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if rows.isEmpty {
                            Text(filter.isEmpty ? overview.empty ?? "Nothing configured." : "No matches")
                                .font(.callout).foregroundStyle(.secondary).padding(14)
                        }
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                            HStack(spacing: 10) {
                                Circle().fill(row.state == "on" ? WorkspaceStyle.mint : WorkspaceStyle.muted.opacity(0.5))
                                    .frame(width: 6, height: 6)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(row.name).fontWeight(.medium).lineLimit(1)
                                    if !row.note.isEmpty { Text(row.note).foregroundStyle(.secondary).font(.caption).lineLimit(1) }
                                    if section != .mcp && !row.detail.isEmpty {
                                        Text(row.detail).font(.caption).lineLimit(2).foregroundStyle(.secondary).help(row.detail)
                                    }
                                }
                                Spacer(minLength: 0)
                                if section == .skills, row.state != "off", let token = HarnessCatalog.skillToken(row.name, provider: provider) {
                                    Button("Use") { dismiss(); insert(provider, token) }.buttonStyle(WorkspaceButton())
                                } else if row.state == "off" {
                                    Text("Off").font(.caption).foregroundStyle(.secondary)
                                }
                            }.padding(.horizontal, 11).padding(.vertical, 9)
                            WorkspaceStyle.hairline.frame(height: 1)
                        }
                    }
                }.workspacePanel(radius: 10)
                HStack {
                    if section == .mcp && Persistence.workspaceEnabled {
                        Button("Shared MCP…") {
                            UserDefaults.standard.set(SettingsView.Pane.mcp.rawValue, forKey: SettingsView.paneKey)
                            openSettings()
                            dismiss()
                        }.buttonStyle(WorkspaceButton())
                    } else {
                        Text((project as NSString).lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(project)
                    }
                    Spacer()
                    Button(tabID == nil ? "New \(provider.label) session…" : "Open \(overview.title.lowercased()) in chat") {
                        dismiss()
                        manage(provider, overview)
                    }.buttonStyle(WorkspaceButton(primary: true))
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .font(.system(size: 13)).padding(16).frame(width: 420, height: 410)
        .task(id: "\(provider.rawValue)/\(section.rawValue)/\(refresh)/\(project)") {
            overview = nil
            filter = ""
            let result = await HarnessCatalog.load(section.rawValue, project: project, provider: provider, tab: tabID)
            guard !Task.isCancelled else { return }
            overview = result ?? AgentConfig.Overview(title: section.label, summary: "Unavailable for this session.", rows: [], command: "")
        }
        .onExitCommand { dismiss() }
    }
}
