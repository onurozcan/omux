import AppKit
import OmuxCore
import SwiftUI

/// Going back to before one of the user's messages: the chat, the files the agent changed since, or
/// both. Nothing is lost by it. The conversation stays where the agent keeps it, and the session goes
/// on in a copy that ends before the message; files are copied first, and new ones go to the Trash.
/// Until the next message all of it can be undone.
@MainActor
final class GoBack: ObservableObject, Identifiable {
    enum What: String, CaseIterable, Identifiable {
        case both = "Chat and files", files = "Files only", chat = "Chat only"
        var id: Self { self }
    }
    enum Step { case asking, going, gone, undoing }
    enum Failure: LocalizedError {
        case unsaved(String), working(String), noFork, noFile
        var errorDescription: String? {
            switch self {
            case .unsaved(let agent): "\(agent) hasn’t saved this message yet. Try again in a moment."
            case .working(let agent): "\(agent) didn’t stop. Stop it first, then go back."
            case .noFork: "Codex didn’t return a copy of the conversation."
            case .noFile: "The files are as before already."
            }
        }
    }

    let id = UUID()
    let tabID: UUID
    let provider: SessionProvider
    /// The message, by its place in the conversation, what it said and when it was sent.
    let block: Int
    let text: String
    let time: Date?

    @Published var what: What { didSet { mark() } }
    @Published private(set) var step = Step.asking { didSet { mark() } }
    @Published private(set) var looked = false
    @Published private(set) var files: [FileReturn] = []
    @Published private(set) var commands: [String] = []
    @Published private(set) var problem: String?
    /// How many messages the session had when it was asked, or done: the next one puts the card away.
    private(set) var messages: Int

    /// Gemini keeps its conversation to itself.
    var takesChat: Bool { provider != .gemini }
    var changing: [FileReturn] { files.filter(\.changes) }
    var ready: Bool { since != nil && step == .asking && (what != .files || !changing.isEmpty) }
    /// Nothing is known yet of what would go.
    var failed: Bool { looked && since == nil && problem != nil }

    private let store: Store, model: SessionTranscript
    private var since: SinceMessage?
    /// What undoing it takes.
    private struct Past { var isChat = true, session: UUID?, file: URL?, thread: String?, files: [FileReturn] = [], words: String? }
    /// The conversation the session went on in.
    private enum Copy { case claude(URL, size: UInt64), codex(String) }
    private var copy: Copy?
    private var past = Past()

    init(tabID: UUID, block: Int, model: SessionTranscript, provider: SessionProvider, store: Store) {
        self.tabID = tabID; self.block = block; self.model = model; self.provider = provider; self.store = store
        // The ones Codex took in the middle of the turn go with it, so their words come back too.
        let turn = provider == .codex ? model.blocks[block].turnID : nil
        let own = turn == nil ? [block] : model.blocks[block...].filter { $0.kind == .user && $0.turnID == turn }.map(\.id)
        text = own.map { SessionTranscript.ownWords(model.sentText($0) ?? model.blocks[$0].text) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        time = model.blocks[block].time
        messages = model.written
        what = provider == .gemini ? .files : .both
    }

    /// The messages that go stand out in the chat for as long as it is asked.
    private func mark() {
        guard GoBackDesk.shared.open[tabID] === self else { return }
        GoBackDesk.shared.leaving[tabID] = (step == .asking || step == .going) && what != .files ? block : nil
    }

    // MARK: What goes

    func look() async {
        do {
            try await find()
            if takesChat, changing.isEmpty { what = .chat }
        } catch { problem = error.localizedDescription }
        looked = true
    }

    /// Looks at what the agent did since the message, and at the files as they are now.
    private func find() async throws {
        guard let since = try await happened() else { throw Failure.unsaved(provider.label) }
        let edits = since.edits
        files = await Task.detached(priority: .userInitiated) { FileReturn.plan(edits) { FileManager.default.contents(atPath: $0) } }.value
        self.since = since
        commands = since.commands
        problem = nil
    }

    private func happened() async throws -> SinceMessage? {
        switch provider {
        case .claude:
            guard let record = model.record(of: block), let file = model.file else { return nil }
            return try await Task.detached(priority: .userInitiated) { try ClaudeGoBack.since(record, in: file) }.value
        case .codex:
            guard let turn = model.blocks[block].turnID, let thread = store.tab(tabID)?.codexThreadID else { return nil }
            let items = try await pages(of: thread) { items in items.firstIndex { $0["turnId"] as? String == turn }.map { $0 > 0 } ?? false }
            var agents: [[[String: Any]]] = []
            let own = items.firstIndex { $0["turnId"] as? String == turn } ?? items.count
            for agent in CodexGoBack.agents(in: Array(items[own...])) { if let read = try? await pages(of: agent) { agents.append(read) } }
            return CodexGoBack.since(turn, items: items, agents: agents)
        default:
            return Self.gemini(model.blocks[block...])
        }
    }

    /// Gemini's steps hold the whole file, before and after. Only the ones that change a file name it.
    static func gemini(_ blocks: ArraySlice<ChatBlock>) -> SinceMessage {
        var since = SinceMessage()
        for row in blocks.flatMap(\.tools) where row.result != nil && !row.isError {
            if let path = row.path {
                // Older ones have lost their text by now.
                let known = row.old != nil || row.new != nil
                since.edits.append(known ? .gemini(path: path, before: row.old?.isEmpty == false ? row.old : nil, after: row.new) : FileEdit(path: path, change: .unknown))
            } else if row.name == "execute", !row.detail.isEmpty, !SinceMessage.onlyLooks(row.detail) { since.commands.append(row.detail) }
        }
        return since
    }

    /// A Codex thread's items, oldest first, back to where there are `enough`.
    private func pages(of thread: String, enough: ([[String: Any]]) -> Bool = { _ in false }) async throws -> [[String: Any]] {
        var items: [[String: Any]] = [], older: String?
        for _ in 0..<100 {
            let page = try await CodexManager.shared.transcriptPage(threadID: thread, tabID: tabID, before: older)
            items = page.items + items
            older = page.older
            if older == nil || enough(items) { break }
        }
        return items
    }

    // MARK: Going

    func go() {
        guard ready else { return }
        step = .going
        Task {
            do { try await goBack(); step = .gone } catch { problem = error.localizedDescription; step = .asking }
        }
    }

    private enum Next { case claude(UUID, URL?), codex(String?) }

    private var box: String { ComposeDrafts.text[tabID] ?? "" }

    private func goBack() async throws {
        let wasEmpty = box.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, waiting = model.unsent.map(SessionTranscript.ownWords)
        await PromptDelivery.shared.takeWaiting(tabID, in: store)
        try await stopAgent()
        // What it did until it stopped goes too.
        try await find()
        guard let since, let tab = store.tab(tabID) else { throw Failure.unsaved(provider.label) }
        guard what != .files || !changing.isEmpty else { throw Failure.noFile }
        // First what can fail, and has changed nothing if it does.
        var next: Next?
        if what != .files {
            if provider == .codex, let thread = tab.codexThreadID {
                var copy: String?
                if let turn = since.before { copy = try await CodexManager.shared.fork(thread, through: turn, for: tabID, name: tab.name) }
                next = .codex(copy)
            } else if let file = model.file {
                let session = UUID()
                next = .claude(session, try await Task.detached { try ClaudeGoBack.copy(file, through: since.before, before: since.time, as: session.uuidString.lowercased()) }.value)
            }
        }
        // The conversation on show can be another one than the session was started on.
        let shown = model.file.flatMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) }
        past = Past(isChat: SessionViewMode.chatIsUp(tabID, store: store), session: shown ?? tab.claudeSessionID, file: model.file, thread: tab.codexThreadID)
        if what != .chat {
            let changing = changing, copies = GoBackFiles.folder.appendingPathComponent(id.uuidString)
            try await Task.detached { try GoBackFiles.write(changing, copies: copies) }.value
            past.files = changing
        }
        if let next {
            switchOver(to: next, leaving: true)
            // One the agent went on with as it was stopped would go with the rest.
            let lost = waiting.filter { !$0.isEmpty && !box.contains($0) }
            if !lost.isEmpty { ComposeDrafts.giveBack(lost.joined(separator: "\n\n"), to: tabID) }
            if past.isChat, wasEmpty, !text.isEmpty {
                past.words = text
                if !box.hasPrefix(text) { ComposeDrafts.giveBack(text, to: tabID) }
                PromptShelf.shared.focus.send(tabID)
            }
        } else if past.isChat {
            PromptShelf.shared.add(Self.notice(past.files, before: when), to: tabID)
        }
        messages = model.written
    }

    private func stopAgent() async throws {
        func works() -> Bool { store.runtime[tabID].map { !$0.exited && ($0.statusState == .working || $0.statusState == .blocked) } ?? false }
        guard works() else { return }
        for tick in 0..<60 where works() {
            // Again when it only went on with something else.
            if tick % 20 == 0 { store.interruptTurn(tabID) }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard !works() else { throw Failure.working(provider.label) }
        // Its last words are written a moment later, and a message it hadn't begun with comes back.
        try await Task.sleep(for: .milliseconds(500))
        await PromptDelivery.shared.rest(of: tabID)
    }

    /// The folder the session's agent was started in, when it isn't the session's own: there it goes on.
    private var elsewhere: String? {
        guard let view = store.terminals[tabID], let tab = store.tab(tabID), let folder = ProcessTree.folder(of: view.process.shellPid) else { return nil }
        func real(_ path: String) -> String { (path as NSString).resolvingSymlinksInPath }
        return store.directory(of: tab).map(real) == real(folder) ? nil : folder
    }

    /// The session goes on in another conversation, and so does its agent if it is up.
    private func switchOver(to next: Next, leaving: Bool) {
        let isUp = !store.agentIsGone(tabID), folder = isUp ? elsewhere : nil, isNew: Bool, file: URL?
        switch next {
        case .claude(let session, let conversation):
            store.updateTab(tabID) { $0.claudeSessionID = session }
            ClaudeHooks.shared.reset(tabID)
            file = conversation; isNew = conversation == nil
            if leaving, let conversation, let size = try? FileManager.default.attributesOfItem(atPath: conversation.path)[.size] as? UInt64 { copy = .claude(conversation, size: size) }
        case .codex(let thread):
            store.updateTab(tabID) { $0.codexThreadID = thread }
            file = nil; isNew = thread == nil
            if leaving, let thread { copy = .codex(thread) }
        }
        // A new conversation is started right away: left for later, the session could pick up the one it just left.
        if isUp || isNew { store.restart(tabID, fresh: isNew, in: folder) }
        if leaving { model.leave(from: block, goingOnIn: file) } else { model.comeBack(to: file) }
        store.clearAttention(tabID)
        HomeFeed.shared.wentBack(tabID, anew: isNew, in: store)
        store.save()
    }

    /// Tells an agent that goes on with the same chat what isn't there any more.
    static func notice(_ files: [FileReturn], before when: String) -> PromptContext {
        PromptContext(id: "back", label: files.count == 1 ? "\(files[0].name) taken back" : "\(files.count) files taken back",
                      body: "I took these files back to how they were before my message from \(when), so your changes to them since then are gone:\n"
                          + files.map { "- " + $0.path }.joined(separator: "\n") + "\nRead them again before you change them.")
    }

    func undo() {
        guard step == .gone else { return }
        step = .undoing
        Task {
            let past = past
            let kept = await Task.detached { GoBackFiles.undo(past.files) }.value
            if what != .files {
                switch provider {
                case .codex: switchOver(to: .codex(past.thread), leaving: false)
                default: if let session = past.session { switchOver(to: .claude(session, past.file), leaving: false) }
                }
                // Nothing was said in the copy. Its agent is on its way out, and may still write to it.
                if let copy {
                    Task {
                        try? await Task.sleep(for: .seconds(5))
                        switch copy {
                        case .claude(let file, let size): ClaudeGoBack.forget(file, size: size)
                        case .codex(let thread): await CodexManager.shared.archive(thread)
                        }
                    }
                }
            }
            if let words = past.words, let rest = Self.box(box, without: words) {
                ComposeDrafts.text[tabID] = rest.isEmpty ? nil : rest
                ComposeDrafts.version += 1
                ComposeDrafts.save()
            }
            if let chip = PromptShelf.shared.items[tabID]?.first(where: { $0.id == "back" }) { PromptShelf.shared.remove(chip, from: tabID) }
            if !kept.isEmpty {
                Notices.shared.post("Not everything could be undone", detail: "Changed since, and left as \(kept.count == 1 ? "it is" : "they are"): " + kept.map(\.name).joined(separator: ", "), isError: true)
            }
            GoBackDesk.shared.close(tabID)
        }
    }

    /// The message box once the words put into it are in the chat again. Nil when they were changed.
    static func box(_ box: String, without words: String) -> String? {
        guard box.hasPrefix(words) else { return nil }
        let rest = box.dropFirst(words.count)
        return rest.isEmpty ? "" : rest.hasPrefix("\n\n") ? String(rest.dropFirst(2)) : nil
    }

    // MARK: Words

    /// "10:15", or with its day.
    var when: String { time.map { Self.name($0) } ?? "this message" }

    static func name(_ time: Date, now: Date = Date()) -> String {
        let clock = time.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDate(time, inSameDayAs: now) ? clock : time.formatted(.dateTime.day().month(.abbreviated)) + ", " + clock
    }

    /// What it came to.
    var result: String {
        let count = past.files.count
        let done = count == 0 ? "The chat is as before \(when)." : "\(count == 1 ? "\(past.files[0].name) is" : "\(count) files are") as before \(when)."
        return done + (past.words == nil ? "" : " Change your message or write a new one.")
    }

    /// The changes that stay, and why.
    static func staying(_ files: [FileReturn]) -> String? {
        let kept = files.filter { $0.stays > 0 }
        guard let first = kept.first else { return nil }
        if kept.count > 1 { return "\(kept.count) files keep changes that can’t be taken out again." }
        return first.changes ? "\(first.name) keeps \(first.stays == 1 ? "one change" : "\(first.stays) changes") that can’t be taken out again." : "\(first.name) stays as it is: the changes in it can’t be taken out again."
    }

    /// The last command that may have changed something, on one line.
    static func ran(_ commands: [String]) -> (command: String, more: String)? {
        guard let last = commands.last else { return nil }
        let line = last.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (line.count > 60 ? line.prefix(58) + "…" : line, commands.count == 1 ? "" : " and \(commands.count - 1) more")
    }
}

/// The sessions that are asked to go back, or just have.
@MainActor
final class GoBackDesk: ObservableObject {
    static let shared = GoBackDesk()

    @Published private(set) var open: [UUID: GoBack] = [:]
    /// The first message that goes, for the chat to show it.
    @Published fileprivate(set) var leaving: [UUID: Int] = [:]

    /// Files on another machine can't be taken back from here.
    static func offers(_ id: UUID?, in store: Store) -> Bool {
        guard let id, let tab = store.tab(id), store.group(containing: id)?.isRemote == false else { return false }
        return [.claude, .codex, .gemini].contains(store.transcriptProvider(of: tab))
    }

    func ask(_ id: UUID, block: Int, in store: Store) {
        guard Self.offers(id, in: store), let tab = store.tab(id), let model = TranscriptModels.shared.existing(id), model.blocks.indices.contains(block),
              model.blocks[block].kind == .user, model.blocks[block].pending == nil, block >= model.firstMessage ?? .max, open[id].map({ $0.step == .asking || $0.step == .gone }) ?? true else { return }
        let provider = store.transcriptProvider(of: tab)
        // Messages Codex took in the middle of a turn go with the one that began it.
        let turn = provider == .codex ? model.blocks[block].turnID : nil
        let first = turn.flatMap { turn in model.blocks.first { $0.kind == .user && $0.turnID == turn }?.id } ?? block
        let back = GoBack(tabID: id, block: first, model: model, provider: provider, store: store)
        open[id] = back
        leaving[id] = back.what == .files ? nil : first
        Task { await back.look() }
    }

    func close(_ id: UUID) {
        open[id] = nil
        leaving[id] = nil
    }

    /// Whether the session is on its way to another conversation right now: a message would go to the wrong one.
    func moves(_ id: UUID) -> Bool { open[id].map { $0.step == .going || $0.step == .undoing } ?? false }

    /// Escape in the chat answers the card before it stops the agent.
    func cancel(_ id: UUID) -> Bool {
        guard open[id]?.step == .asking else { return false }
        close(id)
        return true
    }
}

/// The files' side: every one is copied before it changes.
enum GoBackFiles {
    static var folder: URL { Persistence.directory.appendingPathComponent("Back", isDirectory: true) }
    /// A file that wasn't there before. The Trash keeps it.
    nonisolated(unsafe) static var remove: (URL) throws -> Void = { url in
        do { try FileManager.default.trashItem(at: url, resultingItemURL: nil) } catch { try FileManager.default.removeItem(at: url) }
    }

    /// Puts every file back to how it was, or none.
    static func write(_ files: [FileReturn], copies: URL) throws {
        try keep(files, in: copies)
        var done: [FileReturn] = []
        do {
            for file in files {
                guard FileManager.default.contents(atPath: file.path) == file.now else { throw Changed(name: file.name) }
                done.append(file)
                try put(file.then, at: file.path)
            }
        } catch {
            for file in done { try? put(file.now, at: file.path) }
            throw error
        }
    }

    struct Changed: LocalizedError {
        let name: String
        var errorDescription: String? { "\(name) was changed just now. Look at it, then try again." }
    }

    /// Puts the files back to how they were before `write`, but the ones somebody changed since.
    static func undo(_ files: [FileReturn]) -> [FileReturn] {
        files.filter { file in
            guard FileManager.default.contents(atPath: file.path) == file.then else { return true }
            return (try? put(file.now, at: file.path)) == nil
        }
    }

    private static func put(_ data: Data?, at path: String) throws {
        let url = URL(fileURLWithPath: path)
        guard let data else {
            if FileManager.default.fileExists(atPath: path) { try remove(url) }
            return
        }
        if !FileManager.default.fileExists(atPath: path) {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        // In its place: it keeps its permissions, and a link still leads to it.
        try data.write(to: url)
    }

    /// The files as they are, and a list of where they belong. Kept for two weeks.
    private static func keep(_ files: [FileReturn], in copies: URL) throws {
        let manager = FileManager.default
        for old in (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let date = (try? old.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let date, Date().timeIntervalSince(date) > 14 * 86_400 { try? manager.removeItem(at: old) }
        }
        let kept = files.enumerated().filter { $0.element.now != nil }.map { (name: "\($0.offset + 1)-\($0.element.name)", file: $0.element) }
        guard !kept.isEmpty else { return }
        try manager.createDirectory(at: copies, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for copy in kept { try copy.file.now?.write(to: copies.appendingPathComponent(copy.name)) }
        let list = kept.map { "\($0.name)\t\($0.file.path)" }.joined(separator: "\n") + "\n"
        try Data(list.utf8).write(to: copies.appendingPathComponent("files.txt"))
    }
}

// MARK: - The card

/// Over the message box: what goes, and once it is gone the way to undo it.
struct GoBackSlot: View {
    @ObservedObject private var desk = GoBackDesk.shared
    let tabID: UUID
    /// How many messages the session has.
    var messages = 0

    var body: some View {
        if let back = desk.open[tabID] { GoBackCard(back: back, messages: messages).id(back.id) }
    }
}

struct GoBackCard: View {
    @EnvironmentObject private var store: Store
    @ObservedObject var back: GoBack
    let messages: Int

    var body: some View {
        Group {
            if back.step == .gone || back.step == .undoing { gone } else { form }
        }
        .onExitCommand { if back.step == .asking || back.step == .gone { close() } }
        .onChange(of: messages) { if back.step == .gone || back.step == .asking, messages > back.messages { close() } }
    }

    private func close() { GoBackDesk.shared.close(back.tabID) }

    private var form: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Go back to before \(back.when)?").font(.system(size: 13, weight: .semibold)).foregroundStyle(WorkspaceStyle.ink)
            if back.looked, !back.failed { found } else if !back.looked { Color.clear.frame(height: 22) }
            if let problem = back.problem { Text(problem).font(.system(size: 12)).foregroundStyle(WorkspaceStyle.amber).fixedSize(horizontal: false, vertical: true) }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { kinds; Spacer(minLength: 12); buttons }
                VStack(alignment: .leading, spacing: 8) { kinds; ChoiceRows { buttons }.choicesAlongTheEdge() }
            }
        }
        .disabled(back.step == .going)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .promptCard()
        .accessibilityElement(children: .contain).accessibilityLabel("Go back")
    }

    @ViewBuilder private var found: some View {
        let changing = back.changing
        VStack(alignment: .leading, spacing: 7) {
            if changing.isEmpty {
                note(back.files.isEmpty ? "No file was changed since." : "No file goes back.").frame(minHeight: 22)
            } else {
                ChoiceRows(fromTheStart: true) {
                    ForEach(changing.prefix(5)) { file in
                        Button { store.preview(file.path) } label: {
                            Text(file.name).font(.system(size: 11, design: .monospaced)).foregroundStyle(WorkspaceStyle.text).lineLimit(1).truncationMode(.middle)
                                .strikethrough(file.then == nil, color: WorkspaceStyle.muted)
                                .padding(.horizontal, 8).frame(maxWidth: 220).fixedSize(horizontal: true, vertical: false).frame(height: 22)
                                .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(file.path + (file.then == nil ? "\nNew since. It goes to the Trash." : file.now == nil ? "\nDeleted since. It comes back." : ""))
                    }
                    (Text(changing.count > 5 ? "and \(changing.count - 5) more, " : "")
                        + Text("+\(changing.reduce(0) { $0 + $1.added })").foregroundColor(WorkspaceStyle.mint) + Text(" ")
                        + Text("−\(changing.reduce(0) { $0 + $1.removed })").foregroundColor(WorkspaceStyle.red))
                        .font(.system(size: 11).monospacedDigit()).foregroundStyle(WorkspaceStyle.muted).frame(height: 22)
                }
            }
            if back.what != .chat || changing.isEmpty {
                if let staying = GoBack.staying(back.files) {
                    note(staying).help("Something else was changed in the same place since, or what was there before isn’t known any more.")
                }
                if let ran = GoBack.ran(back.commands) {
                    (Text(ran.command).font(.system(size: 11, design: .monospaced)).foregroundColor(WorkspaceStyle.text)
                        + Text("\(ran.more) also ran. What a command did stays."))
                        .font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted).fixedSize(horizontal: false, vertical: true)
                        .help(back.commands.suffix(12).joined(separator: "\n"))
                }
            } else { note("The files stay as they are.") }
            if !back.takesChat { note("Gemini’s chat can’t go back, only its files.") }
            if let now = store.runtime[back.tabID], !now.exited {
                if now.statusState == .working || now.statusState == .blocked { note("\(store.receiver(back.tabID)) is still at work. Going back stops it.") }
                else if now.statusKind == TabRuntime.background, back.what != .files { note("\(now.statusDetail ?? "What it left running") still runs, and ends with this.") }
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var kinds: some View {
        if back.takesChat, back.looked, !back.changing.isEmpty || back.what == .files {
            HStack(spacing: 2) {
                ForEach(GoBack.What.allCases) { kind in
                    let on = back.what == kind
                    Button { back.what = kind } label: {
                        Text(kind.rawValue).font(.system(size: 12, weight: on ? .medium : .regular)).foregroundStyle(on ? WorkspaceStyle.ink : WorkspaceStyle.muted)
                            .fixedSize().padding(.horizontal, 9).frame(height: 24)
                            .background(on ? WorkspaceStyle.selected : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(2)
            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    @ViewBuilder private var buttons: some View {
        Button("Cancel") { close() }.buttonStyle(PromptButtonStyle(.ghost, .card))
        if back.failed { Button("Look again") { Task { await back.look() } }.buttonStyle(PromptButtonStyle(.primary, .card)) }
        else { Button(back.step == .going ? "Going back…" : "Go back") { back.go() }.buttonStyle(PromptButtonStyle(.primary, .card)).disabled(!back.ready) }
    }

    private var gone: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 13)).foregroundStyle(WorkspaceStyle.mint)
            Text(back.result).font(.system(size: 12)).foregroundStyle(WorkspaceStyle.text).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            Button(back.step == .undoing ? "Undoing…" : "Undo") { back.undo() }.buttonStyle(PromptButtonStyle(.secondary, .card)).disabled(back.step == .undoing)
                .help(back.what == .files ? "Bring the changes back" : "Bring everything back")
            Button(action: close) { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)) }
                .buttonStyle(IconButtonStyle(size: 22)).foregroundStyle(WorkspaceStyle.muted).named("Close")
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
        .promptCard()
    }
}
