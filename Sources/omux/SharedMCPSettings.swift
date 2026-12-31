import SwiftUI

struct SharedMCPSettings: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var catalog = SharedMCP.shared
    @State private var edit: SharedMCPServer?
    @State private var removing: SharedMCPServer?
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center) {
                    Text("Servers").font(.headline)
                    Text("\(catalog.servers.count)").monospacedDigit().foregroundStyle(WorkspaceStyle.muted)
                    Spacer()
                    Button {
                        var server = SharedMCPServer()
                        if let group = store.selectedGroup, !group.isRemote { server.projects = [group.id] }
                        edit = server
                    } label: { Label("Add server", systemImage: "plus") }
                    .buttonStyle(PromptButtonStyle(.primary, .card)).disabled(catalog.issue != nil)
                }
                if let error = error ?? catalog.issue { Text(error).foregroundStyle(WorkspaceStyle.red) }
                if let drafts = catalog.drafts {
                    VStack(alignment: .leading, spacing: 10) {
                        if !drafts.isEmpty {
                            Text("Restore the definitions with access disabled. Review each server’s connection and project access before enabling it.")
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Button(drafts.isEmpty ? "Start with an empty list" : "Restore disabled servers (\(drafts.count))") {
                            do { try catalog.recoverDisabled(); error = nil } catch { self.error = error.localizedDescription }
                        }.buttonStyle(PromptButtonStyle(.primary, .card))
                    }.padding(14).frame(maxWidth: .infinity, alignment: .leading).workspacePanel()
                } else if catalog.servers.isEmpty && catalog.issue == nil {
                    VStack(spacing: 10) {
                        Image(systemName: "server.rack").font(.system(size: 22)).foregroundStyle(WorkspaceStyle.accent)
                        Text("One server, multiple agents").font(.headline)
                        Text("Connect an MCP server once. Choose which local projects and agents can use its tools.")
                            .foregroundStyle(WorkspaceStyle.muted).multilineTextAlignment(.center).frame(maxWidth: 315)
                    }.padding(35).frame(maxWidth: .infinity).workspacePanel()
                }
                ForEach(catalog.servers) { entry in
                    HStack(spacing: 12) {
                        Image(systemName: entry.transport == .http ? "globe" : "terminal")
                            .font(.system(size: 15)).frame(width: 32, height: 32)
                            .foregroundStyle(WorkspaceStyle.accent).background(WorkspaceStyle.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.name).fontWeight(.semibold).lineLimit(1)
                            let agents = SharedMCPServer.providers.filter(entry.agents.contains).map(\.label)
                            Text(agents.joined(separator: " · ")).lineLimit(1)
                            let projects = store.groups.filter { !$0.isRemote && entry.projects.contains($0.id) }.map(\.name)
                            Text(entry.allProjects ? "All local projects" : projects.isEmpty ? "No matching projects" : projects.joined(separator: ", "))
                                .lineLimit(2)
                        }.font(.callout)
                        Spacer()
                        if entry.needsReview == true {
                            Text("Disabled").foregroundStyle(.secondary)
                            Button("Review") { edit = entry }.buttonStyle(PromptButtonStyle(.secondary, .card))
                        } else {
                            Toggle("Enabled", isOn: Binding(get: { entry.enabled }, set: { enabled in
                                var updated = entry
                                updated.enabled = enabled
                                do { try catalog.save(updated); error = nil } catch { self.error = error.localizedDescription }
                            })).labelsHidden().toggleStyle(.switch).controlSize(.small)
                            Button("Edit") { edit = entry }.buttonStyle(PromptButtonStyle(.secondary, .card))
                        }
                        Button { removing = entry } label: { Image(systemName: "trash") }
                            .buttonStyle(IconButtonStyle(size: 24)).help("Remove server")
                    }
                    .padding(14).workspacePanel()
                }
                Label("Changes apply to new or restarted local sessions. Restart a running agent to revoke its current connection.", systemImage: "arrow.clockwise")
                    .fixedSize(horizontal: false, vertical: true)
                Label("Servers you installed directly in an agent stay in its own settings. Check its MCP panel to see both lists.", systemImage: "puzzlepiece.extension")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout).foregroundStyle(WorkspaceStyle.text)
            .padding(.horizontal, 22).padding(.vertical, 16)
        }
        .sheet(item: $edit) { entry in
            SharedMCPEditor(entry: entry, projects: store.groups.filter { !$0.isRemote }, catalog: catalog)
        }
        .alert("Remove \(removing?.name ?? "server")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) {
                guard let removing else { return }
                do { try catalog.remove(removing.id); error = nil } catch { self.error = error.localizedDescription }
            }
        } message: { Text("New sessions will no longer receive this shared server.") }
    }
}

private struct SharedMCPEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var entry: SharedMCPServer
    let projects: [TabGroup]
    @ObservedObject var catalog: SharedMCP
    @State private var failure: String?

    var body: some View {
        let existing = catalog.servers.contains { $0.id == entry.id }
        let review = entry.needsReview == true
        let issue = catalog.conflict(entry)
        VStack(spacing: 0) {
            HStack {
                Text(review ? "Review shared MCP server" : existing ? "Edit shared MCP server" : "Add shared MCP server").font(.title3.bold())
                Spacer()
            }.padding(.horizontal, 20).padding(.top, 18)
            Form {
                if review {
                    Text("This definition is unverified. Check the complete command or URL, the agents and all project grants before enabling it.")
                        .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                Section("Connection") {
                    TextField("Name", text: $entry.name, prompt: Text("issue-tracker"))
                    Picker("Transport", selection: $entry.transport) {
                        Text("Command").tag(SharedMCPServer.Transport.stdio)
                        Text("HTTP").tag(SharedMCPServer.Transport.http)
                    }.pickerStyle(.segmented)
                    if entry.transport == .stdio {
                        TextField("Executable", text: $entry.target, prompt: Text("npx or an absolute path"))
                        TextField("Arguments", text: Binding(get: { entry.arguments.joined(separator: "\n") }, set: {
                            entry.arguments = $0.components(separatedBy: "\n")
                        }), prompt: Text("One argument per line"), axis: .vertical).lineLimit(2...5).font(.body.monospaced())
                        Text("New sessions can run this program with your local permissions. Use a trusted executable. Arguments are saved as plain text, so leave out secrets.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else {
                        TextField("Server URL", text: $entry.target, prompt: Text("https://example.com/mcp"))
                        TextField("Bearer token variable", text: $entry.tokenVariable, prompt: Text("Optional, e.g. SERVICE_TOKEN"))
                        Text("Enter only a variable name. Export it in your login shell to supply the token.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.onChange(of: entry.transport) { _, _ in
                    entry.target = ""; entry.arguments = []; entry.tokenVariable = ""
                }
                Section("Allowed agents") {
                    HStack {
                        ForEach(SharedMCPServer.providers) { provider in
                            Toggle(provider.label, isOn: member(provider, in: $entry.agents))
                            Spacer()
                        }
                    }.toggleStyle(.checkbox)
                }
                Section("Local projects") {
                    Toggle("All current and future local projects", isOn: $entry.allProjects)
                    if !entry.allProjects {
                        if projects.isEmpty { Text("Create a local project to grant individual access.").foregroundStyle(.secondary) }
                        ForEach(projects) { project in
                            Toggle(isOn: member(project.id, in: $entry.projects)) {
                                VStack(alignment: .leading) {
                                    Text(project.name)
                                    if let folder = project.directory {
                                        Text(folder).font(.caption).foregroundStyle(.secondary).truncationMode(.middle).lineLimit(1)
                                    }
                                }
                            }.toggleStyle(.checkbox)
                        }
                    }
                }
            }
            .formStyle(.grouped).scrollContentBackground(.hidden)
            Divider()
            HStack {
                Text(failure ?? issue ?? "Appears as \(entry.identifier)").font(.caption)
                    .foregroundStyle(failure == nil ? WorkspaceStyle.muted : WorkspaceStyle.red)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(review ? "Enable server" : existing ? "Save" : "Add server") {
                    var updated = entry
                    updated.arguments.removeAll(where: \.isEmpty)
                    if review { updated.needsReview = nil; updated.enabled = true }
                    do { try catalog.save(updated); dismiss() } catch { failure = error.localizedDescription }
                }.disabled(issue != nil)
            }.padding(16)
        }.frame(width: 535, height: 576).sheetSurface()
    }

    private func member<T: Hashable>(_ value: T, in set: Binding<Set<T>>) -> Binding<Bool> {
        Binding(get: { set.wrappedValue.contains(value) }, set: {
            if $0 { set.wrappedValue.insert(value) } else { set.wrappedValue.remove(value) }
        })
    }
}
