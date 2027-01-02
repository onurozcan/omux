import OmuxRemote
import SwiftUI

/// What a session asks, with the ways to answer it. An answer names the card it is for, so it only
/// counts while the Mac still asks the same.
struct CardView: View {
    let session: RemoteSession
    let card: RemoteCard
    /// On Home it says whose it is, and leads there.
    var head = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if head {
                if session.talks { NavigationLink(value: session.id) { SessionHead(session: session, size: 30).contentShape(Rectangle()) }.buttonStyle(.plain) }
                else { SessionHead(session: session, size: 30) }
            }
            CardBody(session: session, card: card)
        }
        .padding(13).card()
        // Another question starts with nothing filled in.
        .id(card.id)
        .accessibilityElement(children: .contain)
    }
}

/// The name of a session, its project and the time, the same everywhere.
struct SessionHead: View {
    let session: RemoteSession
    var size: CGFloat = 36
    @Environment(Remote.self) private var remote

    var body: some View {
        let project = remote.project(session.project)
        HStack(spacing: 10) {
            Tile(project, size: size, state: session.state)
            SessionTitle(name: session.name, project: project?.name, at: session.at)
        }
    }
}

struct SessionTitle: View {
    let name: String
    let project: String?
    let at: Date?
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            let name = Text(name).font(.callout.weight(.semibold)).foregroundStyle(Look.ink).lineLimit(1)
            // The project goes before it is squeezed: its tile stands in front of the name.
            ViewThatFits(in: .horizontal) {
                if let project { HStack(alignment: .firstTextBaseline, spacing: 7) { name; Text(project).font(.footnote).foregroundStyle(Look.muted).lineLimit(1) } }
                name
            }
            Spacer(minLength: 6)
            if let at {
                TimelineView(.everyMinute) { now in Text(Ago.text(at, now: max(now.date, Date()))).font(.footnote).monospacedDigit().foregroundStyle(Look.muted) }.fixedSize()
            }
        }
    }
}

private struct CardBody: View {
    let session: RemoteSession
    let card: RemoteCard
    @Environment(Remote.self) private var remote
    @Environment(Lock.self) private var lock
    @Environment(\.showWhole) private var showWhole
    /// An answer is on its way.
    @State private var busy = false
    @State private var problem: String?
    @State private var whole = false
    /// A command or a line of a change didn't fit.
    @State private var cut = false
    @State private var answered = 0
    @FocusState private var focused: Bool

    private var waits: Bool { busy || card.sending }
    private var writing: Bool { remote.begun[card.id]?.writing == true }
    private var words: Binding<String> { Binding(get: { remote.begun[card.id]?.words ?? "" }, set: { remote.begun[card.id, default: .init()].words = $0 }) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let asker = card.asker { Text(asker).font(.footnote.weight(.medium)).foregroundStyle(Look.muted) }
            switch card.kind {
            case .questions: QuestionsView(session: session.id, card: card, waits: waits, send: answer)
            case .elsewhere: elsewhere
            case .permission, .plan, .dialog: asked
            }
            if let problem = problem ?? card.problem { Trouble(text: problem) }
        }
        .sensoryFeedback(.success, trigger: answered)
        .onPreferenceChange(IsCut.self) { [$cut] now in MainActor.assumeIsolated { $cut.wrappedValue = now } }
        .onAppear { if card.kind == .plan { remote.reader.warm() } }
        .sheet(isPresented: $whole) { WholeCard(session: session, card: card, waits: waits) { whole = false; choose($0) } }
    }

    private var elsewhere: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title = card.title { Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Look.ink) }
            Label(card.text ?? "This one is answered on your Mac.", systemImage: "laptopcomputer").font(.footnote).foregroundStyle(Look.muted)
        }.fixedSize(horizontal: false, vertical: true)
    }

    private var changed: Int { card.changes.reduce(0) { $0 + $1.lines.count } }
    /// It can't all be read on the card. The names of files take a row each as well.
    private var isLong: Bool {
        if card.kind == .plan { return card.text?.isEmpty == false }
        return cut || changed + card.changes.count { $0.file != nil } > 9 || card.subject.map { $0.count > 600 || $0.count(where: \.isNewline) > 5 } == true
    }
    /// It is read to its end before it can be allowed, and that is done where there is room for it.
    private var readsFirst: Bool { isLong && card.kind != .plan && card.choices.contains { $0.main || $0.more } }
    private var showAll: String { changed > 9 ? "Show all \(changed) lines" : "Show all of it" }

    @ViewBuilder private var asked: some View {
        if let title = card.title {
            Text(title).font(.subheadline).foregroundStyle(Look.text).fixedSize(horizontal: false, vertical: true)
        }
        ForEach(card.notes, id: \.self) { Trouble(text: $0) }
        if let subject = card.subject, !subject.isEmpty { Written(text: subject, lines: 6) }
        if !card.changes.isEmpty { Changes(changes: card.changes, most: 9) }
        if let text = card.text {
            if card.kind == .plan, isLong { Text(Self.start(of: text)).font(.subheadline).foregroundStyle(Look.muted).lineLimit(4) }
            else { Text(text).font(.footnote).foregroundStyle(Look.muted).fixedSize(horizontal: false, vertical: true) }
        }
        if isLong, !readsFirst {
            Button { whole = true } label: {
                Text(card.kind == .plan ? "Read the plan" : showAll).font(.footnote.weight(.medium)).foregroundStyle(Look.accent)
                    .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        if writing { reply } else { choices }
    }

    @ViewBuilder private var choices: some View {
        Choices(card: card, waits: waits, first: readsFirst ? (showAll, { whole = true }) : nil) { choose($0) }
        let words = card.wordsFor.flatMap { id in card.choices.first { $0.id == id } }, more = readsFirst ? [] : card.choices.filter(\.more)
        if !more.isEmpty || words != nil {
            VStack(spacing: 2) {
                ForEach(more) { choice in quiet(choice.title) { choose(choice) } }
                if let words { quiet(words.id == "keep" ? "Say what to change…" : "Say what to do instead…") {
                    remote.begun[card.id, default: .init()].writing = true
                    focused = true
                } }
            }
        }
    }

    private func quiet(_ title: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(title).font(.footnote.weight(.medium)).foregroundStyle(Look.muted).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 32).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(waits || !remote.isHere)
    }

    /// No, and what to do instead.
    private var reply: some View {
        VStack(spacing: 8) {
            TextField(card.wordsHint ?? "What should it do instead?", text: words, axis: .vertical).lineLimit(2...6).font(.subheadline).focused($focused)
                .padding(.horizontal, 11).padding(.vertical, 9).background(Look.background, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            HStack(spacing: 8) {
                Button("Cancel") { remote.begun[card.id]?.writing = false }.buttonStyle(ChoiceStyle())
                // Next to the message box, which has a Send of its own.
                Button(card.kind == .plan ? "Send changes" : "Deny and send") { if let choice = card.choices.first(where: { $0.id == card.wordsFor }) { choose(choice, words.wrappedValue) } }
                    .buttonStyle(ChoiceStyle(main: true)).disabled(words.wrappedValue.allSatisfy(\.isWhitespace) || waits || !remote.isHere)
            }
        }
        .onChange(of: focused) { _, on in if on { showWhole(session.id) } }
    }

    private func choose(_ choice: RemoteCard.Choice, _ words: String? = nil) {
        // To say no takes nobody's face.
        let allows = choice.main || choice.more
        act(allows ? choice.title : nil) { .choose(session: session.id, card: card.id, choice: choice.id, words: words) }
    }

    private func answer(_ replies: [String: RemoteReply]?) { act(nil) { .answer(session: session.id, card: card.id, replies: replies) } }

    private func act(_ allowing: String?, _ request: @escaping () -> RemoteRequest) {
        guard !waits else { return }
        busy = true
        problem = nil
        Task {
            if let allowing, await !lock.allows("\(allowing) in \(session.name)") { busy = false; return }
            let answer = await remote.ask(request())
            problem = answer.problem
            if answer.problem == nil {
                answered += 1
                // The card goes with the Mac's next word. Should that take long, it can be used again.
                try? await Task.sleep(for: .seconds(6))
            }
            busy = false
        }
    }

    /// The first words of a plan, without its marks.
    static func start(of text: String) -> String {
        var words: [String] = []
        for line in text.split(separator: "\n") where words.count < 4 {
            let bare = line.replacing(#/^\s*(?:#{1,6}|[-*+>])\s+(?:\[[ x]\]\s+)?/#, with: "")
            guard bare.contains(where: \.isLetter), !bare.hasPrefix("```"), !bare.hasPrefix("|") else { continue }
            words.append((try? AttributedString(markdown: String(bare), options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))).map { String($0.characters) } ?? String(bare))
        }
        return words.joined(separator: "\n")
    }
}

/// The two or three choices a card is there for.
private struct Choices: View {
    let card: RemoteCard
    let waits: Bool
    /// What comes before it can be allowed, in the place of that.
    var first: (title: String, act: () -> Void)?
    let choose: (RemoteCard.Choice) -> Void
    @Environment(Remote.self) private var remote

    var body: some View {
        let list = card.choices.filter { !$0.more && (first == nil || !$0.main) }, long = list.count > 2 || list.contains { $0.title.count > 22 }
        let layout = long ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        // The one it is there for is at the thumb: on the right, or on top.
        layout {
            if long { before }
            ForEach(long ? list.sorted { $0.main && !$1.main } : list) { choice in
                Button { choose(choice) } label: {
                    if waits, choice.main { ProgressView().tint(Look.onAccent) } else { Text(choice.title) }
                }.buttonStyle(ChoiceStyle(main: choice.main))
            }
            if !long { before }
        }.disabled(waits || !remote.isHere)
    }

    @ViewBuilder private var before: some View {
        if let first { Button(first.title, action: first.act).buttonStyle(ChoiceStyle(main: true)) }
    }
}

/// What it wants to change, as rows.
struct Changes: View {
    let changes: [RemoteCard.Change]
    var most = Int.max

    private struct Row: Identifiable { let id: Int; let file: String?; let line: String }
    private var rows: [Row] {
        var rows: [Row] = []
        for change in changes {
            if let file = change.file { rows.append(.init(id: rows.count, file: file, line: "")) }
            for line in change.lines { rows.append(.init(id: rows.count, file: nil, line: line)) }
        }
        return Array(rows.prefix(most))
    }

    var body: some View {
        // A few are all there at once, so each can say whether it fits.
        Group { if most == .max { LazyVStack(alignment: .leading, spacing: 0) { list } } else { VStack(alignment: .leading, spacing: 0) { list } } }
            .padding(.vertical, 5).background(Look.background).clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var list: some View {
        ForEach(rows) { row in
            if let file = row.file {
                Text(file).font(.caption.weight(.semibold)).foregroundStyle(Look.muted).padding(.horizontal, 10).padding(.vertical, 4)
            } else if row.line.isEmpty {
                Text("⋯").font(.caption).foregroundStyle(Look.muted).frame(maxWidth: .infinity)
            } else {
                let added = row.line.hasPrefix("+"), removed = row.line.hasPrefix("-"), tint = added ? Look.done : removed ? Look.red : .clear
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(added ? "+" : removed ? "−" : " ").foregroundStyle(tint)
                    Limited(text: row.line.dropFirst().isEmpty ? " " : String(row.line.dropFirst()), lines: most == .max ? nil : 1).foregroundStyle(Look.text)
                }
                .font(.system(.caption, design: .monospaced)).padding(.horizontal, 10).padding(.vertical, 2)
                .background { Rectangle().fill(tint.opacity(added || removed ? 0.13 : 0)) }
            }
        }
    }
}

/// All of what a card is about, for what doesn't fit on it.
private struct WholeCard: View {
    let session: RemoteSession
    let card: RemoteCard
    let waits: Bool
    let choose: (RemoteCard.Choice) -> Void
    @Environment(Remote.self) private var remote
    @Environment(\.dismiss) private var dismiss
    /// Its end was on the screen. What matters can stand there.
    @State private var ended = false
    @State private var place = ScrollPosition()

    var body: some View {
        NavigationStack {
            Group {
                if card.kind == .plan, let text = card.text {
                    ZStack {
                        ChatPageView(page: remote.reader).opacity(remote.reader.shown == session.id ? 1 : 0)
                        if remote.reader.shown != session.id { ProgressView() }
                    }
                    .onAppear { remote.reader.forget(); remote.reader.draw(session.id, Self.plan(text, session)) }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if let title = card.title { Text(title).font(.subheadline).foregroundStyle(Look.text) }
                            ForEach(card.notes, id: \.self) { Trouble(text: $0) }
                            if let subject = card.subject, !subject.isEmpty { Written(text: subject) }
                            if !card.changes.isEmpty { Changes(changes: card.changes) }
                            Color.clear.frame(height: 1).onScrollVisibilityChange(threshold: 0.5) { if $0 { ended = true } }
                        }.padding(16)
                    }.scrollPosition($place)
                }
            }
            .background(Look.background)
            .safeAreaInset(edge: .bottom) { Choices(card: card, waits: waits, first: ended || card.kind == .plan ? nil : ("Go to the end", toTheEnd), choose: choose).padding(.horizontal, 16).padding(.vertical, 10).background(Look.background) }
            .navigationTitle(card.kind == .plan ? "The plan" : session.name).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Close", systemImage: "xmark") { dismiss() } } }
        }
    }

    private func toTheEnd() { withAnimation(.snappy(duration: 0.3)) { place.scrollTo(edge: .bottom) } }

    /// A plan is read on the chat's page, which knows all of Markdown.
    static func plan(_ text: String, _ session: RemoteSession) -> String {
        let body: [String: Any] = ["session": session.id.uuidString, "agent": session.agent, "agentName": "", "truncated": false, "agents": [Any](), "git": false, "going": false,
                                   "blocks": ["full": true, "total": 1, "blocks": [["id": 0, "kind": "assistant", "rev": 0, "text": text]]] as [String: Any]]
        return (try? JSONSerialization.data(withJSONObject: body)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

/// One question at a time, and all the answers at once.
private struct QuestionsView: View {
    let session: UUID
    let card: RemoteCard
    let waits: Bool
    let send: ([String: RemoteReply]?) -> Void
    @Environment(Remote.self) private var remote
    @Environment(\.showWhole) private var showWhole
    @State private var writing: Set<String> = []
    @FocusState private var focused: Bool

    private var at: Int { min(remote.begun[card.id]?.at ?? 0, max(0, card.prompts.count - 1)) }
    private var last: Bool { at >= card.prompts.count - 1 }
    private var replies: [String: RemoteReply] {
        get { remote.begun[card.id]?.replies ?? [:] }
        nonmutating set { remote.begun[card.id, default: .init()].replies = newValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title = card.title, !title.isEmpty { Text(title).font(.footnote).foregroundStyle(Look.muted).fixedSize(horizontal: false, vertical: true) }
            if card.prompts.indices.contains(at) { question(card.prompts[at]) }
            HStack(spacing: 8) {
                if at > 0 { Button("Back") { move(-1) }.buttonStyle(ChoiceStyle()) }
                else if let skip = card.skip { Button(skip) { send(nil) }.buttonStyle(ChoiceStyle()).disabled(waits || !remote.isHere) }
                Button { last ? send(replies) : move(1) } label: {
                    if waits { ProgressView().tint(Look.onAccent) } else { Text(last ? "Send" : "Next") }
                }
                .buttonStyle(ChoiceStyle(main: true)).disabled(waits || !remote.isHere || !isAnswered)
            }
        }
        .onAppear { for prompt in card.prompts where replies[prompt.id] == nil { if let suggested = prompt.suggested { replies[prompt.id] = suggested } } }
        .onChange(of: focused) { _, on in if on { showWhole(session) } }
        .animation(.snappy(duration: 0.2), value: at)
    }

    private func move(_ by: Int) {
        focused = false
        let next = at + by
        remote.begun[card.id, default: .init()].at = next
    }

    private var isAnswered: Bool {
        guard card.prompts.indices.contains(at) else { return true }
        let prompt = card.prompts[at], reply = replies[prompt.id]
        return prompt.optional || !(reply?.picked.isEmpty ?? true) || !(reply?.text ?? "").allSatisfy(\.isWhitespace)
    }

    @ViewBuilder private func question(_ prompt: RemoteCard.Prompt) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if card.prompts.count > 1 { Text("\(at + 1) of \(card.prompts.count)").font(.caption).monospacedDigit().foregroundStyle(Look.muted) }
            Text(prompt.question).font(.subheadline.weight(.medium)).foregroundStyle(Look.ink).fixedSize(horizontal: false, vertical: true)
            if let detail = prompt.detail, !detail.isEmpty { Text(detail).font(.footnote).foregroundStyle(Look.muted).fixedSize(horizontal: false, vertical: true) }
        }
        if !prompt.options.isEmpty {
            VStack(spacing: 4) { ForEach(prompt.options.indices, id: \.self) { option(prompt, $0) } }
        }
        if prompt.open {
            if prompt.options.isEmpty || writing.contains(prompt.id) || replies[prompt.id]?.text != nil { field(prompt) } else {
                Button { writing.insert(prompt.id); focused = true } label: {
                    Text("Write an answer…").font(.footnote.weight(.medium)).foregroundStyle(Look.muted).frame(maxWidth: .infinity, minHeight: 30, alignment: .leading).padding(.leading, 11).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }

    private func option(_ prompt: RemoteCard.Prompt, _ index: Int) -> some View {
        let chosen = replies[prompt.id]?.picked.contains(index) == true, option = prompt.options[index]
        return Button { pick(prompt, index) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: prompt.several ? chosen ? "checkmark.square.fill" : "square" : chosen ? "checkmark.circle.fill" : "circle")
                    .font(.callout).foregroundStyle(chosen ? Look.accent : Look.muted)
                VStack(alignment: .leading, spacing: 1) {
                    Text(option.title).font(.subheadline.weight(.medium)).foregroundStyle(Look.ink)
                    if let detail = option.detail, !detail.isEmpty { Text(detail).font(.footnote).foregroundStyle(Look.muted) }
                }.multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 11).padding(.vertical, 8)
            .background(chosen ? Look.hover : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).sensoryFeedback(.selection, trigger: chosen).accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func pick(_ prompt: RemoteCard.Prompt, _ index: Int) {
        var reply = replies[prompt.id] ?? .init()
        if prompt.several {
            if let at = reply.picked.firstIndex(of: index) { reply.picked.remove(at: at) } else { reply.picked.append(index) }
        } else {
            // A choice or words of one's own, not both.
            reply = .init(picked: reply.picked == [index] ? [] : [index])
            writing.remove(prompt.id)
        }
        replies[prompt.id] = reply
    }

    private func field(_ prompt: RemoteCard.Prompt) -> some View {
        let text = Binding(get: { replies[prompt.id]?.text ?? "" }, set: { new in
            var reply = replies[prompt.id] ?? .init()
            reply.text = new.isEmpty ? nil : new
            if !prompt.several, !new.isEmpty { reply.picked = [] }
            replies[prompt.id] = reply
        })
        return Group {
            if prompt.secret { SecureField(prompt.hint ?? "Your answer", text: text) }
            else { TextField(prompt.hint ?? "Your answer", text: text, axis: .vertical).lineLimit(1...6) }
        }
        .font(.subheadline).focused($focused).padding(.horizontal, 11).padding(.vertical, 9)
        .background(Look.background, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

/// Brings all of a session's card above the keyboard, not only the line that is written in.
struct ShowWhole {
    var list: ScrollViewProxy?

    @MainActor func callAsFunction(_ session: UUID) {
        guard let list else { return }
        // Once the keyboard is up: before that there is room enough.
        Task { try? await Task.sleep(for: .milliseconds(380)); withAnimation(.snappy(duration: 0.25)) { list.scrollTo(session, anchor: .bottom) } }
    }
}

extension EnvironmentValues { @Entry var showWhole = ShowWhole() }
