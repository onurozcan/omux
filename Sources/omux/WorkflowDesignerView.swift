import SwiftUI

struct WorkflowDesignerView: View {
    @Environment(\.dismiss) private var dismiss
    let group: TabGroup
    let onCreate: (Flow) -> Void
    @State private var template: CreativeTemplate?
    @State private var brief: String
    @State private var writer: FlowAgent
    @State private var generated: FlowBlueprint?
    @State private var busy = false
    @State private var issue: String?
    @State private var countOverride: Int?
    @State private var drafts: [String: String] = [:]
    private let initialBrief: String
    private typealias Style = WorkspaceStyle

    init(group: TabGroup, draft: String = "", onCreate: @escaping (Flow) -> Void) {
        self.group = group
        self.onCreate = onCreate
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        initialBrief = text
        let selection = text.isEmpty ? CreativeTemplate.campaign : CreativeTemplate.suggest(for: text)
        _template = State(initialValue: selection)
        _brief = State(initialValue: text.isEmpty ? selection?.example ?? "" : text)
        _writer = State(initialValue: group.provider == .claude ? .claude : .codex)
    }

    private var count: Int { countOverride ?? template?.count(in: brief) ?? 1 }
    private var plan: FlowBlueprint? { template?.plan(count: count) ?? generated }
    private var trimmed: String { brief.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("New workflow").font(.system(size: 17, weight: .semibold))
                Spacer()
                Label(group.name, systemImage: "folder").lineLimit(1).foregroundStyle(Style.muted)
            }.padding(.horizontal, 22).frame(height: 57)
            Divider()
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    option(nil)
                    Text("TEMPLATES").font(.system(size: 10, weight: .semibold)).tracking(0.8)
                        .foregroundStyle(Style.muted).padding(.leading, 10).padding(.top, 17).padding(.bottom, 5)
                    ForEach(CreativeTemplate.allCases) { item in option(item) }
                    Spacer()
                    Label("Editable on the canvas", systemImage: "point.3.connected.trianglepath.dotted")
                        .font(.system(size: 11)).foregroundStyle(Style.muted).padding(10)
                }.padding(12).frame(width: 201).background(Style.navigation).disabled(busy)
                Divider()
                editor.padding(.horizontal, 21).padding(.vertical, 16)
            }
            Divider()
            HStack(spacing: 10) {
                Text(busy ? "Planning with \(writer.rawValue)…" : "Tasks stay in Backlog until you queue them.")
                    .font(.system(size: 11)).foregroundStyle(Style.muted)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(WorkspaceButton())
                if let plan {
                    Button("Create workflow") {
                        do {
                            let flow = try build(plan)
                            dismiss()
                            onCreate(flow)
                        } catch { issue = error.localizedDescription }
                    }.buttonStyle(WorkspaceButton(primary: true)).disabled(trimmed.isEmpty || busy)
                } else {
                    Button("Generate plan") { generate() }.buttonStyle(WorkspaceButton(primary: true)).disabled(trimmed.isEmpty || busy)
                }
            }.padding(.horizontal, 20).frame(height: 60)
        }.font(.system(size: 12)).foregroundStyle(Style.ink).controlSize(.regular)
            .frame(width: 754, height: 556).background(Style.background)
    }

    private func option(_ item: CreativeTemplate?) -> some View {
        let active = template == item
        return Button {
            guard !active else { return }
            drafts[template?.rawValue ?? ""] = brief
            template = item
            brief = drafts[item?.rawValue ?? ""] ?? (initialBrief.isEmpty ? item?.example ?? "" : initialBrief)
            generated = nil
            issue = nil
            countOverride = nil
        } label: {
            HStack(spacing: 9) {
                Image(systemName: item?.icon ?? "sparkles").frame(width: 16)
                Text(item?.rawValue ?? "From a brief").fontWeight(active ? .semibold : .medium)
            }.padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 35, alignment: .leading)
                .foregroundStyle(active ? Style.accent : Style.text)
                .background(active ? Style.accent.opacity(0.11) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(template == .teaser ? "Spoken copy" : "Creative brief").fontWeight(.semibold)
                Spacer()
                if template == .teaser {
                    Label("On this Mac", systemImage: "desktopcomputer").foregroundStyle(Style.accent)
                } else {
                    Picker(template == nil ? "Planner & writer" : "Writer", selection: $writer) {
                        Text("Claude").tag(FlowAgent.claude)
                        Text("Codex").tag(FlowAgent.codex)
                    }.fixedSize().controlSize(.small).disabled(busy)
                        .onChange(of: writer) { _, _ in generated = nil; issue = nil }
                }
            }
            TextField("Describe your goal, audience, format and constraints…", text: $brief, axis: .vertical)
                .lineLimit(3...4).textFieldStyle(.plain).font(.system(size: 13)).padding(12)
                .background(Style.well, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Style.stroke))
                .disabled(busy).onChange(of: brief) { _, _ in generated = nil; issue = nil; countOverride = nil }
            if let issue {
                Text(issue).lineLimit(3).foregroundStyle(Style.red).textSelection(.enabled).help(issue)
            }
            if let plan {
                HStack {
                    Text(plan.title).fontWeight(.semibold).lineLimit(1)
                    Text("· \(plan.steps.count) tasks").foregroundStyle(Style.muted)
                    Spacer()
                    if let unit = template?.unit {
                        Stepper("\(count) \(unit.lowercased())s", value: Binding(get: { count }, set: { countOverride = $0 }), in: 1...100)
                            .fixedSize().controlSize(.small)
                    } else if template == nil {
                        Button("Regenerate") { generate() }.controlSize(.small).disabled(busy)
                    }
                }
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(plan.steps.indices, id: \.self) { i in
                            let step = plan.steps[i]
                            HStack(spacing: 10) {
                                Text("\(i + 1)").monospacedDigit().foregroundStyle(Style.faint).frame(width: 17, alignment: .trailing)
                                Image(systemName: step.kind.icon).foregroundStyle(step.kind.tint).frame(width: 17)
                                Text(step.name).lineLimit(1)
                                Spacer()
                                Text(step.kind.rawValue).foregroundStyle(Style.muted).font(.system(size: 11))
                            }.padding(.horizontal, 12).frame(height: 32).help(step.instructions)
                            if i + 1 < plan.steps.count { Divider().padding(.leading, 66) }
                        }
                    }
                }.background(Style.paper, in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(Style.hairline))
                    .id(template)
                if plan.steps.contains(where: { $0.kind == .video }) {
                    Text("Portrait clips use FFmpeg on this Mac. You can change the renderer on the canvas.")
                        .font(.system(size: 11)).foregroundStyle(Style.muted)
                }
            } else {
                Spacer()
                VStack(spacing: 12) {
                    if busy { ProgressView().controlSize(.small) }
                    else { Image(systemName: "sparkles").font(.system(size: 23)).foregroundStyle(Style.accent) }
                    Text("Plan with \(writer.rawValue)").font(.system(size: 15, weight: .semibold))
                    Text("Generate plan sends your brief to your signed-in CLI. Preview the tasks and approvals before creating the workflow.")
                        .foregroundStyle(Style.muted).multilineTextAlignment(.center).lineSpacing(3).frame(maxWidth: 330)
                }.frame(maxWidth: .infinity)
                Spacer()
            }
        }
    }

    private func build(_ plan: FlowBlueprint) throws -> Flow {
        guard let root = group.workflowRoot else { throw FlowProblem("Select a local project folder.") }
        return try plan.build(brief: trimmed, project: group.id, root: root, writer: writer)
    }

    private func generate() {
        let text = trimmed, provider = writer
        busy = true
        generated = nil
        issue = nil
        Task {
            defer { busy = false }
            do {
                let plan = try await Task.detached(priority: .userInitiated) {
                    try FlowBlueprint.design(text, with: provider)
                }.value
                _ = try build(plan)
                generated = plan
            } catch { issue = error.localizedDescription }
        }
    }
}
