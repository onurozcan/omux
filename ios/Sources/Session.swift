import OmuxRemote
import SwiftUI

/// A session: its chat, what it asks, and the box to write to it.
struct SessionScreen: View {
    let id: UUID
    @Environment(Remote.self) private var remote

    var body: some View {
        let session = remote.session(id)
        VStack(spacing: 8) {
            ZStack {
                ChatPageView(page: remote.page).opacity(remote.page.shown == id ? 1 : 0)
                if remote.page.shown != id { Patience() }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if let session {
                if let card = session.card {
                    // A long one scrolls, so the chat keeps some room.
                    ViewThatFits(in: .vertical) {
                        CardView(session: session, card: card)
                        ScrollView { CardView(session: session, card: card) }.scrollBounceBehavior(.basedOnSize)
                    }
                    .frame(maxHeight: 400).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                MessageBox(session: session).padding(.horizontal, 12).padding(.bottom, 6)
            }
        }
        .movesWith(remote)
        .background(Look.background)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    HStack(spacing: 6) {
                        if let colour = session?.state.colour { Circle().fill(colour).frame(width: 8, height: 8) }
                        Text(session?.name ?? "").font(.callout.weight(.semibold)).foregroundStyle(Look.ink).lineLimit(1)
                    }
                    Text(remote.isHere ? place(session) : "Not connected").font(.caption).foregroundStyle(remote.isHere ? Look.muted : Look.amber).lineLimit(1)
                }.accessibilityElement(children: .combine)
            }
        }
        .onAppear { remote.look(id) }
        .onDisappear { if remote.looking == id, !remote.path.contains(id) { remote.look(nil) } }
    }

    private func place(_ session: RemoteSession?) -> String {
        [session.flatMap { remote.project($0.project)?.name }, session?.branch].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Turns only when something takes longer than a blink: before that it would only flash.
private struct Patience: View {
    @State private var late = false
    var body: some View {
        ProgressView().opacity(late ? 1 : 0).task { do { try await Task.sleep(for: .milliseconds(400)); late = true } catch {} }
    }
}

private struct MessageBox: View {
    let session: RemoteSession
    @Environment(Remote.self) private var remote
    @State private var busy = false
    @State private var problem: String?
    @State private var arrived = 0
    @FocusState private var focused: Bool

    private var text: Binding<String> { Binding(get: { remote.drafts[session.id] ?? "" }, set: { remote.drafts[session.id] = $0.isEmpty ? nil : $0 }) }
    private var isEmpty: Bool { text.wrappedValue.allSatisfy(\.isWhitespace) }
    private var agent: String { remote.home?.agents.first { $0.id == session.agent }?.name ?? "the agent" }

    private var hint: String {
        session.card != nil && session.card?.kind != .elsewhere ? "Answer above, or write a message" : session.state == .working ? "Add to what it’s doing" : "Message \(agent)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let sent = session.sent, !busy {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("On its way: \(sent)").lineLimit(1) }.font(.footnote).foregroundStyle(Look.muted).padding(.horizontal, 4)
            }
            if let problem = problem ?? session.problem { Trouble(text: problem).padding(.horizontal, 4) }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(hint, text: text, axis: .vertical).lineLimit(1...7).font(.callout).focused($focused).padding(.vertical, 8)
                if session.state == .working, isEmpty {
                    round("stop.fill", "Stop", Look.ink, Look.hover) { act(.stop(session: session.id)) }
                } else {
                    round("arrow.up", "Send", isEmpty ? Look.muted : Look.onAccent, isEmpty ? Look.hover : Look.accent) { act(.send(session: session.id, text: text.wrappedValue)) }.disabled(isEmpty)
                }
            }
            .padding(.leading, 15).padding(.trailing, 7).padding(.vertical, 6).card(22)
            .contentShape(Rectangle()).onTapGesture { focused = true }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: arrived)
        .onChange(of: text.wrappedValue) { _, _ in if !busy { problem = nil } }
    }

    private func round(_ symbol: String, _ name: String, _ colour: Color, _ ground: Color, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Group { if busy { ProgressView().controlSize(.small) } else { Image(systemName: symbol).font(.subheadline.weight(.bold)).foregroundStyle(colour) } }
                .frame(width: 34, height: 34).background(ground, in: Circle()).padding(1).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(name).disabled(busy || !remote.isHere)
    }

    private func act(_ request: RemoteRequest) {
        busy = true
        problem = nil
        Task {
            let answer = await remote.ask(request)
            problem = answer.problem
            // What didn't arrive stays in the box.
            if answer.problem == nil, case .send(_, let sent) = request {
                arrived += 1
                if remote.drafts[session.id] == sent { remote.drafts[session.id] = nil }
            }
            busy = false
        }
    }
}

// MARK: - New session

struct NewSession: View {
    let first: UUID?
    @Environment(Remote.self) private var remote
    @Environment(\.dismiss) private var dismiss
    @AppStorage("project") private var last = ""
    @State private var project: UUID?
    @State private var agent = ""
    @State private var branch = false
    @State private var busy = false
    @State private var problem: String?
    @FocusState private var focused: Bool

    /// The project last written for, else the one where something happened last.
    static func first(in home: RemoteHome, last: String) -> RemoteProject? {
        home.projects.first { $0.id.uuidString == last } ?? (home.needs + home.working + home.recent).lazy.compactMap { id in home.sessions.first { $0.id == id } }.first.flatMap { session in
            home.projects.first { $0.id == session.project }
        } ?? home.projects.first
    }

    var body: some View {
        let chosen = project.flatMap(remote.project)
        // Only Claude Code is told by omux. The others keep to their own settings.
        let (asks, unasked) = agent == "claude" ? Self.asks(chosen) : ("As set in \(remote.home?.agents.first { $0.id == agent }?.name ?? "the agent")", false)
        // Kept when the sheet is closed without starting.
        let words = Binding(get: { remote.starting }, set: { remote.starting = $0 })
        VStack(alignment: .leading, spacing: 14) {
            ScrollViewReader { scroll in
                ScrollView(.horizontal) {
                    HStack(spacing: 8) { ForEach(remote.home?.projects ?? []) { chip($0).id($0.id) } }.padding(.horizontal, 18)
                }.scrollIndicators(.hidden).padding(.horizontal, -18).onAppear { scroll.scrollTo(project ?? first, anchor: .center) }
            }
            TextField("What should it do?", text: words, axis: .vertical).lineLimit(3...9).font(.body).foregroundStyle(Look.ink).focused($focused)
                .frame(minHeight: 72, alignment: .topLeading)
            if let problem { Trouble(text: problem) }
            VStack(spacing: 0) {
                setting("Agent") {
                    Menu {
                        Picker("Agent", selection: $agent) { ForEach(remote.home?.agents ?? []) { Text($0.name).tag($0.id) } }
                    } label: {
                        HStack(spacing: 6) {
                            AgentMark(agent: agent)
                            Text(remote.home?.agents.first { $0.id == agent }?.name ?? "")
                            Image(systemName: "chevron.up.chevron.down").font(.caption2)
                        }.font(.subheadline).foregroundStyle(Look.muted)
                    }
                }
                if chosen?.canBranch == true { Hairline(inset: 14); setting("On its own branch") { Toggle("On its own branch", isOn: $branch).labelsHidden().tint(Look.accent) } }
                Hairline(inset: 14)
                setting("Before it changes something") { Text(asks).font(.subheadline).foregroundStyle(unasked ? Look.amber : Look.muted) }
            }.background(Look.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            HStack {
                if unasked { Text("That is set on your Mac.").font(.footnote).foregroundStyle(Look.muted) }
                Spacer()
                Button { start() } label: { if busy { ProgressView().tint(Look.onAccent) } else { Text("Start") } }
                    .buttonStyle(ChoiceStyle(main: true)).frame(width: 128).disabled(busy || !remote.isHere || chosen == nil || agent.isEmpty || remote.starting.allSatisfy(\.isWhitespace))
            }
        }
        .padding(.horizontal, 18).padding(.top, 26).frame(maxHeight: .infinity, alignment: .top)
        .onAppear {
            if project == nil, let home = remote.home { choose(first.flatMap(remote.project) ?? Self.first(in: home, last: last)) }
            focused = true
        }
        .interactiveDismissDisabled(busy)
    }

    /// What Claude Code does there before it changes something, and whether that leaves the user out.
    private static func asks(_ project: RemoteProject?) -> (words: String, unasked: Bool) {
        if project?.unasked == true { return ("Doesn’t ask", true) }
        return switch project?.mode {
        // "default" is what "manual" was called before.
        case nil, "", "default", "manual": ("Asks you", false)
        case "auto": ("Rarely asks", true)
        case "acceptEdits": ("Edits without asking", true)
        case "bypassPermissions": ("Doesn’t ask", true)
        case "plan": ("Makes a plan first", false)
        default: ("As set in Claude Code", false)
        }
    }

    private func choose(_ new: RemoteProject?) {
        project = new?.id
        branch = new?.branches ?? false
        let agents = remote.home?.agents.map(\.id) ?? []
        if let own = new?.agent, agents.contains(own) { agent = own } else if !agents.contains(agent) { agent = agents.first ?? "" }
    }

    private func chip(_ one: RemoteProject) -> some View {
        let on = one.id == project
        return Button { withAnimation(.snappy(duration: 0.2)) { choose(one) } } label: {
            HStack(spacing: 7) { Tile(one, size: 20); Text(one.name).font(.footnote.weight(.medium)).foregroundStyle(on ? Look.ink : Look.muted) }
                .padding(.leading, 7).padding(.trailing, 12).frame(height: 36)
                .background(on ? Look.hover : .clear, in: Capsule()).overlay(Capsule().strokeBorder(on ? Look.accent : Look.hairline, lineWidth: on ? 1.5 : 1)).contentShape(Capsule())
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }

    private func setting(_ name: String, @ViewBuilder _ value: () -> some View) -> some View {
        HStack { Text(name).font(.callout).foregroundStyle(Look.ink); Spacer(); value() }.frame(minHeight: 46).padding(.horizontal, 14)
    }

    private func start() {
        guard let project else { return }
        busy = true
        problem = nil
        Task {
            let answer = await remote.ask(.start(project: project, text: remote.starting, agent: agent, branch: branch))
            busy = false
            problem = answer.problem
            guard answer.problem == nil else { return }
            last = project.uuidString
            remote.starting = ""
            dismiss()
            if let session = answer.session { await open(session) }
        }
    }

    /// Its chat, as soon as it is listed.
    private func open(_ session: UUID) async {
        for _ in 0..<20 where remote.session(session) == nil { try? await Task.sleep(for: .milliseconds(100)) }
        if remote.session(session) != nil { remote.path = [session] }
    }
}
