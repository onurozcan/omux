import SwiftUI

struct CoordinatorSheet: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var hub = CoordinatorHub.shared
    @AppStorage(Prefs.cliEnabled) private var cli = true
    @State private var draft: CoordinatorAccess
    @State private var filter = ""
    @State private var activity = false
    @State private var error: String?
    @State private var confirmArchive = false
    let tab: TabItem
    let group: TabGroup
    let proposed: Headquarters?
    private var hq: Bool { proposed != nil || store.headquarters?.tab.id == tab.id }

    init(tab: TabItem, group: TabGroup, initial: CoordinatorAccess, proposed: Headquarters? = nil, activity: Bool = false) {
        self.tab = tab
        self.group = group
        self.proposed = proposed
        _activity = State(initialValue: activity)
        let saved = CoordinatorHub.shared.state.access[tab.id]
        _draft = State(initialValue: saved.flatMap { $0.matches(tab, in: group) ? $0 : nil } ?? initial)
    }

    private var jobs: [CoordinatorJob] {
        hub.state.jobs.filter { $0.owner == tab.id }.sorted {
            if ($0.state == .review) != ($1.state == .review) { return $0.state == .review }
            return $0.changed > $1.changed
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 12) {
                Image(systemName: "square.stack.3d.up").font(.system(size: 18, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.accent).frame(width: 40, height: 40)
                    .background(WorkspaceStyle.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 3) {
                    Text(hq ? "HQ access" : "Coordinate projects").font(.system(size: 18, weight: .semibold))
                    Text(hq ? group.provider.label : group.name + "  /  " + tab.name).lineLimit(1).foregroundStyle(WorkspaceStyle.muted)
                }
                Spacer()
                if !jobs.isEmpty || activity {
                    Picker("Show", selection: $activity) {
                        Text("Access").tag(false)
                        Text("Activity").tag(true)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 157)
                }
            }
            if activity {
                jobList
            } else {
                let selection = CoordinatorAccess.Selection(store.groups, filter: filter)
                Text("Read includes conversations, notes and workflows. Control also starts agents, sends prompts and edits boards. Trust the agent and its tools before granting access.")
                    .fixedSize(horizontal: false, vertical: true).foregroundStyle(WorkspaceStyle.muted)
                if selection.total > 6 || !filter.isEmpty {
                    TextField("Find a local project", text: $filter).textFieldStyle(.roundedBorder)
                }
                if hq && selection.total > 1 {
                    selectAll(selection)
                }
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if selection.projects.isEmpty {
                            Text(selection.filtered ? "No matching projects" : "No local projects")
                                .foregroundStyle(WorkspaceStyle.muted).frame(height: 56)
                        }
                        ForEach(selection.projects) { project in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 10) {
                                    WorkspaceProjectIcon(group: project, size: 23)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(project.name).fontWeight(.medium)
                                        Text(project.workflowRoot ?? "").foregroundStyle(WorkspaceStyle.muted)
                                            .font(.system(size: 11)).truncationMode(.middle)
                                    }.lineLimit(1)
                                    Spacer()
                                    Picker(project.name, selection: Binding(get: { draft.mode(project) }, set: { draft.set($0, for: project) })) {
                                        ForEach(CoordinatorAccess.Mode.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
                                    }.labelsHidden().pickerStyle(.segmented).frame(width: 194)
                                }
                                if draft.mode(project) == .control {
                                    CoordinatorSessions(group: project, owner: tab.id)
                                }
                            }.padding(.vertical, 10).padding(.horizontal, 12)
                        }
                    }
                }.frame(minHeight: 58, idealHeight: min(230, CGFloat(selection.total) * 56), maxHeight: 230)
                    .workspacePanel(radius: 10)
                if draft.grants.values.contains(where: { $0.mode == .control }) {
                    Text("Prompts to agents with automatic approvals or full access wait in Activity for your review.")
                        .fixedSize(horizontal: false, vertical: true).foregroundStyle(WorkspaceStyle.muted)
                    Toggle(hq ? "Allow HQ to resume stopped agents" : "Allow this session to resume stopped agents", isOn: $draft.resume)
                }
                Label(cli ? (hq ? "HQ excludes shared project servers. The agent keeps its own permissions and tools." :
                        "Restart this session to load the MCP tools. Use only trusted servers, hooks and plugins.") :
                        "Enable “Give sessions the omux command” in Settings → Sessions to use these tools.",
                      systemImage: "lock").font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let message = error ?? hub.issue {
                Text(message).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if hub.canArchive {
                Button("Back up and reset access…") { confirmArchive = true }
                    .alert("Reset access for all coordinators?", isPresented: $confirmArchive) {
                        Button("Back up and reset", role: .destructive) {
                            do { try hub.archiveUnverifiedAccess(); error = nil }
                            catch { self.error = String(describing: error) }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Omux will keep a backup of the unverified file. You’ll need to reconnect projects and review new prompts from scratch.")
                    }
            }
            Divider()
            HStack {
                if !activity && hub.state.access[tab.id] != nil {
                    Button("Revoke all", role: .destructive) { save(nil) }.buttonStyle(.plain).foregroundStyle(.red)
                }
                Spacer()
                if activity {
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(WorkspaceButton())
                } else {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(WorkspaceButton())
                    Button("Save access") { save(draft.grants.isEmpty ? nil : draft) }
                        .buttonStyle(WorkspaceButton(primary: true))
                        .disabled(!hub.readable || !cli || (draft.grants.isEmpty && hub.state.access[tab.id] == nil))
                }
            }
        }
        .font(.system(size: 12)).padding(22).frame(width: 526)
        .background(WorkspaceStyle.background)
    }

    private func selectAll(_ selection: CoordinatorAccess.Selection) -> some View {
        let count = selection.projects.count
        let scope = selection.filtered ? "matching projects" : "local projects"
        return HStack(spacing: 6) {
            Text(selection.filtered ? "Select all matches" : "Select all").fontWeight(.semibold)
            Text("\(count)").monospacedDigit().foregroundStyle(WorkspaceStyle.muted)
            Spacer()
            HStack(spacing: 4) {
                ForEach(CoordinatorAccess.Mode.allCases, id: \.self) { mode in
                    Button {
                        selection.apply(mode, to: &draft)
                    } label: {
                        Text(mode.rawValue).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Set all \(scope) to \(mode.rawValue)")
                    .help("Set access to \(mode.rawValue) for all \(scope) when you save")
                }
            }.frame(width: 194).disabled(count == 0)
        }.padding(.horizontal, 12)
    }

    private var jobList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(jobs) { job in
                    VStack(alignment: .leading, spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text([store.group(containing: job.session)?.name, store.tab(job.session)?.name ?? "Closed session"]
                                .compactMap { $0 }.joined(separator: " / ")).fontWeight(.medium)
                            Text(job.state.rawValue.capitalized + " · " + job.created.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption).foregroundStyle(.secondary)
                            if !job.detail.isEmpty { Text(job.detail).foregroundStyle(.secondary) }
                            if job.state.pending { Text(job.prompt).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                        }
                        if job.state.pending {
                            let needsDecision = job.reviewMode?.policy == .review
                            HStack {
                                Button(needsDecision ? "Deny" : "Cancel prompt") { change(job, allow: false) }
                                    .buttonStyle(DecisionStyle(allow: false))
                                if job.state == .review {
                                    Button(needsDecision ? "Allow once" : "Requeue") { change(job, allow: true) }
                                        .buttonStyle(DecisionStyle(allow: true)).disabled(!cli)
                                }
                            }
                        }
                    }.padding(12).workspacePanel(radius: 10)
                }
            }
        }.frame(height: 260)
    }

    private func change(_ job: CoordinatorJob, allow: Bool) {
        if let event = NSApp.currentEvent, event.type == .leftMouseUp, event.clickCount > 1 { return }
        do { try hub.review(job, allow: allow, store: store); error = nil }
        catch { self.error = String(describing: error) }
    }

    private func save(_ value: CoordinatorAccess?) {
        do {
            if let proposed, let value {
                try store.configureHQ(proposed, access: value)
            } else {
                try hub.configure(tab.id, value)
                if hq && value == nil {
                    store.kill(tab.id)
                    SharedMCP.shared.clearLaunchFile(tab.id)
                }
            }
            dismiss()
        } catch { self.error = String(describing: error) }
    }
}
