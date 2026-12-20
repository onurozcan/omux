import SwiftUI

/// Render each appearance once, off the main thread. Resizing only scales the cached bitmap.
private struct WorkspaceWave: View {
    @Environment(\.colorScheme) private var scheme
    @State private var image: CGImage?

    var body: some View {
        Color.clear.overlay {
            if let image { Image(decorative: image, scale: 2).resizable() }
        }
        .task(id: scheme) {
            let dark = scheme == .dark
            let result = await Task.detached(priority: .userInitiated) { dark ? WaveImage.night : WaveImage.day }.value
            if !Task.isCancelled { image = result }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

private enum WaveImage {
    static let day = render(dark: false)
    static let night = render(dark: true)

    private static func render(dark: Bool) -> CGImage? {
        let width = 860.0, height = 148.0, span = width * 1.12
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: Int(width * 2), height: 520, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: 520)
        ctx.scaleBy(x: 2, y: -2)
        ctx.setBlendMode(dark ? .screen : .normal)
        let palette: [(Double, Double, Double)] = dark
            ? [(26,239,173), (92,255,213), (40,196,230), (136,135,250), (190,153,254)]
            : [(5,189,137), (15,197,163), (40,174,206), (118,115,235), (159,109,238)]
        func color(_ u: Double, _ alpha: Double) -> CGColor {
            let v = min(3.999, max(0, u * 4)), i = Int(v), t = v - Double(i)
            let a = palette[i], b = palette[i + 1]
            func mix(_ x: Double, _ y: Double) -> Double { (x + t * (y - x)) / 255 }
            return CGColor(srgbRed: mix(a.0, b.0), green: mix(a.1, b.1), blue: mix(a.2, b.2), alpha: alpha)
        }
        func glow(_ x: Double, _ y: Double, _ radius: Double, _ hue: Double, _ alpha: Double) {
            let center = CGPoint(x: x * span, y: y * height)
            let colors = [color(hue, alpha), color(hue, 0)]
            if let g = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil) {
                ctx.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius * height, options: [])
            }
        }
        glow(0.44, 0.8, 1.69, 0.25, dark ? 0.115 : 0.15)
        glow(0.68, 0.53, 1.44, 0.5, 0.115)
        glow(0.88, 0.48, 1.74, 1, dark ? 0.195 : 0.17)
        var seed = 311
        func random() -> Double {
            seed = seed * 16807 % 2147483647
            return Double(seed) / 2147483647
        }
        func y(_ u: Double, _ t: Double, _ k: Double) -> Double {
            let bend = 0.59 + 0.25 * cos(u * 3.63 * .pi - 1.39 + t * 1.12)
            let roll = 0.37 * t * sin(3.1 * .pi * u + 0.28 + k * 0.31) + 0.11 * sin(4.1 * t + u * 12 + k * 0.42)
            return height * (bend + roll + 0.15 * cos(8 * u + 1.24) + 0.36 * (1 - u) * exp(-u * 5) + k * 0.038)
        }
        for _ in 0..<1100 {
            let u = random(), v = random()
            ctx.setFillColor(color(u, 0.46 * random() * min(1, u * 2.1)))
            ctx.fill(CGRect(x: u * span, y: v * height * 1.37, width: 0.3 + random(), height: 0.3 + random()))
        }
        for k in [-1.0, 0, 1] {
            for i in 0...42 {
                let t = Double(i) / 21 - 1
                let colors = (0...6).map { j -> CGColor in
                    let u = Double(j) / 6
                    let a = (k == 0 ? 0.21 : 0.063) * (0.42 + cos(t * 1.35) * 0.72) * min(1, u * 2.55)
                    return color((u - 0.26) * 1.36 + (k * 0.37 + t * 0.08) * 0.18, a)
                }
                guard let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil) else { continue }
                ctx.saveGState()
                ctx.setLineWidth(i.isMultiple(of: 7) ? 0.89 : 0.57)
                ctx.move(to: CGPoint(x: 0, y: y(0, t, k)))
                for j in 1...158 {
                    let u = Double(j) / 158
                    ctx.addLine(to: CGPoint(x: span * u, y: y(u, t, k)))
                }
                ctx.replacePathWithStrokedPath()
                ctx.clip()
                ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: span, y: 0), options: [])
                ctx.restoreGState()
            }
        }
        for i in 0..<64 {
            let t = Double(i) / 31.5 - 1
            for j in 0..<195 {
                let u = (Double(j) + Double(i) * 0.09) / 194, d = random()
                let tau = t + (random() - 0.5) * (d > 0.87 ? 0.5 : 0.025)
                let a = min(1, max(0, (u - 0.08) * 3.2)) * (0.23 + d * 0.7) * (0.94 - abs(t) * 0.5)
                let r = (0.3 + pow(d, 3) * 1.2) * 0.7
                ctx.setFillColor(color((u - 0.28) * 1.54 + 0.11 * t, a))
                ctx.fillEllipse(in: CGRect(x: u * span - r, y: y(u, tau, 0.04) + 1 - random() * 2 - r, width: r * 2, height: r * 2))
            }
        }
        ctx.setBlendMode(.destinationIn)
        let fade = [0.0, 0.07, 1, 1].map { color(0, $0) }
        if let g = CGGradient(colorsSpace: space, colors: fade as CFArray, locations: [0, 0.16, 0.46, 1]) {
            ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: width, y: 0), options: [])
        }
        return ctx.makeImage()
    }
}

struct WorkspaceHero: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var rail = RailState.shared
    @ObservedObject private var hub = FlowHub.shared
    let project: TabGroup?
    let width: CGFloat
    let inset: CGFloat

    var body: some View {
        let sessions = (project?.tabs ?? store.groups.flatMap(\.tabs)).compactMap { store.runtime[$0.id] }
        let active = sessions.lazy.filter { $0.statusState == .working }.count
        let waiting = sessions.lazy.filter(\.needsDecision).count + hub.flows.reduce(0) {
            $0 + (project == nil || $1.project == project?.id ? $1.steps.lazy.filter { $0.phase.needsDecision }.count : 0)
        }
        let height = min(160, max(110, (width + 2 * inset) * 0.145))
        let title = min(42, max(25, height * 0.26))
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                Text(project?.name ?? "What’s next, \(WorkspaceStyle.name)?")
                    .font(.system(size: title, weight: .semibold)).tracking(-title * 0.049)
                    .lineLimit(1).minimumScaleFactor(0.72).foregroundStyle(WorkspaceStyle.ink)
                Text("\(active) active \(active == 1 ? "session" : "sessions") · " +
                     (waiting == 0 ? "No decisions waiting" : "\(waiting) \(waiting == 1 ? "decision" : "decisions") waiting"))
                    .font(.system(size: min(15, height * 0.115))).foregroundStyle(WorkspaceStyle.muted)
            }.frame(height: height)
            if let group = project ?? store.workspaceGroup {
                WorkspaceComposer(group: group, global: project == nil).id(group.id)
            } else {
                Button("Open a folder to start", systemImage: "folder.badge.plus") { store.openFolderPanel() }
                    .buttonStyle(WorkspaceButton(primary: true))
            }
        }.frame(width: width, alignment: .leading)
        .background(alignment: .topTrailing) {
            WorkspaceWave().frame(width: (width + inset * 2) * (width < 480 ? 0.55 : 0.745), height: height * 1.75)
                .mask(LinearGradient(stops: [.init(color: .black, location: 0.60), .init(color: .clear, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
                .offset(x: inset)
        }
    }
}

struct WorkspaceComposer: View {
    @EnvironmentObject var store: Store
    let group: TabGroup
    let global: Bool
    @State private var draft = ""
    @State private var choice: FlowAgent?
    @State private var tools: AgentSection?
    @State private var session: SessionProvider?
    @State private var notice: String?
    @State private var template: UUID?
    @State private var designing = false
    @State private var files: [String] = []
    @State private var index = 0
    @State private var dismissed = false
    @FocusState private var focused: Bool

    private var token: String {
        guard let space = draft.lastIndex(where: \.isWhitespace) else { return draft }
        return String(draft[draft.index(after: space)...])
    }
    private var templates: [Flow] {
        FlowHub.shared.flows.filter { $0.project == group.id && !$0.steps.isEmpty && $0.steps.count <= 100 }
    }
    private var current: Flow? {
        guard let template else { return nil }
        return templates.first { $0.id == template }
    }
    private var agents: [FlowAgent] { choice.map { [$0] } ?? WorkspacePlan.mentions(draft) }
    private var teamName: String {
        if let session { return session.label }
        if let current { return current.name }
        if let command = WorkspacePlan.Command(draft), command == .review || command == .test, agents.isEmpty { return "Codex" }
        if agents.count == 1 { return agents[0].rawValue }
        return agents.isEmpty ? "Auto team" : "\(agents.count) agents"
    }
    private var options: [String] {
        if dismissed || !focused { return [] }
        if token.hasPrefix("/") && token == draft {
            let commands = WorkspacePlan.Command.allCases.map(\.rawValue)
            let tools = group.isRemote ? [] : AgentSection.allCases.map { "/" + $0.rawValue }
            return (commands + tools).filter { $0.hasPrefix(token.lowercased()) }
        }
        guard token.hasPrefix("@") else { return [] }
        let providers = FlowAgent.allCases.map { "@" + $0.rawValue }.filter { $0.lowercased().hasPrefix(token.lowercased()) }
        return providers + files.map { "@" + $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Describe a task, mention @files or @agents, or type /", text: $draft, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 16.5)).tracking(-0.24)
                .foregroundStyle(WorkspaceStyle.ink).lineLimit(2...6).focused($focused)
                .padding(.horizontal, 4).padding(.vertical, 4)
                .onKeyPress(.downArrow) { move(1) }.onKeyPress(.upArrow) { move(-1) }
                .onKeyPress(.escape) { if options.isEmpty { return .ignored }; dismissed = true; return .handled }
                .onKeyPress(.tab) { accept() ? .handled : .ignored }
                .onSubmit { if !accept() { plan() } }
                .onChange(of: draft) { _, value in
                    HomeState.shared.drafts[group.id] = value
                    dismissed = false
                    index = 0
                    files = []
                }
                .task(id: token.hasPrefix("@") ? token : "") {
                    let word = token
                    guard word.hasPrefix("@"), let root = group.workflowRoot else { return }
                    let catalog = FileIndex.shared(for: root)
                    try? await Task.sleep(for: .milliseconds(120))
                    guard !Task.isCancelled else { return }
                    let result = await Task.detached(priority: .userInitiated) {
                        catalog.search(String(word.dropFirst()), limit: 5)
                    }.value
                    if !Task.isCancelled { files = result }
                }
            if !options.isEmpty {
                ForEach(Array(options.enumerated()), id: \.offset) { n, value in
                    Button { index = n; _ = accept() } label: {
                        Text(value).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 7).frame(height: 23)
                            .background(.primary.opacity(index == n ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 6))
                    }.buttonStyle(.plain)
                }
            }
            if let notice { Text(notice).font(.caption).foregroundStyle(WorkspaceStyle.amber) }
            if group.workflowRoot == nil && session == nil {
                Text("Plans need a local project folder. You can still open a session here.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { pickers.fixedSize(); Spacer(minLength: 6); submit }
                VStack(alignment: .trailing, spacing: 8) { HStack { pickers; Spacer(minLength: 0) }; submit }
            }.environment(\.composeStyle, "review")
        }
        .padding(15)
        .background(WorkspaceStyle.paper, in: RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(WorkspaceStyle.stroke))
        .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(
            LinearGradient(colors: [WorkspaceStyle.mint, .clear, WorkspaceStyle.ice, WorkspaceStyle.violet],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .opacity(focused ? 0.9 : 0.44), lineWidth: 1))
        .shadow(color: WorkspaceStyle.mint.opacity(0.05), radius: 16, y: 9)
        .onAppear {
            draft = HomeState.shared.drafts[group.id] ?? ""
            if let provider = HomeState.shared.draftProviders[group.id] { selectSession(provider) }
        }
        .onChange(of: session) { _, provider in HomeState.shared.draftProviders[group.id] = provider }
        .sheet(isPresented: $designing) {
            WorkflowDesignerView(group: group, draft: draft) { flow in
                HomeState.shared.drafts[group.id] = nil
                store.presentPlan(flow)
            }
        }
        .popover(item: $tools) { section in
            AgentTools(project: group.workflowRoot ?? NSHomeDirectory(), tabID: nil,
                       provider: session ?? (choice == .gemini ? .gemini : choice == .codex ? .codex : choice == nil && group.provider.isAgent ? group.provider : .claude),
                       section: section) { provider, skill in
                selectSession(provider)
                draft = skill + " " + draft
                focused = true
            } manage: { provider, overview in
                openSession(provider, section: overview.kind)
            }
        }
    }

    @ViewBuilder private var pickers: some View {
        Menu {
            Button("Mention a file…") { append("@") }
            Button("Add notes file") { append("@" + ProjectNotes.fileName + " ") }
            Button("Open project notes") { store.browse(.notes, in: group) }
            Divider()
            Button("Review changes") { append("/review Review the current working tree and flag regressions.") }
            Button("Investigate a test") { append("/test Investigate the failing test ") }
        } label: {
            Image(systemName: "plus").font(.system(size: 13)).foregroundStyle(WorkspaceStyle.text)
                .frame(width: 29, height: 29).background(WorkspaceStyle.well, in: Circle())
                .overlay(Circle().strokeBorder(WorkspaceStyle.hairline))
        }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        if global {
            Menu {
                ForEach(store.groups) { item in
                    Button(item.name) { RailState.shared.shownGroupID = item.id }
                }
                Divider()
                Button("Open folder…") { store.openFolderPanel() }
            } label: { picker(group.name) { WorkspaceProjectIcon(group: group, size: 16) } }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).frame(maxWidth: 128)
        }
        Menu {
            Section("Open a session with this draft") {
                Button("Claude Code") { selectSession(.claude) }
                Button("Codex") { selectSession(.codex) }
                if !group.isRemote { Button("Gemini") { selectSession(.gemini) } }
            }
            Divider()
            if group.workflowRoot != nil {
                Button("From a brief or template…") { designing = true }
            }
            Button("Auto team · Plan, implement, review") { choice = nil; template = nil; session = nil }
            ForEach(FlowAgent.allCases, id: \.self) { item in
                Button("Plan with " + item.rawValue) { choice = item; template = nil; session = nil }
            }
            if !templates.isEmpty {
                Section("Reuse a workflow") {
                    ForEach(templates) { flow in
                        Button(flow.name) { template = flow.id; choice = nil; session = nil }
                    }
                }
            }
        } label: {
            picker(teamName) {
                HStack(spacing: -4) {
                    ForEach(Array(team.prefix(3).enumerated()), id: \.offset) { _, agent in
                        WorkspaceEmblem(agent: agent, size: 19)
                    }
                }
            }
        }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).frame(maxWidth: 150)
            .help("Open a session, choose a workflow, or mention @agents to set the team in order.")
        if group.workflowRoot != nil {
            Button { tools = .skills } label: {
                Image(systemName: "puzzlepiece.extension").font(.system(size: 14)).foregroundStyle(WorkspaceStyle.muted)
                    .frame(width: 27, height: 29)
            }.buttonStyle(.plain).help("Permissions, skills, plugins, MCP servers, hooks and agents")
                .accessibilityLabel("Agent tools")
        }
    }

    private var team: [FlowAgent] {
        if let current { return current.steps.map(\.agent) }
        if !agents.isEmpty { return agents }
        if let command = WorkspacePlan.Command(draft), command == .review || command == .test { return [.codex] }
        return WorkspacePlan.defaultTeam
    }

    private func picker<Icon: View>(_ name: String, @ViewBuilder icon: () -> Icon) -> some View {
        HStack(spacing: 6) {
            icon()
            Text(name).font(.system(size: 12, weight: .medium)).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 9)).foregroundStyle(WorkspaceStyle.muted)
        }.foregroundStyle(WorkspaceStyle.text).padding(.horizontal, 8).frame(height: 29)
            .background(WorkspaceStyle.well, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(WorkspaceStyle.hairline))
    }

    private var submit: some View {
        Button(action: plan) {
            HStack(spacing: 7) { Text(session == nil ? "Plan task" : "Open session"); Image(systemName: "arrow.right") }
        }.buttonStyle(WorkspaceButton(primary: true)).fixedSize()
            .help(session == nil ? "Create an editable plan in Backlog" : "Open a new session with the unsent draft")
            .disabled(session == nil && (group.workflowRoot == nil || emptyBrief))
    }

    private var emptyBrief: Bool {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || WorkspacePlan.Command(rawValue: text.lowercased()) != nil
    }

    private func append(_ text: String) {
        draft += (draft.isEmpty || draft.last?.isWhitespace == true ? "" : " ") + text
        focused = true
    }
    private func move(_ delta: Int) -> KeyPress.Result {
        guard !options.isEmpty else { return .ignored }
        index = min(max(0, index + delta), options.count - 1)
        return .handled
    }
    private func accept() -> Bool {
        guard options.indices.contains(index) else { return false }
        let value = options[index]
        if let section = AgentSection.command(value) {
            draft = ""
            tools = section
        } else if value == WorkspacePlan.Command.workflow.rawValue {
            draft = ""
            HomeState.shared.drafts[group.id] = nil
            store.browse(.workflows, in: group)
        } else {
            draft = String(draft.dropLast(token.count)) + value + " "
            if FlowAgent.allCases.contains(where: { "@" + $0.rawValue == value }) { choice = nil; template = nil; session = nil }
            focused = true
        }
        return true
    }
    private func selectSession(_ provider: SessionProvider) {
        session = provider
        template = nil
        choice = provider == .gemini ? .gemini : provider == .codex ? .codex : .claude
    }

    private func openSession(_ provider: SessionProvider, section: String? = nil) {
        guard store.groups.contains(where: { $0.id == group.id }) else { return }
        let request = WorkspaceSessionDraft(group: group.id, provider: provider, text: draft, section: section)
        guard let id = store.newTab(in: group.id, command: provider.command) else {
            if store.newWorktreeGroupID == group.id { store.newWorktreeDraft = request }
            else { notice = "Your draft is saved here until the session opens." }
            return
        }
        request.apply(to: id, in: store)
    }

    private func plan() {
        if !group.isRemote, let section = AgentSection.command(draft) { draft = ""; tools = section; return }
        if let session { openSession(session); return }
        guard let flow = WorkspacePlan.make(draft, in: group, agents: agents, template: current) else { return }
        HomeState.shared.drafts[group.id] = nil
        store.presentPlan(flow)
    }
}

struct WorkspaceSessionDraft {
    let group: UUID
    let provider: SessionProvider
    let text: String
    let section: String?

    @MainActor func apply(to id: UUID, in store: Store) {
        guard let tab = store.tab(id), let project = store.group(containing: id), project.id == group,
              tab.resolvedProvider(in: project) == provider else { return }
        store.composerSessions.insert(id)
        if !project.isRemote { ComposeDrafts.pendingSection[id] = section }
        ComposeDrafts.text[id] = text
        ComposeDrafts.save()
        if (HomeState.shared.drafts[group] ?? "") == text {
            HomeState.shared.drafts[group] = nil
            HomeState.shared.draftProviders[group] = nil
        }
    }
}
