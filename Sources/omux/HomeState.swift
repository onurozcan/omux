import AppKit
import Combine
import OmuxCore
import SwiftUI

// Home: every session as one conversation, with a list of tasks and a page of notes beside it.
// What it knows is here; HomeView.swift draws it.

// MARK: - On show or not

/// The lists in Home's header: everything, or what is in one state.
enum HomeShow: CaseIterable {
    case all, needs, working, new

    var title: String {
        switch self {
        case .all: "All"
        case .needs: "Needs you"
        case .working: "Working"
        case .new: "New"
        }
    }

    /// Said where nothing is listed.
    var nothing: String {
        switch self {
        case .all: "All quiet."
        case .needs: "Nothing needs you."
        case .working: "No agent is at work."
        case .new: "Nothing new."
        }
    }
}

/// Whether Home is on show. Apart from what it shows: a line that changes there doesn't draw the
/// window again.
@MainActor
final class HomeState: ObservableObject {
    static let shared = HomeState(defaults: .standard)
    private static let shownKey = "homeShown", sideKey = "homeSide"
    private let defaults: UserDefaults?

    @Published private(set) var shown: Bool
    /// Everything again, whenever the user comes back.
    @Published var shows = HomeShow.all
    /// The column with the tasks and the notes.
    @Published private(set) var side: Bool { didSet { defaults?.set(side, forKey: Self.sideKey) } }
    /// The window has no room for that column: it lies over the conversation while it is wanted.
    @Published var narrow = false { didSet { if !narrow { drawer = false } } }
    @Published private(set) var drawer = false

    func toggleSide() { if narrow { drawer.toggle() } else { side.toggle() } }
    /// Something was put there from the message box: it is seen where it landed.
    func showSide() { if !narrow { side = true } }

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        shown = defaults?.bool(forKey: Self.shownKey) == true
        side = defaults?.object(forKey: Self.sideKey) as? Bool ?? true
    }

    /// What is under it stays as it is, with no session selected: nothing can be typed into, closed
    /// or marked as seen that isn't on show.
    func open(in store: Store) {
        guard !shown else { return }
        let rail = RailState.shared
        rail.open = false
        if let group = store.selectedGroup { rail.shownGroupID = group.id }
        store.selectedTabID = nil
        HomeFeed.shared.came()
        set(true)
    }

    /// Back to the session the user came from.
    func close(in store: Store) {
        guard shown else { return }
        if let id = store.recentThreads.first { store.selectedTabID = id } else { leave() }
    }

    func toggle(in store: Store) { shown ? close(in: store) : open(in: store) }

    /// A session or a project was picked: that is on show now.
    func leave() {
        guard shown else { return }
        set(false)
        drawer = false
        shows = .all
        HomeFeed.shared.looked()
        HomeFeed.shared.unfollow()
    }

    private func set(_ shown: Bool) {
        self.shown = shown
        defaults?.set(shown, forKey: Self.shownKey)
    }

    /// The user has it before them: what happens shows there, and needs no banner.
    var watched: Bool { shown && NSApp.isActive && NSApp.keyWindow != nil }
}

// MARK: - Writing

/// What is being written at Home, and where it goes.
@MainActor
final class HomeDraft: ObservableObject {
    static let shared = HomeDraft()

    enum Kind: String, CaseIterable { case message, task, note }

    /// Where a message goes: a session that is there, or a new one in a project.
    enum Aim: Equatable { case session(UUID), project(UUID) }

    @Published var kind = Kind.message
    @Published var aim: Aim?
    /// The project a new task is meant for, when one was picked.
    @Published var taskProject: UUID?
    /// Said over the box.
    @Published var notice: String?
    /// The box is asked to take the keyboard.
    let focus = PassthroughSubject<Void, Never>()
    /// A message went out: the conversation shows its end.
    let wrote = PassthroughSubject<Void, Never>()

    /// The draft is kept like a session's, under an id of its own.
    static let id = UUID(uuidString: "00000000-0000-0000-0000-0000000040e5")!

    func reply(to id: UUID) {
        aim = .session(id)
        write(.message)
    }

    func write(_ kind: Kind) {
        self.kind = kind
        notice = nil
        focus.send()
    }

    /// What the box is aimed at now: what was picked while it is there, else the project last used.
    func aim(in store: Store) -> Aim? {
        switch aim {
        case .session(let id) where store.tab(id) != nil: return aim
        case .project(let id) where store.groups.contains { $0.id == id }: return aim
        default:
            let first = RailState.shared.shownGroup(in: store.groups) ?? store.groups.first
            return first.map { .project($0.id) }
        }
    }

    /// Sends what is in the box, files and all. False when it stays there; the notice says why.
    func write(_ words: String, files: [URL], to aim: Aim, in store: Store) -> Bool {
        let group: TabGroup? = switch aim {
        case .session(let id): store.group(containing: id)
        case .project(let id): store.groups.first { $0.id == id }
        }
        guard let host = group.flatMap({ $0.isRemote ? $0.host : nil }), !files.isEmpty else {
            return send(ComposeBox.message(words, files: files.map(\.path), context: []), to: aim, words: words, files: files.count, in: store) != nil
        }
        // An agent on another machine can't read a file on this one: it is copied there first.
        let copying = "Copying \(files.count == 1 ? files[0].lastPathComponent : "\(files.count) files") to \(host)…"
        notice = copying
        Task {
            var paths: [String] = []
            for file in files {
                guard let path = await RemoteMachines.upload(file, to: host) else { break }
                paths.append(path)
            }
            if notice == copying { notice = nil }
            if paths.count == files.count,
               send(ComposeBox.message(words, files: paths, context: []), to: aim, words: words, files: files.count, in: store) != nil { return }
            let failed = paths.count < files.count
            ComposeDrafts.attachments[Self.id] = files + (ComposeDrafts.attachments[Self.id] ?? []).filter { !files.contains($0) }
            ComposeDrafts.giveBack(words, to: Self.id)
            if failed { notice = "Couldn’t copy \(files[paths.count].lastPathComponent) to \(host). Your message is back in the box." }
        }
        return true
    }

    /// Sends a message where it is aimed, and gives the session that has it now. nil when it stays
    /// in the box, which says why. `words` is what the user sees of it, without the paths of its files.
    @discardableResult
    func send(_ text: String, to aim: Aim, words: String? = nil, files: Int = 0, in store: Store) -> UUID? {
        notice = nil
        let mine = HomeFeed.Sent(text: words ?? text, files: files)
        switch aim {
        case .session(let id):
            guard let tab = store.tab(id) else { notice = "That session was closed."; return nil }
            let live = store.runtime[id]?.exited == false && !store.agentIsGone(id)
            if live, store.inputDialogOpen(id) {
                guard store.runtime[id]?.provider == .claude else {
                    notice = "\(tab.name) asks something first. Answer that, then send this."
                    return nil
                }
                HomeFeed.shared.sending(mine, to: id)
                PromptDelivery.shared.hold(.init(text: text, echoed: false), for: id, in: store)
                HomeFeed.shared.delivered(id, true)
                wrote.send()
                return id
            }
            deliver(text, mine, to: id, in: store)
            return id
        case .project(let project):
            guard store.askFolderIfMissing(project), let group = store.groups.first(where: { $0.id == project }) else { return nil }
            var tab = TabItem(name: ConversationTitle.short(text) ?? group.nextName())
            tab.autoName = true
            // A project that opens plain shells gets the agent ▶ would start in one.
            if !tab.resolvedProvider(in: group).isAgent {
                let agent: SessionProvider = UserDefaults.standard.string(forKey: Prefs.playAgent) == "codex" ? .codex : .claude
                tab.provider = agent
                tab.command = agent.command
            }
            if group.startsInWorktree {
                startInWorktree(tab, group: group, text: text, mine, in: store)
            } else {
                store.addSession(tab, to: group.id, select: false)
                deliver(text, mine, to: tab.id, in: store)
            }
            return tab.id
        }
    }

    private func deliver(_ text: String, _ mine: HomeFeed.Sent, to id: UUID, in store: Store) {
        HomeFeed.shared.sending(mine, to: id)
        wrote.send()
        store.deliver(text, to: id, select: false, patience: 900) { sent in
            // It is never lost: what the agent didn't take waits in that session's own box.
            if !sent, store.tab(id) != nil, ComposeDrafts.text[id]?.contains(text) != true { ComposeDrafts.giveBack(text, to: id) }
            HomeFeed.shared.delivered(id, sent)
        }
    }

    /// The project's sessions each work on a branch of their own: this one's is named after what it is to do.
    private func startInWorktree(_ tab: TabItem, group: TabGroup, text: String, _ mine: HomeFeed.Sent, in store: Store) {
        let making = "Making a branch for it in \(group.name)…"
        notice = making
        Task {
            let problem = await store.addOnBranch(tab, to: group)
            if notice == making { notice = nil }
            if let problem {
                ComposeDrafts.giveBack(text, to: Self.id)
                notice = "No branch for it, so your message is back here: " + problem
            } else { deliver(text, mine, to: tab.id, in: store) }
        }
    }

    nonisolated static func branch(for title: String, taken: Set<String>) -> String {
        let slug = Git.slug(title).replacingOccurrences(of: "/", with: "-")
        let stem = slug.isEmpty ? "session" : slug
        return taken.contains(stem) ? (2...).lazy.map { "\(stem)-\($0)" }.first { !taken.contains($0) }! : stem
    }
}

extension Store {
    /// A session written for from elsewhere than its project, in the background, on a branch named
    /// after what it is to do. Without a repository after all it works in the project's own folder.
    /// Gives what went wrong.
    func addOnBranch(_ tab: TabItem, to group: TabGroup) async -> String? {
        guard let folder = group.localFolder else { return "This project has no folder." }
        let place = await Task.detached { () -> (branch: String, base: String)? in
            guard let repo = Git.topLevel(folder), let base = Git.currentBranch(repo) else { return nil }
            return (HomeDraft.branch(for: tab.name, taken: Set(Git.branches(repo))), base)
        }.value
        guard let place else {
            addSession(tab, to: group.id, select: false)
            return nil
        }
        return await withCheckedContinuation { done in
            createWorktreeSession(groupID: group.id, name: tab.name, branch: place.branch, base: place.base, provider: tab.provider,
                                  setup: group.worktreeSetup, as: tab) { done.resume(returning: $0) }
        }
    }
}

// MARK: - Tasks

/// Something to do, kept across launches. Given to an agent, it remembers which session has it.
/// The older versions' to-dos are read as they are.
struct HomeTask: Identifiable, Codable, Equatable {
    var id = UUID()
    var text: String
    var done = false
    var created = Date()
    /// The session it was given to, and when.
    var sentTo: UUID?
    var sentAt: Date?
    /// The project it is for.
    var project: UUID?
}

@MainActor
final class HomeTasks: ObservableObject {
    static let shared = HomeTasks(defaults: .standard)
    static let key = "homeTodos"
    private let defaults: UserDefaults?

    @Published private(set) var list: [HomeTask] {
        didSet {
            guard list != oldValue, let defaults, let data = try? JSONEncoder().encode(list) else { return }
            defaults.set(data, forKey: Self.key)
        }
    }

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        list = defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([HomeTask].self, from: $0) } ?? []
    }

    /// What is open in the order it was written down, then what is done.
    var shown: [HomeTask] { list.filter { !$0.done } + list.filter(\.done) }

    @discardableResult
    func add(_ text: String, project: UUID? = nil) -> UUID? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let task = HomeTask(text: text, project: project)
        list.append(task)
        return task.id
    }

    func toggle(_ id: UUID) { change(id) { $0.done.toggle() } }
    func remove(_ id: UUID) { list.removeAll { $0.id == id } }
    func clearDone() { list.removeAll(where: \.done) }

    /// An emptied one is gone.
    func rewrite(_ id: UUID, _ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { remove(id) } else { change(id) { $0.text = text } }
    }

    func given(_ id: UUID, to session: UUID, in project: UUID) {
        change(id) { $0.sentTo = session; $0.sentAt = Date(); $0.project = project }
    }

    /// The user is content with what a session did: what it was given is done.
    func finish(of session: UUID) {
        for task in list where task.sentTo == session && !task.done { change(task.id) { $0.done = true } }
    }

    /// Gives it to an agent of its own, in a project.
    func start(_ id: UUID, in project: UUID, store: Store) {
        guard let task = list.first(where: { $0.id == id }) else { return }
        if let session = HomeDraft.shared.send(task.text, to: .project(project), in: store) { given(id, to: session, in: project) }
    }

    private func change(_ id: UUID, _ mutate: (inout HomeTask) -> Void) {
        guard let index = list.firstIndex(where: { $0.id == id }) else { return }
        mutate(&list[index])
    }
}

// MARK: - The conversation

/// Which sessions Home lists, and in what order: like a conversation, the latest last. What waits
/// for the user stands right above the message box, the one that has waited longest at the very end,
/// where none that comes later pushes it away from under the pointer.
enum HomeOrder {
    struct Session: Equatable {
        let id: UUID
        /// When it last began, ended or asked something.
        let at: Date
        var needs = false
        /// It works, or has something the user hasn't seen: listed however old it is.
        var live = false
    }

    static let day: TimeInterval = 24 * 3600

    static func arrange(_ sessions: [Session], seen: Date?, now: Date = Date(), most: Int = 14, least: Int = 4) -> (ids: [UUID], firstNew: UUID?) {
        func earlier(_ a: Session, _ b: Session) -> Bool { a.at == b.at ? a.id.uuidString < b.id.uuidString : a.at < b.at }
        let needs = sessions.filter(\.needs).sorted { earlier($1, $0) }
        let others = sessions.filter { !$0.needs }.sorted(by: earlier)
        // After a quiet day, or a weekend, the last few are where to go on.
        let latest = Set(others.suffix(max(0, least - needs.count)).map(\.id))
        var listed = others.filter { $0.live || now.timeIntervalSince($0.at) < day || latest.contains($0.id) }
        var over = listed.count - max(least, most - needs.count)
        listed.removeAll { session in
            guard over > 0, !session.live else { return false }
            over -= 1
            return true
        }
        let all = listed + needs
        let new = seen.flatMap { seen in all.firstIndex { $0.at > seen } }
        return (all.map(\.id), new.flatMap { $0 > 0 ? all[$0].id : nil })
    }
}

/// What Home knows of every session: its last turn at one look, when it last changed, and what was
/// written to it from here. Kept in a file, so that Home is complete at once after a launch.
@MainActor
final class HomeFeed: ObservableObject {
    static let shared = HomeFeed(file: Persistence.directory.appendingPathComponent("Home.json"))

    /// A message written at Home, shown over the session it went to while that is still at it.
    struct Sent: Codable, Equatable {
        var text: String
        var files = 0
        var at = Date()
        var underway = true
        var failed = false
    }

    private struct Saved: Codable {
        var glances: [UUID: SessionGlance] = [:]
        var changed: [UUID: Date] = [:]
        var sent: [UUID: Sent] = [:]
        var hidden: [UUID: Date] = [:]
        var looked: Date?
    }

    @Published private(set) var glances: [UUID: SessionGlance] = [:]
    @Published private(set) var sent: [UUID: Sent] = [:]
    /// Put away until something happens in them.
    @Published private(set) var hidden: [UUID: Date] = [:]
    /// Answered a moment ago: they keep their place for that long, so that the next question doesn't
    /// slide under a second click.
    @Published private(set) var answered: [UUID: Date] = [:]
    /// What came since then is new.
    @Published private(set) var seen: Date?
    /// The first look at sessions it knows nothing of isn't over yet.
    @Published private(set) var reading = false
    private var changedAt: [UUID: Date] = [:]
    private var looked: Date?

    private let file: URL?
    private let desk = GlanceDesk()
    private var places: [UUID: URL] = [:]
    private var loading: Set<UUID> = [], again: Set<UUID> = []
    /// Conversations of agents that keep them in memory, held open while Home is on show.
    private var followed: [UUID: SessionTranscript] = [:]
    private var builders: [UUID: SessionGlance.Builder] = [:]
    private var saving: DispatchWorkItem?

    init(file: URL? = nil) {
        self.file = file
        guard let file, let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        glances = saved.glances; changedAt = saved.changed; hidden = saved.hidden; looked = saved.looked; seen = saved.looked
        // Whatever was on its way when omux quit is back in that session's box.
        sent = saved.sent.filter { !$0.value.underway }
    }

    // MARK: What happens

    /// A session's state changed. Coming up after a launch is nothing that happened in it.
    func changed(_ id: UUID, from before: TabRuntime, to now: TabRuntime, in store: Store) {
        let was = before.shownState, state = now.shownState
        let cameUp = was == nil && (state == .idle || state == .done)
        let quit = was == .idle || was == .done || was == nil
        if !cameUp, !(quit && (state == nil || state == .idle)) { changedAt[id] = Date(); save() }
        if before.needsDecision, !now.needsDecision { keepPlace(id) }
        if now.needsDecision { answered[id] = nil }
        // The state is ahead of what the agent writes down.
        for wait in [0, 0.8, 2.6] {
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self, weak store] in
                if let store { self?.refresh(id, in: store) }
            }
        }
    }

    private static let hold: TimeInterval = 1.6

    private func keepPlace(_ id: UUID) {
        guard HomeState.shared.shown else { return }
        answered[id] = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hold) { [weak self] in
            guard let self, let since = self.answered[id], Date().timeIntervalSince(since) >= Self.hold - 0.1 else { return }
            self.answered[id] = nil
        }
    }

    func sending(_ message: Sent, to id: UUID) {
        // Whatever was picked in the header, the message is seen where it went.
        if HomeState.shared.shows != .all { HomeState.shared.shows = .all }
        sent[id] = message
        hidden[id] = nil
        changedAt[id] = Date()
        save()
    }

    func delivered(_ id: UUID, _ done: Bool) {
        sent[id]?.underway = false
        sent[id]?.failed = !done
        save()
    }

    func hide(_ id: UUID) { hidden[id] = Date(); save() }

    func forget(_ id: UUID) {
        guard glances[id] != nil || sent[id] != nil || changedAt[id] != nil || hidden[id] != nil || places[id] != nil else { return }
        glances[id] = nil; sent[id] = nil; hidden[id] = nil; answered[id] = nil
        changedAt[id] = nil; places[id] = nil; builders[id] = nil
        if let model = followed.removeValue(forKey: id) { TranscriptModels.shared.hide(model) }
        Task { await desk.forget(id) }
        save()
    }

    /// The session goes on from an earlier point of its conversation, or with none.
    func wentBack(_ id: UUID, anew: Bool, in store: Store) {
        if anew { forget(id) } else { sent[id] = nil; builders[id] = nil; refresh(id, in: store) }
    }

    // MARK: Looking

    /// The user is back at Home, or at the Mac: what happened meanwhile is new.
    func came(now: Date = Date()) {
        if let looked, now.timeIntervalSince(looked) >= 60 { seen = looked }
    }

    /// The user goes elsewhere: until now they have seen it.
    func looked(now: Date = Date()) {
        looked = now
        save()
    }

    func unfollow() {
        for model in followed.values { TranscriptModels.shared.hide(model) }
        followed = [:]
    }

    // MARK: Order

    struct Listing: Equatable {
        var ids: [UUID] = []
        var firstNew: UUID?
        /// The state of those that are in one the header has a list for.
        var kinds: [UUID: HomeShow] = [:]

        func ids(_ show: HomeShow) -> [UUID] { show == .all ? ids : ids.filter { kinds[$0] == show } }
    }

    func date(of id: UUID) -> Date? { changedAt[id] ?? glances[id]?.at }

    func listing(in store: Store) -> Listing {
        let archived = WorkspaceSettings.shared.layout.archived
        var kinds: [UUID: HomeShow] = [:]
        let sessions = store.allTabs.compactMap { tab, _ -> HomeOrder.Session? in
            let id = tab.id, rt = store.runtime[id] ?? TabRuntime()
            // Files that a session from before omux kept nothing of say nothing about a plain shell.
            guard !archived.contains(id), store.transcriptProvider(of: tab).isAgent || rt.needsDecision else { return nil }
            let needs = rt.needsDecision || answered[id] != nil, works = rt.shownState == .working
            let at = date(of: id) ?? (needs || works ? rt.lastActivity ?? Date() : nil)
            guard let at else { return nil }
            if let hidden = hidden[id], at <= hidden, !needs { return nil }
            kinds[id] = needs ? .needs : works ? .working : rt.hasNews || rt.shownState == .error ? .new : nil
            return .init(id: id, at: at, needs: needs, live: works || rt.hasNews || rt.shownState == .error || sent[id]?.underway == true)
        }
        let (ids, new) = HomeOrder.arrange(sessions, seen: seen)
        return Listing(ids: ids, firstNew: new, kinds: kinds)
    }

    /// Whether what happens in a session is seen at Home.
    func lists(_ id: UUID, in store: Store) -> Bool { listing(in: store).ids(HomeState.shared.shows).contains(id) }

    // MARK: Reading

    /// Follows what is at work, while Home or the list with these sessions is on show.
    func follow(in store: Store, only shown: Set<UUID>? = nil) {
        for (tab, _) in store.allTabs where shown?.contains(tab.id) != false {
            let rt = store.runtime[tab.id]
            if rt?.shownState == .working || sent[tab.id]?.underway == true { refresh(tab.id, in: store, relook: false) }
        }
    }

    func refresh(_ id: UUID, in store: Store, relook: Bool = true) {
        guard let tab = store.tab(id) else { return }
        guard loading.insert(id).inserted else { if relook { again.insert(id) }; return }
        Task {
            let glance = await look(at: tab, in: store, relook: relook)
            loading.remove(id)
            if let glance { take(glance, for: id) }
            if again.remove(id) != nil { refresh(id, in: store) }
        }
    }

    /// Codex says what it does while it does it: for that its conversation isn't loaded.
    func heard(_ id: UUID, _ method: String, _ params: [String: Any]) {
        var builder = builders[id] ?? .init(glances[id] ?? .init())
        guard builder.take(codex: method, params, at: Date()) else { return }
        builders[id] = builder
        take(builder.glance, for: id)
    }

    private func take(_ glance: SessionGlance, for id: UUID) {
        guard glance != glances[id], glance != SessionGlance() else { return }
        // Another step of the same turn is nothing to keep.
        var before = glances[id], now = glance
        before?.doing = nil; before?.at = nil; now.doing = nil; now.at = nil
        defer { if before != now { save() } }
        glances[id] = glance
        // Written to elsewhere since: what was said from here is no longer what it is at.
        if let mine = sent[id], !mine.underway, let asked = glance.asked, let at = glance.askedAt, at > mine.at.addingTimeInterval(1),
           !Self.same(asked, mine.text) { sent[id] = nil }
    }

    /// Whether a message in the conversation is the one that was sent. Its pictures are taken out there.
    static func same(_ asked: String, _ text: String) -> Bool {
        let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return asked.hasPrefix(String(words.prefix(24))) || words.hasPrefix(String(asked.prefix(24)))
    }

    private func look(at tab: TabItem, in store: Store, relook: Bool) async -> SessionGlance? {
        let id = tab.id, provider = store.transcriptProvider(of: tab)
        switch provider {
        case .claude:
            if relook || places[id] == nil { places[id] = await store.findClaudeTranscript(for: id) }
            guard let place = places[id] else { return nil }
            return await desk.read(id, place)
        case .codex, .gemini:
            let models = TranscriptModels.shared
            // Codex would be started just to be asked: a session at rest keeps what is known of it.
            guard provider == .gemini || CodexManager.shared.isConnected(id) else {
                return models.existing(id).flatMap { $0.loaded ? SessionGlance(blocks: $0.blocks) : nil }
            }
            if provider == .codex, followed[id] == nil, HomeState.shared.shown {
                let model = models.model(for: tab, provider: provider, claudeFile: { nil }, codexThread: { [weak store] in store?.tab(id)?.codexThreadID })
                models.show(model)
                followed[id] = model
                for _ in 0..<20 where !model.loaded { try? await Task.sleep(for: .milliseconds(100)) }
            }
            guard let model = models.existing(id), model.loaded else { return nil }
            return SessionGlance(blocks: model.blocks)
        default: return nil
        }
    }

    /// Looks up what isn't known yet, and what may have gone on without omux, off the main thread.
    func catchUp(in store: Store) {
        let known = Set(listing(in: store).ids)
        let archived = WorkspaceSettings.shared.layout.archived
        let unknown = store.allTabs.map(\.tab).filter {
            date(of: $0.id) == nil && !archived.contains($0.id) && store.transcriptProvider(of: $0) == .claude
        }
        for id in known { refresh(id, in: store) }
        for (tab, _) in store.allTabs where !known.contains(tab.id) && CodexManager.shared.isConnected(tab.id) { refresh(tab.id, in: store) }
        guard !unknown.isEmpty else { return }
        reading = known.isEmpty
        Task {
            var found: [(id: UUID, url: URL, at: Date)] = []
            for tab in unknown {
                guard let url = await store.findClaudeTranscript(for: tab.id),
                      let at = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date else { continue }
                found.append((tab.id, url, at))
            }
            var fresh = glances
            for one in found.sorted(by: { $0.at > $1.at }).prefix(14) {
                places[one.id] = one.url
                guard fresh[one.id] == nil, var glance = await desk.read(one.id, one.url) else { continue }
                glance.at = glance.at ?? one.at
                fresh[one.id] = glance
            }
            for (id, glance) in fresh where glances[id] == nil { glances[id] = glance }
            reading = false
            save()
        }
    }

    // MARK: Keeping

    private func save() {
        guard file != nil else { return }
        saving?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.write() }
        saving = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    /// At once, as omux quits.
    func write(keeping sessions: Set<UUID>? = nil) {
        saving?.cancel(); saving = nil
        guard let file else { return }
        var saved = Saved(glances: glances, changed: changedAt, sent: sent, hidden: hidden, looked: HomeState.shared.shown ? Date() : looked)
        if let sessions {
            saved.glances = saved.glances.filter { sessions.contains($0.key) }
            saved.changed = saved.changed.filter { sessions.contains($0.key) }
            saved.sent = saved.sent.filter { sessions.contains($0.key) }
            saved.hidden = saved.hidden.filter { sessions.contains($0.key) }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(saved) else { return }
        try? data.write(to: file, options: .atomic)
    }
}

/// Reads conversations one after the other, off the main thread.
private actor GlanceDesk {
    private var readers: [UUID: GlanceReader] = [:]

    func read(_ id: UUID, _ url: URL) -> SessionGlance? {
        if let reader = readers[id], reader.url == url { return reader.read() }
        let reader = GlanceReader(url)
        readers[id] = reader
        return reader.read()
    }

    func forget(_ id: UUID) { readers[id] = nil }
}
