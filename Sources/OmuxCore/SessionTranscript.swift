import Foundation
#if canImport(Combine)
import Combine
#endif

/// A session's conversation, read incrementally while a panel shows it.
@MainActor
public final class SessionTranscript {
    #if canImport(Combine)
    /// What SwiftUI watches. On Linux there is no Combine: the host listens through `onChange`.
    nonisolated public let objectWillChange = ObservableObjectPublisher()
    #endif
    /// Called before any published value changes, as `objectWillChange` is.
    public var onChange: (() -> Void)?
    /// Called with the conversation's id when Claude Code writes to another one's file now.
    public var onFollow: ((String) -> Void)?
    /// Claude Code set a model or an effort: the command, what stood behind it, and Claude Code's words.
    public var onSetting: ((String, String, String) -> Void)?
    private func changing() {
        #if canImport(Combine)
        objectWillChange.send()
        #endif
        onChange?()
    }
    /// The agent a plain session starts on its first message, for the empty transcript's notice.
    public static var playAgentName: () -> String = { "Claude Code" }
    /// Codex's threads, when the session's agent is Codex.
    private let codex: CodexThreads?
    public typealias Event = TranscriptParser.Event
    public private(set) var blocks: [ChatBlock] = [] { willSet { changing() } }
    /// Bumped on every change to `blocks`; the view pushes `blocksJSON` to the page by it.
    public private(set) var version = 0 { willSet { changing() } }
    /// The file was long, so reading started partway through it.
    public private(set) var truncated = false { willSet { changing() } }
    public private(set) var notice: String? { willSet { changing() } }
    private static let unavailableNotice = "Start the session to load its transcript."
    public var isEmptyConversation: Bool {
        loaded && blocks.isEmpty && notice != Self.unavailableNotice
    }
    /// Claude and Gemini can supply the interruption as part of the transcript.
    public var endsWithInterruption: Bool {
        blocks.last?.kind == .note && blocks.last?.text == "Interrupted"
    }
    /// Bumped when Claude Code refused a /restart because Remote Control is connected: omux
    /// does the restart then, the way the message asks, and resumes the conversation.
    public private(set) var restartAsked = 0 { willSet { changing() } }
    /// The first read is done: what's in `blocks` is the conversation, not a conversation still loading.
    public private(set) var loaded = false { willSet { changing() } }
    /// More was written while nothing showed the conversation than is caught up with at once. What
    /// is there ends somewhere in the middle, and isn't shown until the rest was read.
    public private(set) var behind = false { willSet { changing() } }
    /// It can be shown: it was read, and to its end.
    public var showsEnd: Bool { loaded && !behind }
    /// Tells this reading of the conversation from others, whose versions count for themselves.
    public let run = UUID().uuidString
    /// When the latest prompt was sent and when the agent last wrote, for "worked for" durations.
    public private(set) var lastPrompt: Date? { willSet { changing() } didSet { rested = 0 } }
    public private(set) var lastWrite: Date? { willSet { changing() } }
    /// The part of it in which the turn was over, until a command or an agent left running woke the agent.
    public private(set) var rested: TimeInterval = 0
    /// How long the agent worked since the latest prompt.
    public var worked: String? {
        guard let start = lastPrompt, let end = lastWrite else { return nil }
        return Self.worked(from: start.addingTimeInterval(rested), to: end)
    }
    /// Tokens over the session, each message counted once, and the latest reply's context and model.
    public private(set) var totalOut = 0 { willSet { changing() } }
    public private(set) var lastContext: Int? { willSet { changing() } }
    public private(set) var lastModel: String? { willSet { changing() } }
    /// What Claude Code works towards, by its transcript.
    public private(set) var goal: SessionGoal? { willSet { changing() } }
    /// What the context holds, when the agent says so itself.
    public private(set) var contextWindow: Int? { willSet { changing() } }
    /// Prompts sent from the panel this run, newest last, each with how many prompts the
    /// conversation held when it went out; `history` puts them in among the conversation's own.
    private var sentPrompts: [(text: String, after: Int)] = []
    /// The conversation's prompts in order.
    private var conversationPrompts: [String] {
        var list: [String] = []
        for block in blocks where block.kind == .user && block.pending != .removed {
            let text = Self.ownWords(sentTexts[block.id] ?? block.text).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty, list.last != text { list.append(text) }
        }
        return list
    }
    /// For ↑ in the compose box: the conversation's prompts in order, so a session that isn't
    /// running or was opened after a relaunch still recalls its last prompt, with prompts sent
    /// from the panel that the conversation doesn't hold (slash commands, ones not yet recorded)
    /// where they were sent: a command sent before the last message comes before it.
    public var history: [String] {
        let list = conversationPrompts
        let extra = sentPrompts.filter { !list.contains($0.text) }
        var merged: [String] = []
        var next = 0
        for (index, text) in list.enumerated() {
            while next < extra.count, extra[next].after <= index { merged.append(extra[next].text); next += 1 }
            merged.append(text)
        }
        merged += extra[next...].map(\.text)
        return Array(merged.suffix(100))
    }

    /// A prompt or command sent from the panel, for ↑.
    public func remember(_ text: String) {
        guard sentPrompts.last?.text != text else { return }
        sentPrompts.append((text, conversationPrompts.count))
        if sentPrompts.count > 100 { sentPrompts.removeFirst(sentPrompts.count - 100) }
    }

    /// Puts a reached goal away.
    public func dismissGoal() { if goal?.state == .done { goal = nil } }

    /// Takes back the latest `remember`: a command a chip sent isn't something to recall with ↑.
    public func forget(_ text: String) {
        if sentPrompts.last?.text == text { sentPrompts.removeLast() }
    }
    /// For the summary strip: prompts so far, when the first one was sent, files edited.
    public private(set) var promptCount = 0 { willSet { changing() } }
    public private(set) var firstPrompt: Date? { willSet { changing() } }
    public private(set) var filesTouched: Set<String> = [] { willSet { changing() } }

    /// Each block encoded once, as the page takes it; ids equal indices, since blocks only append.
    private var encoded: [String] = []
    private var encodedBytes = 0
    private let encoder = JSONEncoder()
    /// Which blocks each version touched, newest last, so a page can ask for just the difference.
    private var changeLog: [(version: Int, ids: [Int])] = []
    /// Blocks before this index have had their heavy content dropped.
    private var trimmedUpTo = 0
    /// The revision new blocks start at: above that of any block they can stand in place of, or
    /// the page would go on showing that one.
    private var firstRevision = 0

    public let tabID: UUID
    public private(set) var provider: SessionProvider = .shell
    private let claudeFile: () -> URL?
    /// The same answer, looked for off the main actor: what the repeated looks use.
    private let findClaudeFile: (@MainActor () async -> URL?)?
    /// A look for the current conversation is on its way, and whether another was asked for meanwhile.
    private var looking = false
    private var lookAgain = false
    private let claudeFolder: () -> URL?
    private let codexThread: () -> String?
    private var url: URL?
    private var offset: UInt64 = 0
    private var remainder = Data()
    /// Where in the file reading began.
    private var readFrom: UInt64 = 0
    /// The conversation the session was on before the file that is read next.
    private var left: String?
    /// The file begins with a copy of the conversation in view, as after /branch.
    private var branched = false
    /// What is being read is in view already.
    private var repeated = false
    /// Read back from before: what waited for the agent then doesn't any more.
    private var settles = false
    /// The records read so far: which one each follows, and its place among them.
    private var links: [String: (parent: String?, order: Int)] = [:]
    /// The prompts of the conversation the session is on, by their records.
    private var prompts: [(record: String, block: Int)] = []
    /// The records of messages Claude Code took in the middle of a turn, by their blocks.
    private var midTurn: [Int: String] = [:]
    private var toolRows: [String: (block: Int, row: Int)] = [:]
    /// Tool calls without a result yet, oldest first.
    private var running: [String] = []
    /// Queued prompts Claude Code took together; the next prompt record stands for them all.
    private var takenEchoes: Set<Int> = []
    /// Texts whose image paths don't show, as they were sent.
    private var sentTexts: [Int: String] = [:]
    /// A prompt the agent gave back, and when.
    private var returned: (key: String, at: Date)?
    /// While omux has the agent's queue back to change it: what came out of it so far, and the
    /// messages taken out of the order for good.
    private var recalled: [String]?
    private var dropped: Set<Int> = []
    /// Prompts taken one at a time from the queue whose records haven't arrived yet.
    private var dequeues = 0
    /// Blocks before this index came from an earlier agent; Codex's items fill in after them.
    private var codexBase = 0
    /// What Codex is writing, from its deltas, in the order it began, and the blocks showing it:
    /// a plan is written inside a message.
    private struct CodexDraft { let id: String, plan: Bool; var text = "", block: Int?, done = false }
    private var codexLive: [CodexDraft] = []
    /// How many of them are over. A read asked for before the last one was can lack it.
    private var codexWritten = 0
    /// The newest item read from the thread. Coming back to Codex shows only what follows it,
    /// since the earlier items are already in view above the hand-over line.
    private var codexLastItem: String?
    private var codexSkipThrough: String?
    private var codexReloadPending = false
    /// What the running commands have printed so far, by item, and the running turn's task list.
    private var codexOutputs: [String: String] = [:]
    private var codexOutputDue = false
    /// The steps that run: the thread lists them once they are over.
    private var codexActivity: [[String: Any]] = []
    private var codexPlan: [Todo] = []
    /// The thread the last read was of, its items, and whether there are more before them. What is
    /// over doesn't change any more, so it is read only once, and so is what follows from it: a
    /// step's rows, a message without the paths of its pictures, and the pictures themselves.
    private var codexReadThread: String?
    /// The thread those items are of. They stay known when their read came too late to be shown.
    private var codexItemsThread: String?
    private var codexItems: [[String: Any]] = []
    private var codexStartsLater = false
    private struct CodexMade { var rows: [ToolRow]?, text: String?, images: [String]? }
    private var codexMade: [String: CodexMade] = [:]
    /// The last read, done or failed, was of a thread whose session isn't running.
    private var codexAtRest = false
    /// A Claude Code conversation that resumes is already in view: reading starts at its end.
    private var startAtEnd = false
    private var countedMessages: Set<String> = []
    private var imagesKept = 0
    /// Echoes whose thumbnails are still being made, by block id, each with its decode's token
    /// so the decode finds the echo after a Codex read moves it. A record that takes one sets
    /// its own images.
    private var awaitingThumbnails: [Int: UUID] = [:]
    /// The newest thumbnail decode, so a test can wait for it to land.
    private(set) var thumbnailWork: Task<Void, Never>?
    /// The note a slash command made, so the command's output can replace its text.
    private var commandNote: Int?
    private var command: (name: String, args: String)?
    private var loading = false
    /// A change came in while a read was in flight: read again as soon as it lands.
    private var reloadWanted = false
    /// The same for a change of file: what is still being read belongs above the new conversation.
    private var followWanted = false
    /// Bumped by `unload`, so a read in flight when it ran is dropped instead of applied.
    private var generation = 0
    public private(set) var pausedAt: Date?
    public var memoryBytes: Int { encodedBytes }
    /// A safety net behind the watchers, for a file system that doesn't report changes.
    private var timer: Timer?
    private var next = 0
    private var paused = false
    /// Wakes on every append, so the view follows the terminal within a frame of the write.
    private var watcher: PathWatcher?
    /// Wakes when the project folder changes: the transcript appearing, or a new one after /clear.
    private var folderWatcher: PathWatcher?

    /// Reading a long transcript starts this far from its end.
    private static let tailBytes: UInt64 = 4 << 20
    /// Encoded blocks are kept under this; past it, the oldest blocks lose output, diffs,
    /// images and thinking until the total is back under `retainBytes`.
    private static let retainBytes = 6 << 20
    private static let retainCeiling = 8 << 20
    /// Rows at the end of the newest tool run that trimming leaves alone.
    private static let keepRows = 30
    /// A tool block is encoded and sent whole each time a call or result lands in it, so a long
    /// run continues in a new block past this many rows.
    private static let maxToolRows = 80
    private static let changeLogLength = 400
    private static let maxImages = 12



    public init(tabID: UUID, provider: SessionProvider, claudeFile: @escaping () -> URL?, findClaudeFile: (@MainActor () async -> URL?)? = nil,
         claudeFolder: @escaping () -> URL? = { nil }, codexThread: @escaping () -> String?, codex: CodexThreads? = nil) {
        self.tabID = tabID
        self.codex = codex
        self.claudeFile = claudeFile
        self.findClaudeFile = findClaudeFile
        self.claudeFolder = claudeFolder
        self.codexThread = codexThread
        switchTo(provider, force: true)
    }

    deinit {
        timer?.invalidate()
    }

    /// Follows the session's provider: a shell that ▶ or the compose box turns into an agent
    /// session starts reading that agent's conversation without being rebuilt.
    public func switchTo(_ provider: SessionProvider, force: Bool = false) {
        guard force || provider != self.provider else { return }
        let changed = provider != self.provider
        let from = self.provider
        self.provider = provider
        stopReading()
        codex?.listen(tabID, nil)
        if changed, !blocks.isEmpty, provider.isAgent {
            // The other agent carries on: the turns so far stay above a line, and reading
            // starts over from the new agent's conversation after them.
            handOver(from: from, to: provider)
        } else if changed {
            reset()
        } else {
            url = nil; offset = 0; remainder = Data()
        }
        if provider == .shell || provider == .custom {
            notice = "Send a message below to start \(Self.playAgentName()) in this session."
            loaded = true
        }
        if !paused { startReading() }
    }

    /// Stops reading while no panel shows the session; what was read stays. Codex is still heard:
    /// what it says in the meantime isn't said again.
    public func pause() {
        paused = true
        pausedAt = Date()
        stopReading()
    }

    /// Lets go of the conversation while nothing shows it; `resume` reads it again from the file
    /// or the thread. Drafts, history and the provider stay.
    public func unload() {
        guard paused else { return }
        codex?.listen(tabID, nil)
        reset()
    }

    // A restart can open a fresh Gemini ID on the same tab. A first handoff from
    // another provider should still keep the earlier messages above the divider.
    private var geminiConversation: UUID?

    public func beginGeminiConversation(_ id: UUID, replay: [[String: Any]]) {
        guard provider == .gemini, geminiConversation != id else { return }
        if geminiConversation != nil { reset() }
        geminiConversation = id
        geminiUpdates(replay, history: true)
        loaded = true
    }

    /// Keeps the conversation shown and reads the next agent's after it.
    private func handOver(from: SessionProvider, to: SessionProvider) {
        generation += 1
        loading = false
        url = nil; offset = 0; remainder = Data()
        running = []; takenEchoes = []; dequeues = 0; countedMessages = []; commandNote = nil; dropped = []
        lastPrompt = nil; awaitingThumbnails = [:]; prompts = []; midTurn = [:]; left = nil; branched = false; repeated = false
        var list = blocks
        for index in list.indices where list[index].kind == .user && list[index].pending != nil { list[index].pending = .removed }
        list.append(ChatBlock(id: next, kind: .note, text: "Continued with \(to.label)" + (from.isAgent ? " after \(from.label)" : ""))); next += 1
        codexBase = list.count
        codexLive = []; codexOutputs = [:]; codexActivity = []; codexReloadPending = false
        // An agent that ran here before resumes its conversation: only what it adds now is read.
        startAtEnd = to == .claude && claudeFile() != nil
        codexSkipThrough = to == .codex && codexThread() != nil ? codexLastItem : nil
        commit(list, touched: Set(list.indices.filter { list[$0].kind == .user && list[$0].pending == .removed }))
        loaded = true
    }

    /// Forgets the conversation; a read in flight is dropped when it lands.
    private func reset() {
        generation += 1
        geminiConversation = nil
        codexBase = 0
        codexLive = []; codexLastItem = nil; codexSkipThrough = nil; codexReloadPending = false
        codexReadThread = nil; codexItemsThread = nil; codexItems = []; codexMade = [:]; codexAtRest = false
        codexOutputs = [:]; codexPlan = []; codexActivity = []
        startAtEnd = false
        loading = false
        url = nil; offset = 0; remainder = Data()
        links = [:]; prompts = []; midTurn = [:]; left = nil; branched = false; repeated = false
        blocks = []; encoded = []; encodedBytes = 0; changeLog = []; trimmedUpTo = 0; firstRevision = 0
        toolRows = [:]; running = []; takenEchoes = []; dequeues = 0; countedMessages = []; imagesKept = 0; awaitingThumbnails = [:]; sentTexts = [:]; dropped = []; commandNote = nil; next = 0
        lastPrompt = nil; lastWrite = nil; totalOut = 0; lastContext = nil; lastModel = nil; contextWindow = nil; goal = nil
        promptCount = 0; firstPrompt = nil; filesTouched = []
        truncated = false; notice = nil; loaded = false; behind = false
        version += 1
    }

    /// Reads again, catching up on what was written meanwhile.
    public func resume() {
        guard paused else { return }
        paused = false
        pausedAt = nil
        if provider == .shell || provider == .custom, !loaded { switchTo(provider, force: true); return }
        if provider == .claude {
            catchUp()
            if let unread {
                // So much that its end is there sooner without what was read before.
                if unread > Self.tailBytes, !blocks.contains(where: \.isWaiting) { reset() } else { (behind, endThen) = (true, offset + unread) }
            }
        }
        startReading()
        // The session can have moved on while nothing showed it.
        if provider == .claude { followNewConversation() }
    }

    private func startReading() {
        switch provider {
        case .claude:
            catchUp()
            load()
            watchFolder()
            timer = Timer.scheduledTimer(withTimeInterval: Self.safetyInterval, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
        case .codex:
            // The app-server says when items start, complete and stream; the timer is a safety net.
            codex?.listen(tabID) { [weak self] event in self?.codexEvent(event) }
            loadCodex()
            timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                // A stopped session's thread stays as it was read until the session starts.
                Task { @MainActor in
                    guard let self, !(self.codexAtRest && self.codex?.isConnected(self.tabID) != true) else { return }
                    self.loadCodex()
                }
            }
        case .gemini:
            loaded = true
            if blocks.isEmpty { notice = "Send a message below to start Gemini." }
        case .shell, .custom:
            break
        }
    }

    private func stopReading() {
        timer?.invalidate(); timer = nil
        watcher = nil
        folderWatcher = nil
    }

    /// What was written so far has been read.
    public var isCurrent: Bool { loaded && !loading && !paused }

    /// The tool call the agent is waiting on, if any: the newest one without a result.
    public var pendingTool: ToolRow? {
        guard let id = running.last, let place = toolRows[id], blocks.indices.contains(place.block),
              blocks[place.block].tools.indices.contains(place.row) else { return nil }
        return blocks[place.block].tools[place.row]
    }

    // MARK: Claude Code

    private static let safetyInterval: TimeInterval = 10

    /// The question hook can arrive before the first transcript write creates
    /// the directory we watch. Look again as soon as the UI needs that entry.
    public func refreshClaudeDialog() {
        guard provider == .claude, !paused else { return }
        tick()
    }

    /// Claude Code makes a project's folder with its first record, so there was nothing to watch
    /// before. Asked for while the agent works, until the conversation is found.
    /// The look goes through the session's processes, so it stays off the main thread.
    public func findFirstRecord() async {
        guard provider == .claude, !paused, url == nil else { return }
        watchFolder()
        if let findClaudeFile {
            let generation = generation
            guard await findClaudeFile() != nil, generation == self.generation, url == nil else { return }
        }
        load()
    }

    private func watch(_ url: URL) {
        watcher = PathWatcher(path: url.path) { [weak self] in self?.load() }
    }

    /// The project folder: a new session writes its first record at the first prompt, and
    /// /clear starts a new conversation in a new file. Claude Code makes the folder with the
    /// first record, so this may have to wait for a later try.
    private func watchFolder() {
        guard folderWatcher == nil, let folder = claudeFolder() else { return }
        folderWatcher = PathWatcher(path: folder.path, directory: true) { [weak self] in
            guard let self else { return }
            if self.url == nil { self.load() } else { self.followNewConversation() }
        }
    }

    /// Whether the session writes to another file now.
    private func followNewConversation() {
        guard url != nil, !paused else { return }
        guard let findClaudeFile else { follow(claudeFile()); return }
        guard !looking else { lookAgain = true; return }
        looking = true
        let generation = generation
        Task { @MainActor [weak self] in
            let now = await findClaudeFile()
            guard let self else { return }
            self.looking = false
            // Unloaded, handed over or put away while it was looked for: not this conversation's answer.
            if generation == self.generation, !self.paused { self.follow(now) }
            if self.lookAgain { self.lookAgain = false; self.followNewConversation() }
        }
    }

    /// Starts over from the file the session writes to now, when it is another one.
    private func follow(_ now: URL?) {
        guard let url, let now, now != url else { return }
        guard !loading else { followWanted = true; return }
        catchUp()
        stopReading()
        left = url.deletingPathExtension().lastPathComponent
        self.url = now; remainder = Data()
        offset = Self.tailStart(now, keep: Self.tailBytes); readFrom = offset
        watch(now)
        startReading()
        onFollow?(now.deletingPathExtension().lastPathComponent)
    }

    /// The safety net's turn: whatever the watchers would have said.
    private func tick() {
        watchFolder()
        followNewConversation()
        load()
    }

    /// What was written while nothing showed the conversation, read before it is shown again: a
    /// message the agent took meanwhile stood in the queue for a frame, and pushed the box up.
    /// Only a little is read here; more than that comes with `load`.
    public func catchUp() {
        guard loaded, !loading, let url, offset > 0,
              let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? UInt64,
              size > offset, size - offset <= Self.catchUpBytes else { return }
        var events: [Event] = []
        for object in Transcript.newObjects(url, offset: &offset, remainder: &remainder) {
            events.append(contentsOf: TranscriptParser.placedEvents(of: object))
        }
        apply(events)
        if notice != nil, !blocks.isEmpty { notice = nil }
    }

    private static let catchUpBytes: UInt64 = 256 << 10

    /// Where the file ended when the conversation was shown again.
    private var endThen: UInt64 = 0

    /// How much was written after what was read.
    private var unread: UInt64? {
        guard loaded, let url, offset > 0, let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? UInt64, size > offset else { return nil }
        return size - offset
    }

    private func load() {
        guard !paused else { return }
        if loading { reloadWanted = true; Timing.mark("read-queued", tabID); return }
        if url == nil {
            url = claudeFile()
            guard let url else {
                if notice == nil { notice = "No conversation yet. Send the first message below." }
                loaded = true
                return
            }
            if startAtEnd, let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? UInt64 {
                offset = size; truncated = false
            } else {
                offset = Self.tailStart(url, keep: Self.tailBytes)
                truncated = offset > 0
            }
            startAtEnd = false
            readFrom = offset
        }
        guard let url else { return }
        // Also for a file known from before: a pause put the watcher away.
        if watcher == nil { watch(url) }
        // Claude Code takes a record out of the file now and then, and writes the rest again.
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? UInt64, size < offset {
            offset = min(readFrom, size); remainder = Data(); repeated = !links.isEmpty
        }
        loading = true
        var offset = self.offset
        var remainder = self.remainder
        let generation = generation
        Task.detached {
            var events: [Event] = []
            for object in Transcript.newObjects(url, offset: &offset, remainder: &remainder) {
                events.append(contentsOf: TranscriptParser.placedEvents(of: object))
            }
            let (read, rest, found) = (offset, remainder, events)
            await MainActor.run {
                guard generation == self.generation else { return }
                self.offset = read
                self.remainder = rest
                if !found.isEmpty { Timing.mark("read", self.tabID, "\(found.count) events") }
                self.apply(found)
                if self.notice != nil, !self.blocks.isEmpty { self.notice = nil }
                self.loading = false
                self.loaded = true
                // A read from before the pause can come in first, and then the one that counts follows.
                if self.behind, read >= self.endThen || !self.reloadWanted { self.behind = false }
                if self.settles { self.settles = false; self.settleQueue() }
                if self.reloadWanted { self.reloadWanted = false; self.load() }
                if self.followWanted { self.followWanted = false; self.followNewConversation() }
            }
        }
    }

    /// Where a record begins about `keep` bytes from the end; 0 for a short file. One with pictures
    /// in it is a line of megabytes. When no other record begins soon, it is this one that is read
    /// from its beginning. Reading the file from its own took seconds, and showed the oldest messages.
    static func tailStart(_ url: URL, keep: UInt64) -> UInt64 {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return 0 }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > keep else { return 0 }
        var at = size - keep
        try? handle.seek(toOffset: at)
        let ahead = handle.readData(ofLength: Int(min(keep / 4, 1 << 20)))
        if let newline = ahead.firstIndex(of: 0x0A) { return at + UInt64(newline - ahead.startIndex) + 1 }
        while at > 0 {
            let from = at - min(at, 1 << 20)
            try? handle.seek(toOffset: from)
            let before = handle.readData(ofLength: Int(at - from))
            guard !before.isEmpty else { break }
            if let newline = before.lastIndex(of: 0x0A) { return from + UInt64(newline - before.startIndex) + 1 }
            at = from
        }
        return 0
    }

    private func apply(_ events: [Event]) {
        guard !events.isEmpty else { return }
        // Said just now, not read back from the file.
        let justNow = loaded && left == nil
        var list = blocks
        var touched: Set<Int> = []
        var lookups: [String] = []
        var settings: [(String, String, String)] = []
        func wrote(_ time: Date?) { if let time, time > (lastWrite ?? .distantPast) { lastWrite = time } }
        func append(_ block: ChatBlock) { list.append(block); next += 1 }
        // Only waiting prompts can be replaced. Discover them once per batch,
        // on demand, instead of searching the full history for every prompt.
        lazy var waiting = IndexSet(list.indices.filter { list[$0].isWaiting })
        func pendingIndex(for text: String) -> Int? {
            guard !waiting.isEmpty else { return nil }
            let key = TranscriptParser.matchKey(text)
            return waiting.last { TranscriptParser.matchKey(list[$0].text) == key }
        }
        func echoIndex(for text: String, at time: Date?) -> Int? {
            guard !waiting.isEmpty else { return nil }
            let now = time ?? Date()
            let fresh = waiting.filter { list[$0].time.map { now.timeIntervalSince($0) < 600 } ?? false }
            let key = TranscriptParser.matchKey(text)
            return fresh.first { TranscriptParser.matchKey(list[$0].text) == key } ?? fresh.first
        }
        func finishWaiting(_ index: Int, removed: Bool = false) {
            waiting.remove(index)
            list[index].pending = removed ? .removed : nil
            touched.insert(index)
        }
        // A prompt that waited stands where the agent took it, below what came while it waited:
        // where it was written, it would push its way in above that. Returns its place.
        func take(_ index: Int, newTurn: Bool) -> Int {
            let said: Set<ChatBlock.Kind> = [.user, .assistant, .tools, .thinking, .note, .summary, .todos]
            guard list[(index + 1)...].contains(where: { said.contains($0.kind) && $0.pending == nil }) else {
                finishWaiting(index)
                return index
            }
            finishWaiting(index, removed: true)
            if newTurn, let worked { append(ChatBlock(id: next, kind: .note, text: "Worked for " + worked)) }
            let block = ChatBlock(id: next, kind: .user, text: list[index].text, time: list[index].time, images: list[index].images)
            if let token = awaitingThumbnails.removeValue(forKey: list[index].id) { awaitingThumbnails[block.id] = token }
            sentTexts[block.id] = sentTexts.removeValue(forKey: list[index].id)
            append(block)
            return list.count - 1
        }
        if let left {
            self.left = nil
            branched = copies(left, events)
            repeated = branched
            // Another conversation, or an earlier one again: its records are read as its own.
            if !branched { links = [:]; prompts = []; midTurn = [:]; goal = nil; lastContext = nil }
            // Of a long one gone back to, only the end was read.
            let start = readFrom > 0 ? "New conversation. Its start isn’t shown" : "New conversation"
            append(ChatBlock(id: next, kind: .note, text: branched ? "Branched from here" : start))
        }
        var record: String?
        func prompted(at index: Int) {
            if let record { prompts.append((record, index)) }
        }
        for event in events {
            if repeated { guard case .record = event else { continue } }
            switch event {
            case .record(let id, let parent, let source):
                repeated = links[id] != nil || branched && source != nil
                record = id
                if !repeated { links[id] = (parent, links.count) }
            case .queued(let text, let time):
                // Typed here, it's already echoed and now confirmed; typed in the terminal, it shows now.
                if let index = pendingIndex(for: text) {
                    if list[index].time == nil { list[index].time = time }
                    list[index].pending = .queued
                    touched.insert(index)
                    continue
                }
                var block = ChatBlock(id: next, kind: .user, text: text, time: time)
                block.pending = .queued
                waiting.insert(list.count)
                append(block)
            case .absorbed(let text, let time):
                // Handed to the agent mid-turn: a real prompt from here on, with no record coming.
                // Also one the user had just taken out, when the agent was quicker.
                let key = TranscriptParser.matchKey(text)
                guard let index = (pendingIndex(for: text) ?? dropped.first { TranscriptParser.matchKey(list[$0].text) == key }).map({ take($0, newTurn: false) }) else { continue }
                list[index].time = time ?? list[index].time
                if let record { midTurn[index] = record }
                promptCount += 1
                if firstPrompt == nil { firstPrompt = time }
            case .taken(let text):
                if recalled != nil { recalled?.append(TranscriptParser.matchKey(text)); continue }
                // Taken together with the others waiting; one record with them all follows.
                if let index = pendingIndex(for: text) { takenEchoes.insert(index) }
            case .unqueued(let text):
                guard let index = pendingIndex(for: text) else { continue }
                finishWaiting(index, removed: true)
            case .dequeued:
                dequeues += 1
            case .summary(let text):
                append(ChatBlock(id: next, kind: .summary, text: text))
            case .user(let text, _, let time) where returned.map({ $0.key == TranscriptParser.matchKey(text) && (time ?? Date()) < $0.at }) == true:
                returned = nil
            case .user(let text, let images, let time):
                if let record, let first = leftBehind(by: record, in: list) {
                    commit(list, touched: touched)
                    remove(from: first)
                    list = blocks; touched = []
                    waiting = IndexSet(list.indices.filter { list[$0].isWaiting })
                }
                // A message starts a paused goal again, and moves on from a reached one.
                if goal?.state == .done { goal = nil } else if goal?.state == .paused { goal?.state = .active }
                // Prompts taken all at once arrive as one record: the first keeps it, the rest go.
                var taken = takenEchoes.sorted().filter { list.indices.contains($0) && list[$0].pending != nil }
                takenEchoes = []
                // One taken from the queue: the oldest waiting prompt is the one this record is.
                if taken.isEmpty, dequeues > 0, let oldest = waiting.first {
                    dequeues -= 1
                    taken = [pendingIndex(for: text) ?? oldest]
                }
                if let first = taken.first {
                    for index in taken.dropFirst() { finishWaiting(index, removed: true) }
                    if taken.count > 1 { sentTexts[first] = nil }
                    let first = take(first, newTurn: true)
                    prompted(at: first)
                    list[first].text = text
                    list[first].time = time
                    list[first].images = keep(images)
                    awaitingThumbnails[list[first].id] = nil
                    lastPrompt = time
                    lastWrite = time
                    promptCount += 1
                    if firstPrompt == nil { firstPrompt = time }
                    commandNote = nil
                    continue
                }
                // A prompt echoed from the compose box becomes its real record, in place.
                if let index = echoIndex(for: text, at: time) {
                    if let sent = list[index].time { Timing.mark("prompt-record", tabID, String(format: "%.2fs after echo", Date().timeIntervalSince(sent))) }
                    let index = take(index, newTurn: true)
                    prompted(at: index)
                    list[index].text = text
                    list[index].time = time
                    list[index].images = keep(images)
                    awaitingThumbnails[list[index].id] = nil
                    lastPrompt = time
                    lastWrite = time
                    promptCount += 1
                    if firstPrompt == nil { firstPrompt = time }
                    commandNote = nil
                    continue
                }
                // Close the previous turn with how long the agent worked on it.
                if let worked { append(ChatBlock(id: next, kind: .note, text: "Worked for " + worked)) }
                // Anything still waiting from long before this prompt was never taken: hide it.
                for index in waiting where list[index].time.map({ (time ?? Date()).timeIntervalSince($0) > 600 }) ?? false {
                    finishWaiting(index, removed: true)
                }
                append(ChatBlock(id: next, kind: .user, text: text, time: time, images: keep(images)))
                prompted(at: list.count - 1)
                lastPrompt = time
                lastWrite = time
                promptCount += 1
                if firstPrompt == nil { firstPrompt = time }
                commandNote = nil
            case .assistant(let text, let time, let meta):
                Timing.mark("reply-record", tabID, "\(text.count) chars")
                wrote(time)
                var block = ChatBlock(id: next, kind: .assistant, text: text, messageID: meta?.messageID)
                if let meta {
                    block.model = meta.model
                    block.tokensIn = meta.context
                    block.tokensOut = meta.output
                }
                append(block)
                commandNote = nil
            case .usage(let meta):
                // Claude Code writes one record per content block; the usage repeats on each.
                if let id = meta.messageID, !countedMessages.contains(id) {
                    countedMessages.insert(id)
                    totalOut += meta.output ?? 0
                }
                if let context = meta.context { lastContext = context }
                if let model = meta.model { lastModel = model }
            case .thinking(let text, let time):
                wrote(time)
                append(ChatBlock(id: next, kind: .thinking, text: text))
            case .note(let text):
                append(ChatBlock(id: next, kind: .note, text: text))
            case .woken(let time):
                if let time, let end = lastWrite, time > end { rested += time.timeIntervalSince(end); lastWrite = time }
            case .command(let name, let args):
                command = (name, args)
                commandNote = nil
                if let text = TranscriptParser.describe(command: name, args: args) {
                    commandNote = list.count
                    append(ChatBlock(id: next, kind: .note, text: text))
                }
            case .goal(let mark):
                let after = SessionGoal.after(mark, goal)
                goal = after.goal
                if let note = after.note { append(ChatBlock(id: next, kind: .note, text: note)) }
            case .compacted(let tokens):
                lastContext = tokens
                append(ChatBlock(id: next, kind: .note, text: "Context compacted"))
            case .bridge(let text):
                // What /remote-control did, in place of "Ran /remote-control"; else on its own.
                if let index = commandNote, list.indices.contains(index) {
                    list[index].text = text; touched.insert(index)
                } else if list.last?.text != text {
                    append(ChatBlock(id: next, kind: .note, text: text))
                }
                commandNote = nil
            case .commandOutput(let output):
                // `/goal clear` found none: the bar showed one that is gone.
                if output.hasPrefix("No goal set") { goal = nil }
                if justNow, let command, output.range(of: "^(Set model|Set effort level|Effort level set) to ", options: .regularExpression) != nil {
                    settings.append((command.name, command.args, output))
                }
                // The command's own words, in place of ours, when it said something.
                if let index = commandNote, list.indices.contains(index), let summary = TranscriptParser.commandSummary(output),
                   !list[index].text.hasPrefix("Model changed"), !list[index].text.hasPrefix("Effort changed") {
                    list[index].text = summary
                    touched.insert(index)
                }
                // Claude Code can't restart itself under Remote Control; omux can. Only for a
                // refusal that just happened, not one read back from the file.
                if TranscriptParser.isRestartRefusal(output), justNow {
                    if let index = commandNote, list.indices.contains(index) {
                        list[index].text = "Claude Code can't restart itself while Remote Control is connected. omux restarted it and resumed the conversation; run /remote-control again to reconnect."
                        touched.insert(index)
                    }
                    restartAsked += 1
                }
                commandNote = nil
            case .todos(let todos, let time):
                wrote(time)
                // One list per turn, updated in place as Claude Code rewrites it.
                if let index = list.lastIndex(where: { $0.kind == .todos }),
                   !list[(index + 1)...].contains(where: { $0.kind == .user }) {
                    list[index].todos = todos
                    touched.insert(index)
                } else {
                    append(ChatBlock(id: next, kind: .todos, text: "", todos: todos))
                }
            case .tool(let row, let time):
                wrote(time)
                running.append(row.id)
                if let last = list.indices.last, list[last].kind == .tools, list[last].tools.count < Self.maxToolRows {
                    list[last].tools.append(row)
                    toolRows[row.id] = (last, list[last].tools.count - 1)
                    touched.insert(last)
                } else {
                    append(ChatBlock(id: next, kind: .tools, text: "", tools: [row], claude: true))
                    toolRows[row.id] = (list.count - 1, 0)
                }
                if ["Edit", "Write", "MultiEdit", "NotebookEdit"].contains(row.name), let path = row.path { filesTouched.insert(path) }
            case .agent(let call, let id):
                guard let place = toolRows[call], list.indices.contains(place.block), list[place.block].tools.indices.contains(place.row),
                      ["Agent", "Task", "SendMessage", "Workflow"].contains(list[place.block].tools[place.row].name) else { continue }
                list[place.block].tools[place.row].agent = id
                touched.insert(place.block)
            case .rewrote(let call, let patch):
                guard let place = toolRows[call], list.indices.contains(place.block), list[place.block].tools.indices.contains(place.row) else { continue }
                list[place.block].tools[place.row].unified = patch
                list[place.block].tools[place.row].new = nil
                touched.insert(place.block)
            case .result(let id, let text, let error, let images, let time):
                wrote(time)
                running.removeAll { $0 == id }
                guard let place = toolRows[id], list.indices.contains(place.block),
                      list[place.block].tools.indices.contains(place.row) else { continue }
                var row = list[place.block].tools[place.row]
                row.result = ToolWords.outcome(of: row.name, text: text, error: error, images: images.count)
                row.trouble = error ? ToolWords.trouble(in: text) : nil
                row.output = text.isEmpty ? nil : String(text.prefix(60000))
                row.isError = error
                row.images = keep(images)
                list[place.block].tools[place.row] = row
                touched.insert(place.block)
                if !error, row.path != nil, row.new != nil, row.name == "Edit" || row.name == "MultiEdit" { lookups.append(id) }
            }
        }
        // Most records are Claude Code's own bookkeeping and only have their place. One that says
        // something is news even when it draws nothing: a dialog closed without a choice.
        if list.count != blocks.count || events.contains(where: { if case .record = $0 { false } else { true } }) { commit(list, touched: touched) }
        for id in lookups { lookUpLine(for: id) }
        for (command, args, output) in settings { onSetting?(command, args, output) }
    }

    /// Whether a file begins with a copy of the conversation it was read after, as /branch makes one.
    private func copies(_ left: String, _ events: [Event]) -> Bool {
        for case .record(let id, _, let source?) in events { return source == left || links[id] != nil }
        return false
    }

    /// The record this one follows, if the file has it further up.
    private func before(_ record: String) -> String? {
        guard let link = links[record], let parent = link.parent, let up = links[parent], up.order < link.order else { return nil }
        return parent
    }

    /// Where the blocks start that a prompt leaves behind. After Esc before the first word, and after
    /// /rewind, it follows an earlier record than the last one, and the agent no longer knows what
    /// came in between. Nil when it leaves nothing, or when the records don't show it for certain.
    private func leftBehind(by record: String, in list: [ChatBlock]) -> Int? {
        guard let last = prompts.last, let parent = links[record]?.parent else { return nil }
        if parent.isEmpty {
            // The conversation's first message, taken back before there was an answer.
            let unanswered = !list[last.block...].contains { [.assistant, .tools, .thinking].contains($0.kind) }
            return unanswered && links[last.record]?.parent == "" ? last.block : nil
        }
        var known: Set<String> = [], at: String? = before(record)
        while let here = at {
            if here == last.record { return nil }
            known.insert(here)
            at = before(here)
        }
        // Up from the last prompt to where the two ways part, noting the prompts passed.
        let places = Dictionary(prompts.map { ($0.record, $0.block) }, uniquingKeysWith: { $1 })
        var first: (record: String, block: Int)?
        at = last.record
        while let here = at, !known.contains(here) {
            if let block = places[here] { first = (here, block) }
            at = before(here)
        }
        // All that the prompt follows has to stand above what goes.
        guard at != nil, let first, let end = links[parent], let gone = links[first.record], end.order < gone.order else { return nil }
        return first.block
    }

    // MARK: Going back

    /// The file Claude Code writes the conversation to.
    public var file: URL? { url }

    /// The record Claude Code has of one of the user's messages.
    public func record(of block: Int) -> String? { prompts.last { $0.block == block }?.record ?? midTurn[block] }

    /// The user's first message in the conversation the agent is in now. What is above it was said to
    /// another agent, or before the conversation began anew.
    public var firstMessage: Int? {
        switch provider {
        case .claude: prompts.first?.block
        case .codex: blocks.dropFirst(codexBase).first { $0.kind == .user && $0.turnID != nil }?.id
        case .gemini: blocks.dropFirst(codexBase).first { $0.kind == .user && $0.pending == nil }?.id
        default: nil
        }
    }

    /// Takes a message and what followed it out of view: the agent goes on without them. Claude Code
    /// does so in `file`; without one its conversation starts anew.
    public func leave(from block: Int, goingOnIn file: URL? = nil) {
        guard blocks.indices.contains(block), blocks[block].kind == .user else { return }
        startOver()
        if let record = record(of: block), let gone = links[record]?.order { links = links.filter { $0.value.order < gone } }
        remove(from: block, keepingCards: false)
        lastContext = blocks.last { $0.tokensIn != nil }?.tokensIn
        if promptCount == 0 { firstPrompt = nil }
        if provider == .claude {
            url = file; repeated = false
            offset = file.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? UInt64 } ?? 0
            if file == nil { readFrom = 0; truncated = false; notice = blocks.isEmpty ? "No conversation yet. Send the first message below." : nil }
        }
        if !paused { startReading() }
    }

    /// The conversation as it was before `leave`, in `file` if it is Claude Code's: what went comes
    /// back after what is in view.
    public func comeBack(to file: URL? = nil) {
        startOver()
        if provider == .claude, let file {
            url = file; repeated = !links.isEmpty; settles = true
            offset = Self.tailStart(file, keep: Self.tailBytes); readFrom = offset
            truncated = offset > 0
        }
        if !paused { startReading() }
    }

    /// Whatever was being read belongs to the conversation as it was.
    private func startOver() {
        stopReading()
        generation += 1
        loading = false; reloadWanted = false; followWanted = false; codexReloadPending = false; settles = false
        remainder = Data(); left = nil; branched = false
        codexLive = []; codexOutputs = [:]; codexActivity = []; codexPlan = []
    }

    /// Takes the blocks from `first` on out of the conversation, but for messages that still wait
    /// and omux's own cards: those move up, since a block's id is its place.
    private func remove(from first: Int, keepingCards: Bool = true) {
        var list = Array(blocks[..<first]), places: [Int: Int] = [:]
        for block in blocks[first...] where block.isWaiting || keepingCards && block.kind == .info {
            places[block.id] = list.count
            list.append(ChatBlock(id: list.count, kind: block.kind, text: block.text, time: block.time, images: block.images,
                                  info: block.info, pending: block.pending, rev: blocks[list.count].rev))
        }
        func moved<Value>(_ values: [Int: Value]) -> [Int: Value] {
            Dictionary(uniqueKeysWithValues: values.compactMap { id, value in (id < first ? id : places[id]).map { ($0, value) } })
        }
        sentTexts = moved(sentTexts); awaitingThumbnails = moved(awaitingThumbnails)
        takenEchoes = Set(takenEchoes.compactMap { $0 < first ? $0 : places[$0] })
        dropped = dropped.filter { $0 < first }
        toolRows = toolRows.filter { $0.value.block < first }
        running.removeAll { toolRows[$0] == nil }
        prompts.removeAll { $0.block >= first }
        midTurn = midTurn.filter { $0.key < first }
        promptCount -= blocks[first...].count { $0.kind == .user && $0.pending == nil }
        trimmedUpTo = min(trimmedUpTo, first)
        commandNote = nil; lastPrompt = nil
        next = list.count
        commit(list, touched: Set(first..<list.count))
    }

    /// Images are carried by every change, so only the first few are kept.
    private func keep(_ images: [String]) -> [String] {
        let room = max(0, Self.maxImages - imagesKept)
        let kept = Array(images.prefix(room))
        imagesKept += kept.count
        return kept
    }

    /// Stores the new list, re-encoding only the blocks that changed, and tells the view.
    private func commit(_ list: [ChatBlock], touched: Set<Int>) {
        var list = list
        var changed = touched
        for index in touched where index < encoded.count { list[index].rev += 1 }
        if encoded.count > list.count {
            firstRevision = max(firstRevision, (blocks[list.count...].map(\.rev).max() ?? 0) + 1)
            for json in encoded[list.count...] { encodedBytes -= json.utf8.count }
            encoded.removeLast(encoded.count - list.count)
        }
        for index in encoded.count..<list.count { list[index].rev = max(list[index].rev, firstRevision) }
        let needing = list.indices.filter { $0 >= encoded.count || touched.contains($0) }
        if needing.count > 64 {
            // A first read brings hundreds of blocks at once: encode them across the cores.
            var results = [String](repeating: "", count: needing.count)
            let snapshot = needing.map { list[$0] }
            results.withUnsafeMutableBufferPointer { buffer in
                // concurrentPerform joins before the buffer's lifetime ends. Each
                // worker owns a disjoint range and a single reusable encoder.
                nonisolated(unsafe) let output = buffer
                let batch = 16
                DispatchQueue.concurrentPerform(iterations: (snapshot.count + batch - 1) / batch) { group in
                    let encoder = JSONEncoder()
                    for i in (group * batch)..<min((group + 1) * batch, snapshot.count) {
                        output[i] = (try? encoder.encode(snapshot[i])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
                    }
                }
            }
            for (i, index) in needing.enumerated() { store(results[i], at: index) }
        } else {
            for index in needing { encode(list[index], at: index) }
        }
        changed.formUnion(needing)
        // Over the ceiling: the oldest blocks lose what weighs, back under the retain line. A long
        // run of tool calls is one block, so the newest block is trimmed too, all but its last rows.
        var index = trimmedUpTo
        while encodedBytes > Self.retainCeiling, index < list.count {
            let newest = index == list.count - 1
            if Self.trim(&list[index], keepRows: newest ? Self.keepRows : 0) {
                list[index].rev += 1
                encode(list[index], at: index)
                changed.insert(index)
            }
            if encodedBytes <= Self.retainBytes || newest { break }
            index += 1
        }
        // The newest block gets more rows later, so it is revisited; the ones before it are done.
        trimmedUpTo = max(trimmedUpTo, min(index, max(list.count - 1, 0)))
        blocks = list
        version += 1
        changeLog.append((version, changed.sorted()))
        if changeLog.count > Self.changeLogLength { changeLog.removeFirst(changeLog.count - Self.changeLogLength) }
    }

    private func encode(_ block: ChatBlock, at index: Int) {
        store((try? encoder.encode(block)).map { String(decoding: $0, as: UTF8.self) } ?? "{}", at: index)
    }

    private func store(_ json: String, at index: Int) {
        if index < encoded.count { encodedBytes -= encoded[index].utf8.count; encoded[index] = json } else { encoded.append(json) }
        encodedBytes += json.utf8.count
    }

    /// Drops a block's heavy content, keeping the last `keepRows` tool rows. True when something was dropped.
    private static func trim(_ block: inout ChatBlock, keepRows: Int) -> Bool {
        var dropped = false
        switch block.kind {
        case .tools:
            for i in block.tools.indices where i < block.tools.count - keepRows && !block.tools[i].trimmed && !block.tools[i].running {
                let row = block.tools[i]
                guard row.output != nil || row.old != nil || row.new != nil || row.unified != nil || !row.images.isEmpty else { continue }
                block.tools[i].output = nil
                block.tools[i].old = nil; block.tools[i].new = nil; block.tools[i].unified = nil
                block.tools[i].images = []
                block.tools[i].trimmed = true
                dropped = true
            }
        case .thinking:
            if keepRows == 0, block.text.count > 200 { block.text = String(block.text.prefix(200)) + "…"; dropped = true }
        case .user:
            if !block.images.isEmpty { block.images = []; dropped = true }
        default:
            break
        }
        return dropped
    }

    /// What the page needs to catch up from `version`: the blocks that changed since, or
    /// everything when it has nothing or the log no longer reaches back that far. Nil when
    /// nothing changed. Ids equal indices, so the page keeps blocks in an array by id.
    public func delta(since sent: Int) -> String? {
        guard let (full, ids) = changes(since: sent) else { return nil }
        return Self.update(full: full, total: encoded.count, ids.map { encoded[$0] })
    }

    public static func update(full: Bool, total: Int, from: Int = 0, _ blocks: [String]) -> String {
        "{\"full\":\(full),\"total\":\(total)," + (from > 0 ? "\"from\":\(from)," : "") + "\"blocks\":[" + blocks.joined(separator: ",") + "]}"
    }

    /// The blocks that changed since `sent`, or all of them; nil when none did.
    public func changes(since sent: Int) -> (full: Bool, ids: [Int])? {
        guard sent != version else { return nil }
        // Versions are consecutive, so the log reaches back far enough when its first entry after `sent` is the next one.
        guard sent >= 0, let start = changeLog.firstIndex(where: { $0.version > sent }), changeLog[start].version == sent + 1 else { return (true, Array(encoded.indices)) }
        var set: Set<Int> = []
        for entry in changeLog[start...] { set.formUnion(entry.ids) }
        return (false, set.filter { $0 < encoded.count }.sorted())
    }

    /// A block as it goes to the page.
    public func json(_ index: Int) -> String { encoded[index] }

    /// Where an edit landed, read from the file off the main thread once the result is in.
    private func lookUpLine(for id: String) {
        guard let place = toolRows[id], blocks.indices.contains(place.block),
              blocks[place.block].tools.indices.contains(place.row) else { return }
        let row = blocks[place.block].tools[place.row]
        guard let path = row.path, let new = row.new else { return }
        Task.detached(priority: .utility) {
            guard let line = Self.lineNumber(of: new, in: path) else { return }
            await MainActor.run {
                guard let place = self.toolRows[id], self.blocks.indices.contains(place.block),
                      self.blocks[place.block].tools.indices.contains(place.row) else { return }
                var list = self.blocks
                list[place.block].tools[place.row].line = line
                self.commit(list, touched: [place.block])
            }
        }
    }

    /// The line the written text starts on; nil for big files or text not found.
    nonisolated private static func lineNumber(of text: String, in path: String) -> Int? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path), (attributes[.size] as? Int ?? 0) < 2_000_000,
              let data = FileManager.default.contents(atPath: path), let contents = String(data: data, encoding: .utf8) else { return nil }
        let probe = text.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? text
        guard !probe.trimmingCharacters(in: .whitespaces).isEmpty, let range = contents.range(of: probe) else { return nil }
        return contents[..<range.lowerBound].filter { $0 == "\n" }.count + 1
    }

    /// Feeds transcript records straight in, for tests and for anything that already has them.
    public func ingest(_ objects: [[String: Any]]) {
        apply(objects.flatMap { TranscriptParser.placedEvents(of: $0) })
        // As after a file's first read: what comes next is live.
        loaded = true
    }

    /// Shows an overview omux built from the agent's files, in place of the terminal dialog.
    @discardableResult
    public func show(_ overview: AgentConfig.Overview) -> Int {
        var list = blocks
        let id = next
        list.append(ChatBlock(id: id, kind: .info, text: "", info: overview)); next += 1
        commit(list, touched: [])
        return id
    }

    /// Redraws an overview after an action changed what it shows.
    public func update(info id: Int, with overview: AgentConfig.Overview) {
        guard let index = blocks.firstIndex(where: { $0.id == id && $0.kind == .info }) else { return }
        var list = blocks
        list[index].info = overview
        commit(list, touched: [index])
    }

    /// Shows a prompt the moment it's sent, marked queued when the agent is mid-turn; the
    /// agent's own record of it replaces it in place when it takes it.
    public func echo(_ text: String, queued: Bool) {
        var list = blocks
        var touched: Set<Int> = []
        // The previous turn closes here, where its record would otherwise close it.
        if !queued, let worked {
            // Codex's list is built anew on each read: a note in it would have to keep its place.
            if provider == .codex, let prompt = list.lastIndex(where: { $0.kind == .user && $0.pending == nil }) {
                list[prompt].worked = worked
                touched.insert(prompt)
            } else {
                list.append(ChatBlock(id: next, kind: .note, text: "Worked for " + worked)); next += 1
            }
            lastPrompt = nil
        }
        let inline = TranscriptParser.inlineImages(in: text, thumbnails: false)
        var block = ChatBlock(id: next, kind: .user, text: inline.text, time: Date())
        // "queuing" until Claude Code's own queue record confirms it; then it can be reordered.
        block.pending = queued ? .queuing : .sent
        list.append(block); next += 1
        commit(list, touched: touched)
        Timing.mark("echo", tabID, queued ? "queued" : "sent")
        // Image paths came out of the text: their thumbnails follow, made off the main thread.
        if inline.text != text { sentTexts[block.id] = text; addThumbnails(of: text, to: block) }
    }

    // MARK: Changing the queue

    /// A waiting message as it was sent, its images as paths. nil for one with images that was
    /// written in the terminal: only the agent has those.
    public func sentText(_ id: Int) -> String? {
        guard blocks.indices.contains(id) else { return nil }
        return sentTexts[id] ?? (blocks[id].text.contains("[Image #") ? nil : blocks[id].text)
    }

    /// A message as it was sent, for whoever can't see its pictures. Only Codex's records keep
    /// that: one of Claude Code's can hold several messages.
    public func fullText(_ block: ChatBlock) -> String {
        block.messageID == nil ? block.text : sentTexts[block.id] ?? block.text
    }

    /// Puts the waiting messages in another order, without those that aren't in it. The places
    /// stay, since a block's id is its place; what stands there changes.
    public func arrangeQueue(_ order: [Int]) {
        let places = blocks.indices.filter { blocks[$0].kind == .user && blocks[$0].pending == .queued }
        guard Set(order).isSubset(of: places), Set(order).count == order.count else { return }
        var list = blocks, texts = sentTexts, thumbnails = awaitingThumbnails
        let gone = places.filter { !order.contains($0) }
        for (place, id) in zip(places, order + gone) {
            list[place] = ChatBlock(id: place, kind: .user, text: blocks[id].text, time: blocks[id].time, images: blocks[id].images)
            list[place].pending = gone.contains(id) ? .removed : .queued
            if gone.contains(id) { dropped.insert(place) }
            texts[place] = sentTexts[id]
            thumbnails[place] = awaitingThumbnails[id]
        }
        sentTexts = texts; awaitingThumbnails = thumbnails
        commit(list, touched: Set(places))
    }

    /// The agent is about to give its queue back; until `endRecall` what it gives back isn't on
    /// its way to the agent. The waiting messages can't be changed meanwhile.
    public func startRecall() {
        recalled = []
        setQueue(from: .queued, to: .queuing) { _ in true }
    }

    /// Whether a message was taken out that the agent still has.
    public var hasDropped: Bool { !dropped.isEmpty }

    /// Whether everything that waited, or was taken out of the order, has come back.
    public var hasRecalledAll: Bool {
        guard let recalled else { return false }
        return recalled.count >= blocks.count { $0.kind == .user && $0.pending == .queuing } + dropped.count
    }

    /// The messages that came back, in the order wanted now, to be sent again. What didn't come
    /// back still waits, or the agent has taken it.
    public func endRecall() -> [String] {
        guard var back = recalled else { return [] }
        recalled = nil; dropped = []
        var texts: [String] = [], kept: Set<Int> = []
        for block in blocks where block.kind == .user && block.pending == .queuing {
            guard let index = back.firstIndex(of: TranscriptParser.matchKey(block.text)) else { kept.insert(block.id); continue }
            back.remove(at: index)
            texts.append(sentTexts[block.id] ?? block.text)
        }
        setQueue(from: .queuing, to: .queued) { kept.contains($0) }
        return texts
    }

    private func setQueue(from old: ChatBlock.Pending, to new: ChatBlock.Pending, where matches: (Int) -> Bool) {
        var list = blocks
        let touched = list.indices.filter { list[$0].kind == .user && list[$0].pending == old && matches($0) }
        guard !touched.isEmpty else { return }
        for index in touched { list[index].pending = new }
        commit(list, touched: Set(touched))
    }

    /// Decoding a screenshot takes a good part of a second: the bubble shows its text at once
    /// and its images when they're ready. Once the agent's record has taken the block, its
    /// images are the record's, as when the thumbnails came with the echo; a prompt absorbed
    /// mid-turn has no record coming and keeps the echo's.
    private func addThumbnails(of text: String, to echo: ChatBlock) {
        let generation = generation, token = UUID()
        awaitingThumbnails[echo.id] = token
        thumbnailWork = Task.detached(priority: .userInitiated) {
            let images = TranscriptParser.inlineImages(in: text).images
            await MainActor.run {
                guard self.generation == generation, let id = self.awaitingThumbnails.first(where: { $0.value == token })?.key else { return }
                self.awaitingThumbnails[id] = nil
                guard !images.isEmpty, self.blocks.indices.contains(id), self.blocks[id].kind == .user else { return }
                var list = self.blocks
                list[id].images = self.keep(images)
                self.commit(list, touched: [id])
            }
        }
    }

    /// Whether a prompt was sent that the agent hasn't taken yet, as far as is known.
    public var hasUnsent: Bool { blocks.contains(where: \.isWaiting) }
    /// What of the user's still waits for the agent, as it was sent.
    public var unsent: [String] { blocks.filter(\.isWaiting).map { sentTexts[$0.id] ?? $0.text } }
    /// How many messages the user has written here, those that still wait included.
    public var written: Int { blocks.count { $0.kind == .user && $0.pending != .removed } }

    /// Pulls back prompts the agent never took: their echoes go, and the texts come back as they
    /// were sent, for the compose box. Only `these`, or all of them `besides` some others. Not one
    /// that went to Codex's app-server: whether that was read is known there.
    @discardableResult
    public func takeUnsent(_ these: [String]? = nil, besides others: [String] = []) -> [String] {
        var wanted = these.map { $0.map(Self.key) }, kept = others.map(Self.key)
        let taken = blocks.indices.filter { index in
            guard blocks[index].isWaiting, blocks[index].messageID == nil else { return false }
            let key = TranscriptParser.matchKey(blocks[index].text)
            if let place = kept.firstIndex(of: key) { kept.remove(at: place); return false }
            guard wanted != nil else { return true }
            guard let place = wanted?.firstIndex(of: key) else { return false }
            wanted?.remove(at: place)
            return true
        }
        guard !taken.isEmpty else { return [] }
        let texts = taken.map { sentTexts[$0] ?? blocks[$0].text }
        var list = blocks
        for index in taken { list[index].pending = .removed }
        commit(list, touched: Set(taken))
        return texts
    }

    /// What a prompt has in common with its echo, which shows its images as pictures.
    private static func key(_ text: String) -> String {
        TranscriptParser.matchKey(TranscriptParser.inlineImages(in: text, thumbnails: false).text)
    }

    /// The agent gave its last prompt back unanswered: it isn't part of the conversation, also
    /// when its record is only read after this.
    public func takeBack(_ text: String) {
        let key = Self.key(text)
        returned = (key, Date())
        guard let index = blocks.lastIndex(where: { $0.kind == .user && $0.pending != .removed && TranscriptParser.matchKey($0.text) == key }),
              !blocks[(index + 1)...].contains(where: { $0.kind == .assistant || $0.kind == .tools }) else { return }
        var list = blocks
        list[index].pending = .removed
        commit(list, touched: [index])
    }

    private nonisolated static let ownMessage = "omux-"

    /// An ID for a message omux hands to Codex's app-server; the record of the message has it too.
    public nonisolated static func newMessageID() -> String { ownMessage + UUID().uuidString.lowercased() }

    /// The waiting message went to Codex as `id`.
    public func nameEcho(_ text: String, _ id: String) {
        guard let echo = blocks.first(where: { $0.isWaiting && $0.messageID == nil && (sentTexts[$0.id] ?? $0.text) == text }) else { return }
        blocks[echo.id].messageID = id
    }

    /// Codex never read these.
    public func dismissEchoes(_ ids: [String]) {
        for echo in blocks where echo.isWaiting && ids.contains(echo.messageID ?? "") { dismissEcho(echo.id) }
    }

    /// Whether a prompt still shows as waiting in the agent's queue.
    public var hasQueuedEchoes: Bool { blocks.contains { $0.kind == .user && ($0.pending == .queued || $0.pending == .queuing) } }

    /// Called once the agent has been idle for a moment. An agent with a prompt in its queue
    /// starts on it at once, so whatever still shows as queued then was taken without a record
    /// this reader matched: the prompts stand as sent, where they are, and no label waits on a
    /// record that isn't coming. Codex's app-server says of each one what became of it.
    public func settleQueue() {
        var list = blocks
        var touched: Set<Int> = []
        for index in list.indices where list[index].inQueue && list[index].messageID == nil {
            // Pulled back in the terminal and never sent.
            list[index].pending = takenEchoes.contains(index) ? .removed : nil
            touched.insert(index)
        }
        guard !touched.isEmpty else { return }
        takenEchoes = []; dequeues = 0
        commit(list, touched: touched)
    }

    /// A prompt that waited goes to an agent at rest: it stands as sent, below what is there by
    /// now, before the turn it starts shows any sign of work.
    public func sendEcho(_ text: String) {
        let key = Self.key(text)
        guard let waiting = blocks.first(where: { $0.inQueue && TranscriptParser.matchKey($0.text) == key }) else { return }
        dismissEcho(waiting.id)
        echo(text, queued: false)
    }

    /// Whether the agent's own record has a message typed into it at `typed`: as a prompt, or in
    /// its queue. Its text there can differ, with images as numbers.
    public func hasTaken(_ text: String, typed: Date) -> Bool {
        let key = Self.key(text)
        var taken = false
        for block in blocks where block.kind == .user && block.pending != .removed {
            let same = TranscriptParser.matchKey(block.text) == key
            switch block.pending {
            case .sent, .queuing: if same { return false }
            case .queued: taken = taken || same
            default:
                guard let time = block.time else { continue }
                taken = taken || time > typed.addingTimeInterval(-0.5) || same && time > typed.addingTimeInterval(-600)
            }
        }
        return taken
    }

    /// It didn't get there: it waits again.
    public func holdEcho(_ text: String) {
        let key = Self.key(text)
        guard let sent = blocks.last(where: { $0.kind == .user && $0.pending == .sent && TranscriptParser.matchKey($0.text) == key }) else { return }
        var list = blocks
        list[sent.id].pending = .queuing
        commit(list, touched: [sent.id])
    }

    /// Drops a queued prompt the user pulled back: the block stays, hidden, since ids are positions.
    public func dismissEcho(_ id: Int) {
        guard blocks.indices.contains(id), blocks[id].pending != nil else { return }
        var list = blocks
        list[id].pending = .removed
        commit(list, touched: [id])
    }

    /// The conversation so far as markdown for the next agent: prompts, replies, the tools
    /// used and the files touched, newest turns kept whole when it has to be cut.
    /// The last thing the user asked for, for the next agent to carry on from. Not a hand-off
    /// prompt omux wrote on an earlier switch: those would nest.
    public var lastRequest: String? {
        blocks.last { $0.kind == .user && $0.pending == nil && !Self.ownWords(fullText($0)).isEmpty }.map { Self.ownWords(fullText($0)) }
    }

    /// What follows omux's part of a hand-off prompt: the last request again, or a new message.
    public nonisolated static let handoffCarriesOn = " Then carry on from the last request: "
    public nonisolated static let handoffGoesOn = " Then go on with this message: "

    /// What the user wrote of a prompt: all of it, or the message that a hand-off came with.
    public nonisolated static func ownWords(_ text: String) -> String {
        guard isHandoffPrompt(text) else { return text }
        return text.range(of: handoffGoesOn).map { String(text[$0.upperBound...]) } ?? ""
    }

    /// Whether a prompt is one omux wrote to hand a conversation to the next agent.
    public nonisolated static func isHandoffPrompt(_ text: String) -> Bool {
        text.hasPrefix("Continue my work from a conversation with ") || text.hasPrefix("I continued this work with ")
    }

    public func handoff(from agent: String, recent: Bool = false, limit: Int = 60_000) -> String {
        var parts: [String] = []
        for block in blocks[(recent ? switchIndex : 0)...] {
            switch block.kind {
            case .user where block.pending == nil && !fullText(block).isEmpty:
                parts.append("**User:** " + fullText(block))
            case .assistant where !block.text.isEmpty:
                parts.append("**\(agent):** " + block.text)
            case .tools:
                let rows = block.tools.prefix(14).map { row -> String in
                    var line = row.name + (row.detail.isEmpty ? "" : " " + row.detail)
                    if let result = row.result, !result.isEmpty, result != "Done" { line += " → " + result }
                    return line
                }
                if !rows.isEmpty { parts.append("_Tools:_ " + rows.joined(separator: " · ") + (block.tools.count > 14 ? " · …" : "")) }
            case .summary:
                parts.append("**Earlier context (summary):**\n" + block.text)
            case .todos:
                parts.append("_Todos:_ " + block.todos.map { "[\($0.status == "completed" ? "x" : " ")] \($0.text)" }.joined(separator: " · "))
            default:
                break
            }
        }
        var kept: [String] = []
        var size = 0
        for part in parts.reversed() {
            if size + part.count > limit, !kept.isEmpty { kept.append("_(earlier turns left out)_"); break }
            kept.append(part); size += part.count
        }
        let files = filesTouched.sorted().map { "- " + $0 }.joined(separator: "\n")
        let about = recent
            ? "Written by omux when this session switched back to you. This is what happened with \(agent) in this folder since your last turn, oldest first. Continue from the last request; don't redo what's done."
            : "Written by omux when this session switched agents. This is the conversation so far in this folder, oldest first. Continue from the last request; don't redo what's done."
        return "# Hand-off from \(agent)\n\n\(about)\n\n"
            + (files.isEmpty ? "" : "## Files touched\n\(files)\n\n") + "## Conversation\n\n" + kept.reversed().joined(separator: "\n\n") + "\n"
    }

    /// Where the current agent's turns begin: after the last hand-over line, else the start.
    private var switchIndex: Int {
        blocks.lastIndex { $0.kind == .note && $0.text.hasPrefix("Continued with") }.map { $0 + 1 } ?? 0
    }

    /// Whether anything happened since the last hand-over, so a return has something to hand back.
    public var hasTurnsSinceSwitch: Bool {
        blocks[switchIndex...].contains { ($0.kind == .user && $0.pending == nil) || $0.kind == .assistant || $0.kind == .tools }
    }

    /// A line between messages, for what an action did.
    public func note(_ text: String) {
        var list = blocks
        list.append(ChatBlock(id: next, kind: .note, text: text)); next += 1
        commit(list, touched: [])
    }

    private static func worked(from start: Date, to end: Date) -> String? {
        end.timeIntervalSince(start) >= 2 ? duration(end.timeIntervalSince(start)) : nil
    }

    /// "48s", "1m 48s", "1h 02m".
    public static func duration(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded())
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m \(s % 60)s" }
        return String(format: "%dh %02dm", s / 3600, s % 3600 / 60)
    }

    // MARK: Gemini

    /// Gemini sends history and live output over the same ACP stream. Apply a replay
    /// in one commit and coalesce live text chunks without rebuilding previous turns.
    public func geminiUpdates(_ updates: [[String: Any]], history: Bool = false) {
        guard provider == .gemini, !updates.isEmpty else { return }
        var list = blocks, touched = Set<Int>()
        // The prompts a history shows images for: the newest, as many as the page keeps.
        var pictured: [(text: String, id: Int)] = []
        func append(_ kind: ChatBlock.Kind, _ text: String) {
            // A prompt queued meanwhile stands behind the reply being written, not in the middle of it.
            if !history, kind == .assistant || kind == .thinking, let index = list.lastIndex(where: { $0.kind != .user || $0.pending == nil }),
               list[index].kind == kind {
                list[index].text += text
                touched.insert(index)
            } else {
                list.append(ChatBlock(id: list.count, kind: kind, text: text, time: history ? nil : Date()))
            }
        }
        for update in updates {
            let text = (update["content"] as? [String: Any])?["text"] as? String ?? ""
            switch update["sessionUpdate"] as? String {
            case "user_message_chunk":
                guard GeminiHistory.isUserText(text) else { continue }
                let prompt = GeminiHistory.prompt(text), shown = TranscriptParser.inlineImages(in: prompt, thumbnails: false).text
                if shown != prompt { pictured.append((prompt, list.count)) }
                append(.user, shown)
                promptCount += 1
                if !history { lastPrompt = Date(); if firstPrompt == nil { firstPrompt = lastPrompt } }
            case "agent_message_chunk":
                if !text.isEmpty && !text.hasPrefix("[MODE_UPDATE] ") { append(.assistant, text) }
            case "agent_thought_chunk":
                if !text.isEmpty { append(.thinking, text) }
            case "usage_update":
                if let used = update["used"] as? Int { lastContext = used }
            case "tool_call", "tool_call_update":
                guard let id = update["toolCallId"] as? String else { continue }
                let index = list.lastIndex { $0.kind == .tools && $0.tools.first?.id == id }
                var row = index.flatMap { list[$0].tools.first } ?? ToolRow(id: id, name: update["kind"] as? String ?? "Tool", detail: "")
                if let title = update["title"] as? String { row.detail = title }
                for part in update["content"] as? [[String: Any]] ?? [] {
                    if part["type"] as? String == "diff" {
                        row.path = part["path"] as? String
                        row.old = part["oldText"] as? String
                        row.new = part["newText"] as? String
                    } else if let output = (part["content"] as? [String: Any])?["text"] as? String {
                        row.output = String(output.prefix(60_000))
                    }
                }
                if let state = update["status"] as? String, state == "failed" || state == "completed" {
                    row.isError = state == "failed"
                    row.result = row.isError ? "Failed" : "Done"
                    row.trouble = row.isError ? row.output.flatMap(ToolWords.trouble) : nil
                    if let path = row.path, !row.isError { filesTouched.insert(path) }
                }
                if let index {
                    list[index].tools = [row]; touched.insert(index)
                } else {
                    list.append(ChatBlock(id: list.count, kind: .tools, text: "", tools: [row]))
                }
            default: break
            }
        }
        guard list.count != blocks.count || !touched.isEmpty else { return }
        next = list.count
        if notice != nil { notice = nil }
        if !history { lastWrite = Date() }
        commit(list, touched: touched)
        for item in pictured.suffix(Self.maxImages) { addThumbnails(of: item.text, to: blocks[item.id]) }
    }

    /// Shows a prompt sent to Gemini at once; no record of it follows.
    public func geminiPrompt(_ text: String) {
        guard provider == .gemini else { return }
        let shown = TranscriptParser.inlineImages(in: text, thumbnails: false).text
        let block = ChatBlock(id: next, kind: .user, text: shown, time: Date())
        next += 1
        promptCount += 1
        lastPrompt = block.time
        lastWrite = block.time
        if firstPrompt == nil { firstPrompt = lastPrompt }
        if notice != nil { notice = nil }
        commit(blocks + [block], touched: [])
        if shown != text { addThumbnails(of: text, to: block) }
    }

    /// Shows a prompt omux holds until Gemini's turn ends, and returns its block. Its images
    /// follow when it is sent.
    public func queueForGemini(_ text: String) -> Int {
        var block = ChatBlock(id: next, kind: .user, text: TranscriptParser.inlineImages(in: text, thumbnails: false).text, time: Date())
        block.pending = .queued
        next += 1
        commit(blocks + [block], touched: [])
        return block.id
    }

    public func geminiUsage(model: String?, output: Int) {
        guard provider == .gemini else { return }
        lastModel = model
        totalOut += max(0, output)
    }

    // MARK: Codex

    /// What the app-server says the thread did: a read follows at once, and the reply's text
    /// shows as it streams, so the answer is in view when the turn ends, not a poll later.
    private func codexEvent(_ event: CodexTranscriptEvent) {
        guard provider == .codex else { return }
        switch event {
        case .delta(let item, let text, let plan):
            codexDelta(item: item, text: text, plan: plan)
        case .item(let id, let type, let completed):
            if completed { finishCodexLive(id); codexOutputs[id] = nil }
            // What is still unfinished when the next message begins was cut off: written anew after a
            // lost connection, dropped for a message of the user's.
            else if type == "agentMessage" || type == "userMessage" { codexLive = [] }
            loadCodex()
        case .turn(let completed):
            if !codexLive.isEmpty { codexLive = []; codexWritten += 1 }
            codexActivity.removeAll { !CodexTranscriptEvent.outlivesTurn($0) }
            codexOutputs = codexOutputs.filter { id, _ in codexActivity.contains { $0["id"] as? String == id } }
            if !completed { codexPlan = [] }
            loadCodex()
        case .ended:
            codexOutputs = [:]; codexActivity = []
        case .activity(let item):
            guard let id = item["id"] as? String, let type = item["type"] as? String,
                  ["commandExecution", "fileChange", "mcpToolCall", "webSearch", "imageGeneration"].contains(type) else { return }
            if let index = codexActivity.firstIndex(where: { $0["id"] as? String == id }) { codexActivity[index] = item }
            else { codexActivity.append(item) }
        case .output(let item, let text):
            codexOutputs[item] = String(((codexOutputs[item] ?? "") + text).suffix(Self.liveOutput))
            // A build prints hundreds of lines a second; the page is drawn a few times.
            guard !codexOutputDue else { return }
            codexOutputDue = true
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(200))
                self?.showCodexOutput()
            }
        case .plan(let steps):
            guard steps != codexPlan else { return }
            codexPlan = steps
            loadCodex()
        case .usage(let context, let window):
            if lastContext != context { lastContext = context }
            if let window, contextWindow != window { contextWindow = window }
        }
    }

    private static let liveOutput = 3000

    /// Puts what the running commands printed on their rows.
    private func showCodexOutput() {
        codexOutputDue = false
        guard provider == .codex, !paused, !codexOutputs.isEmpty else { return }
        var list = blocks
        var touched: Set<Int> = []
        for index in list.indices.suffix(40) where list[index].kind == .tools {
            for row in list[index].tools.indices where list[index].tools[row].running {
                guard let output = codexOutputs[list[index].tools[row].id], list[index].tools[row].output != output else { continue }
                list[index].tools[row].output = output
                touched.insert(index)
            }
        }
        if !touched.isEmpty { commit(list, touched: touched) }
    }

    /// A piece of the reply Codex is writing: shown at the end, and replaced by the thread's own
    /// record of the message when it completes.
    public func codexDelta(item: String, text: String, plan: Bool = false) {
        let at = codexLive.firstIndex { $0.id == item } ?? codexLive.count
        if at == codexLive.count { codexLive.append(CodexDraft(id: item, plan: plan)) }
        codexLive[at].text += text
        guard !paused else { return }
        var list = blocks
        if let index = codexLive[at].block, list.indices.contains(index), list[index].kind == .assistant {
            list[index].text = codexLive[at].text
            commit(list, touched: [index])
        } else {
            // The prompt it answers may be in the read under way, which brings both. Before it,
            // the reply would stand under the turn before, and move a moment later.
            if loading, list.contains(where: \.isWaiting) { return }
            showCodexLive(at, in: &list)
            commit(list, touched: [])
        }
        next = blocks.count
    }

    private func showCodexLive(_ at: Int, in list: inout [ChatBlock]) {
        list.append(ChatBlock(id: list.count, kind: .assistant, text: codexLive[at].text))
        list[list.count - 1].plan = codexLive[at].plan
        codexLive[at].block = list.count - 1
    }

    /// This one is written: the thread has it whole. A plan waits for the message around it, which
    /// began before it and is saved after it.
    private func finishCodexLive(_ id: String) {
        guard let at = codexLive.firstIndex(where: { $0.id == id }) else { return }
        codexLive[at].done = true
        codexLive.removeFirst(codexLive.prefix(while: \.done).count)
        codexWritten += 1
    }

    /// A long thread is read page by page up to about a thousand items, like the end of a long file.
    private static let codexPages = 10

    /// The thread's items, oldest first: its newest page, and the ones before it that aren't known.
    private func readCodex(_ thread: String) async throws -> (items: [[String: Any]], startsLater: Bool) {
        guard let codex else { return ([], false) }
        var page = try await codex.transcriptPage(threadID: thread, tabID: tabID, before: nil)
        var items = page.items
        for _ in 1..<Self.codexPages {
            guard let older = page.older else { break }
            if let first = items.first?["id"] as? String, let known = codexItems.lastIndex(where: { $0["id"] as? String == first }) {
                return (codexItems[..<known] + items, codexStartsLater)
            }
            page = try await codex.transcriptPage(threadID: thread, tabID: tabID, before: older)
            items = page.items + items
        }
        return (items, page.older != nil)
    }

    /// Codex keeps the thread; its app-server lists the items, and the list is rebuilt from them each
    /// time. A read asked for while one is in flight follows it. Prompts echoed from the box that
    /// the thread doesn't list yet, and the reply still streaming in, stay at the end.
    private func loadCodex() {
        guard !paused else { return }
        guard !loading else { codexReloadPending = true; return }
        guard let thread = codexThread() else {
            if blocks.isEmpty { notice = "No conversation yet. Send the first message below." }
            loaded = true
            return
        }
        loading = true
        if codexItemsThread != thread { codexItems = []; codexMade = [:] }
        codexAtRest = codex?.isConnected(tabID) != true
        let generation = generation, written = codexWritten
        Task {
            defer {
                if generation == self.generation, codexReloadPending { codexReloadPending = false; loadCodex() }
            }
            do {
                let read = try await readCodex(thread)
                guard generation == self.generation else { return }
                loading = false
                (codexItems, codexStartsLater) = read; codexItemsThread = thread
                // A reply was over since: the read that follows has it, and needs only the newest page.
                guard written == codexWritten else { return }
                loaded = true
                var items = read.items
                if codexBase == 0, truncated != codexStartsLater { truncated = codexStartsLater }
                if let skip = codexSkipThrough, let index = items.lastIndex(where: { $0["id"] as? String == skip }) {
                    items.removeFirst(index + 1)
                }
                if let last = items.last?["id"] as? String { codexLastItem = last }
                if !codexActivity.isEmpty {
                    let listed = Set(items.compactMap { $0["id"] as? String })
                    codexActivity.removeAll { listed.contains($0["id"] as? String ?? "") }
                    items += codexActivity
                }
                let base = min(codexBase, blocks.count)
                // Settings cards and action results belong to omux. The server never echoes
                // them back. Keep their positions so buttons still address the same card.
                var list = Array(blocks.prefix(base))
                let sameThread = codexReadThread == nil || codexReadThread == thread
                let previous = sameThread ? blocks[base...] : blocks[base..<base]
                // A message takes over the pictures its echo shows.
                for echo in previous where echo.isWaiting && !echo.images.isEmpty {
                    guard let item = items.last(where: { $0["clientId"] as? String == echo.messageID }), let id = item["id"] as? String else { continue }
                    if codexMade[id] == nil { codexMade[id] = CodexMade(images: echo.images) }
                }
                var texts = sentTexts.filter { $0.key < base }
                let turn = Self.appendCodex(items, skipping: Set(codexLive.map(\.id)), outputs: codexOutputs, local: codex?.isLocal(tabID) == true,
                                            made: &codexMade, sent: &texts, to: &list, keeping: previous)
                makeCodexPictures(items, opening: codexReadThread != thread)
                // What a step printed and changed is on its rows now; it isn't kept twice.
                for index in codexItems.indices where codexMade[codexItems[index]["id"] as? String ?? ""]?.rows != nil {
                    for key in ["aggregatedOutput", "changes", "result"] { codexItems[index][key] = nil }
                }
                let files = Set(list[base...].lazy.flatMap(\.tools).filter { $0.unified != nil && $0.result != nil && !$0.isError }.compactMap(\.path))
                if !files.isSubset(of: filesTouched) { filesTouched.formUnion(files) }
                if !codexPlan.isEmpty {
                    Self.keepLocalCards(in: &list, from: previous)
                    list.append(ChatBlock(id: list.count, kind: .todos, text: "", todos: codexPlan))
                }
                // A settings card can follow a prompt the server hasn't recorded yet.
                var echoes = blocks[base...].filter(\.isWaiting)
                if !echoes.isEmpty {
                    Self.reconcileCodexPrompts(&echoes, items: items, records: list[base...], previous: previous, firstRead: codexReadThread != thread)
                }
                codexReadThread = thread
                // The next message closes the turn before it, as in `echo`.
                let closed = echoes.contains { $0.pending == .sent }
                if closed, let turn, let start = list[turn.prompt].time, let end = turn.end { list[turn.prompt].worked = Self.worked(from: start, to: end) }
                let asked = closed ? nil : turn.flatMap { list[$0.prompt].time }
                if lastPrompt != asked { lastPrompt = asked }
                if let end = turn?.end, lastWrite != end { lastWrite = end }
                if firstPrompt == nil, let first = list.first(where: { $0.kind == .user })?.time { firstPrompt = first }
                for at in codexLive.indices {
                    codexLive[at].block = nil
                    guard echoes.isEmpty || !codexReloadPending else { continue }
                    Self.keepLocalCards(in: &list, from: previous)
                    showCodexLive(at, in: &list)
                }
                // Its text as sent and thumbnails still being made follow an echo to its new place.
                var awaiting: [Int: UUID] = [:]
                for echo in echoes {
                    Self.keepLocalCards(in: &list, from: previous)
                    var block = ChatBlock(id: list.count, kind: .user, text: echo.text, time: echo.time, images: echo.images, messageID: echo.messageID)
                    block.pending = echo.pending
                    awaiting[block.id] = awaitingThumbnails[echo.id]
                    texts[block.id] = sentTexts[echo.id]
                    list.append(block)
                }
                awaitingThumbnails = awaiting
                sentTexts = texts
                // A shorter thread or a dismissed echo may leave a gap before a card.
                if list.count < previous.endIndex {
                    for card in previous[list.count...] where card.kind == .info || card.kind == .note {
                        list.append(ChatBlock(id: list.count, kind: card.kind, text: card.text, info: card.info))
                    }
                }
                // Items keep their place, so only the ones that changed are re-encoded. A rebuilt
                // block starts at revision 0: it takes the revision of the block in its place
                // first, so an unchanged item compares equal however often that block changed
                // before, and `commit` moves the revision of only the ones that differ.
                var touched: Set<Int> = []
                for index in list.indices where index < blocks.count {
                    list[index].rev = blocks[index].rev
                    // What was dropped for its weight stays dropped.
                    if index < trimmedUpTo { _ = Self.trim(&list[index], keepRows: 0) }
                    if list[index] != blocks[index] { touched.insert(index) }
                }
                if list != blocks {
                    promptCount = list.filter { $0.kind == .user }.count
                    commit(list, touched: touched)
                }
                // Echoes and notes take the next id after the items.
                next = blocks.count
                notice = nil
            } catch {
                guard generation == self.generation else { return }
                loading = false; loaded = true
                if blocks.isEmpty { notice = Self.unavailableNotice }
            }
        }
    }

    /// Takes out the echoes whose records are there by now. One that went over the app-server is
    /// told by its ID, one typed into Codex's own screen by its order among the rest.
    private static func reconcileCodexPrompts(_ echoes: inout [ChatBlock], items: [[String: Any]], records: ArraySlice<ChatBlock>,
                                              previous: ArraySlice<ChatBlock>, firstRead: Bool) {
        let messages = items.filter { $0["type"] as? String == "userMessage" }
        let ids = Set(messages.compactMap { $0["clientId"] as? String })
        echoes.removeAll { ids.contains($0.messageID ?? "") }
        let named = Set(messages.filter { ($0["clientId"] as? String)?.hasPrefix(ownMessage) == true }.compactMap { $0["id"] as? String })
        let ordered = echoes.filter { $0.messageID == nil }
        let prompts = records.filter { $0.kind == .user }
        guard !prompts.isEmpty, !ordered.isEmpty else { return }
        let last = previous.last { $0.kind == .user && $0.pending == nil }
        let taken: Int
        // Codex returns a sliding window of items. A new prompt can replace an
        // older one without increasing the number of prompts in the window.
        if let id = last?.messageID, let index = prompts.lastIndex(where: { $0.messageID == id }) {
            // Repeated prompts are distinct. A re-read of the same item takes nothing.
            taken = prompts[(index + 1)...].count { !named.contains($0.messageID ?? "") }
        } else {
            let records = prompts.filter { !named.contains($0.messageID ?? "") }
            if !firstRead && last == nil {
                taken = records.count
            } else {
                // First read, no overlap, or a server without item IDs. Match only
                // the trailing records, never consume a draft just because history loaded.
                let oldCount = previous.lazy.filter { $0.kind == .user && $0.pending == nil }.count
                let limit = !firstRead && last?.messageID == nil ? max(0, prompts.count - oldCount) : prompts.count
                taken = stride(from: min(limit, records.count, ordered.count), through: 1, by: -1).first { count in
                    zip(ordered.prefix(count), records.suffix(count)).allSatisfy { echo, record in
                        let text = echo.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        // Local echoes display image paths as thumbnails.
                        return text == record.text || TranscriptParser.inlineImages(in: record.text, thumbnails: false).text == text
                    }
                } ?? 0
            }
        }
        let gone = Set(ordered.prefix(taken).map(\.id))
        echoes.removeAll { gone.contains($0.id) }
    }

    private static func keepLocalCards(in list: inout [ChatBlock], from previous: ArraySlice<ChatBlock>) {
        while previous.indices.contains(list.count) {
            let block = previous[list.count]
            guard block.kind == .info || block.kind == .note else { break }
            list.append(block)
        }
    }

    /// The shells of the system, and the one this user has chosen.
    private nonisolated static let shells: Set<String> = {
        var shells = Set(["/bin", "/usr/bin"].flatMap { folder in ["zsh", "bash", "sh"].map { folder + "/" + $0 } })
        if let own = getpwuid(getuid())?.pointee.pw_shell { shells.insert(String(cString: own)) }
        return shells
    }()

    /// The command itself, without the login shell Codex runs it in: `/bin/zsh -lc 'npm test'`.
    /// Any other program that is called like a shell stays in sight: it can do what it likes with it.
    public nonisolated static func plainCommand(_ command: String) -> String {
        guard let shell = command.range(of: #"^\S*/(zsh|bash|sh) -l?c "#, options: .regularExpression), shells.contains(String(command.prefix { $0 != " " })) else { return command }
        let inner = String(command[shell.upperBound...])
        guard inner.count >= 2, let quote = inner.first, quote == inner.last, quote == "'" || quote == "\"" else { return inner }
        let body = String(inner.dropFirst().dropLast())
        return quote == "'" ? body.replacingOccurrences(of: #"'\''"#, with: "'").replacingOccurrences(of: #"'"'"'"#, with: "'")
            : body.replacingOccurrences(of: #"\\(["$`\\])"#, with: "$1", options: .regularExpression)
    }

    /// Codex names what it reviews: "current changes", "changes against 'main'", a commit, or
    /// the words it was asked with.
    static func reviewTitle(_ target: String) -> String {
        let named = target == "current changes" || target.hasPrefix("changes against ") || target.hasPrefix("commit ")
        return target.isEmpty ? "Review" : named ? "Review " + target : "Review: " + target
    }

    /// Makes the small pictures of what the thread shows: once for each item, off the main thread.
    /// Of a conversation just opened only the newest, and then as many as in any other.
    private func makeCodexPictures(_ items: [[String: Any]], opening: Bool) {
        let local = codex?.isLocal(tabID) == true
        var wanted: [(id: String, files: [String], data: [String])] = []
        for item in items where item["status"] as? String != "inProgress" {
            guard let id = item["id"] as? String, codexMade[id]?.images == nil else { continue }
            codexMade[id, default: CodexMade()].images = []
            let files = local ? Self.pictureFiles(item) : []
            let data = ((item["result"] as? [String: Any])?["content"] as? [[String: Any]] ?? []).compactMap { $0["type"] as? String == "image" ? $0["data"] as? String : nil }
            if !files.isEmpty || !data.isEmpty { wanted.append((id, files, data)) }
        }
        guard !wanted.isEmpty else { return }
        let generation = generation, newest = Array(wanted.suffix(Self.maxImages))
        thumbnailWork = Task.detached(priority: .userInitiated) {
            let made = newest.map { item in
                (item.id, item.files.compactMap { TranscriptParser.thumbnail(of: $0) } + item.data.compactMap { Data(base64Encoded: $0).flatMap { TranscriptParser.thumbnail(of: $0) } })
            }
            await MainActor.run {
                guard self.generation == generation else { return }
                for (id, images) in made { self.codexMade[id]?.images = opening ? images : self.keep(images) }
                self.loadCodex()
            }
        }
    }

    /// The picture files a message names or came with, and the one Codex looked at or made.
    private static func pictureFiles(_ item: [String: Any]) -> [String] {
        switch item["type"] as? String {
        case "userMessage":
            let content = item["content"] as? [[String: Any]] ?? []
            let named = content.flatMap { TranscriptParser.imageFiles(in: $0["text"] as? String ?? "") }
            return named + content.compactMap { $0["type"] as? String == "localImage" ? $0["path"] as? String : nil }.filter { !named.contains($0) }
        case "imageView": return [item["path"] as? String].compactMap { $0 }
        case "imageGeneration": return [item["savedPath"] as? String].compactMap { $0 }
        default: return []
        }
    }

    private static func codexTime(_ item: [String: Any], _ key: String) -> Date? {
        (item[key] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
    }

    /// `skipping` are the messages still streaming in, shown from their deltas instead. `made` is what
    /// follows from the items that are over, `sent` the messages that don't show as they were sent.
    /// Returns the last message, and when the newest step of the work on it was over.
    private static func appendCodex(_ items: [[String: Any]], skipping live: Set<String>, outputs: [String: String], local: Bool,
                                    made: inout [String: CodexMade], sent: inout [Int: String],
                                    to list: inout [ChatBlock], keeping previous: ArraySlice<ChatBlock>) -> (prompt: Int, end: Date?)? {
        let base = list.count
        func add(_ kind: ChatBlock.Kind, _ text: String, tools: [ToolRow] = []) {
            keepLocalCards(in: &list, from: previous)
            list.append(ChatBlock(id: list.count, kind: kind, text: text, tools: tools))
        }
        func tool(_ row: ToolRow) {
            if list.count > base, let last = list.last, last.kind == .tools, last.tools.count < maxToolRows { list[list.count - 1].tools.append(row) }
            else { add(.tools, "", tools: [row]) }
        }
        var prompt: Int?, ends: [Date] = []
        func ask(_ text: String, _ item: [String: Any]) {
            let time = codexTime(item, "startedAtMs")
            // A command can end long after its turn.
            if let prompt, let start = list[prompt].time, let end = ends.last(where: { $0 <= time ?? $0 }) { list[prompt].worked = worked(from: start, to: end) }
            add(.user, text)
            prompt = list.count - 1; ends = []
            list[list.count - 1].time = time
            list[list.count - 1].messageID = item["id"] as? String
            list[list.count - 1].turnID = item["turnId"] as? String
        }
        var linkedAgents = Set<String>()
        // A review starts with a prompt Codex writes itself, and its result is said twice. In an old
        // conversation the prompt is there twice too, and after the result.
        var reviewing = false, review: String?, reviewed: String?
        for item in inOrder(items) {
            let id = item["id"] as? String ?? UUID().uuidString
            switch item["type"] as? String {
            case "userMessage":
                let content = item["content"] as? [[String: Any]] ?? []
                let text = content.compactMap { $0["text"] as? String }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if reviewing || review != nil && item["rootTurnId"] as? String == review { reviewing = false; break }
                guard !text.isEmpty else { break }
                let shown = made[id]?.text ?? (local ? TranscriptParser.inlineImages(in: text, thumbnails: false).text : text)
                made[id, default: CodexMade()].text = shown
                ask(shown, item)
                list[list.count - 1].images = made[id]?.images ?? []
                if shown != text { sent[list.count - 1] = text }
            case "enteredReviewMode":
                ask(reviewTitle(item["review"] as? String ?? ""), item)
                reviewing = true; review = item["turnId"] as? String
            case "exitedReviewMode":
                reviewing = false
                let text = (item["review"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { reviewed = text; add(.assistant, text) }
            case "collabAgentToolCall", "subAgentActivity":
                guard let prompt else { continue }
                for agent in CodexAgentActivity.events(in: item) where linkedAgents.insert(agent.id).inserted {
                    list[prompt].agentIDs.append(agent.id)
                }
            case "agentMessage", "plan":
                guard !live.contains(id) else { break }
                let text = (item["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if text == reviewed { reviewed = nil; break }
                guard !text.isEmpty else { break }
                add(.assistant, text)
                list[list.count - 1].plan = item["type"] as? String == "plan"
            case "reasoning":
                let parts = (item["summary"] as? [String] ?? []) + (item["content"] as? [String] ?? [])
                let text = parts.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { add(.thinking, text) }
            default:
                // The user's own, written with a "!": Codex records nothing else of the message.
                if item["source"] as? String == "userShell" { ask("!" + plainCommand(item["command"] as? String ?? ""), item) }
                var rows = made[id]?.rows ?? codexRows(item, id: id, output: outputs[id])
                if item["status"] as? String != "inProgress" { made[id, default: CodexMade()].rows = rows }
                if let images = made[id]?.images, !images.isEmpty, !rows.isEmpty { rows[0].images = images }
                rows.forEach(tool)
            }
            // Only the message's own turn: /compact, for one, is a turn without a message.
            if let prompt, prompt != list.count - 1, list[prompt].turnID == item["turnId"] as? String, let end = codexTime(item, "completedAtMs") { ends.append(end) }
        }
        return prompt.map { ($0, ends.last) }
    }

    /// In the order they began, which is how they were seen. Codex lists a step when it is over, maybe
    /// long after what came next, and a plan before the message it was written in.
    private static func inOrder(_ items: [[String: Any]]) -> [[String: Any]] {
        func isKind(_ kind: String, _ at: Int) -> Bool { at < items.count && items[at]["type"] as? String == kind }
        var latest = 0.0
        return items.indices.map { at in
            let began = items[at]["startedAtMs"] as? Double ?? latest
            latest = max(latest, began)
            return (began, isKind("plan", at) && isKind("agentMessage", at + 1) ? Double(at) + 1.5 : Double(at), at)
        }.sorted(by: <).map { items[$0.2] }
    }

    /// The rows of one of Codex's steps. `live` is what a running one printed so far.
    nonisolated static func codexRows(_ item: [String: Any], id: String, output live: String?) -> [ToolRow] {
        let status = item["status"] as? String ?? ""
        func row(_ name: String, _ detail: String, id: String = id) -> ToolRow {
            var row = ToolRow(id: id, name: name, detail: detail)
            guard status != "inProgress" else { return row }
            row.isError = status == "failed" || status == "declined"
            row.result = status == "declined" ? "Declined" : row.isError ? "Failed" : "Done"
            if let why = item["refusal"] as? String { row.result = "Refused: " + why; row.output = why }
            return row
        }
        switch item["type"] as? String {
        case "contextCompaction":
            // Not a note: those are omux's own and are kept from one read to the next.
            return [row("Compact", "Context compacted")]
        case "commandExecution":
            let output = (item["aggregatedOutput"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let exit = item["exitCode"] as? Int
            let command = plainCommand(item["command"] as? String ?? "")
            var row = row("Bash", command.replacingOccurrences(of: "\n", with: " "))
            row.command = command.isEmpty ? nil : ToolWords.command(command)
            row.title = ToolWords.title(codexActions: item["commandActions"] as? [[String: Any]] ?? [])
            if status == "inProgress" {
                row.output = live
            } else if status != "declined" {
                row.isError = (exit ?? 0) != 0 || status == "failed"
                row.result = exit.map { $0 == 0 ? "Done" : "Exit \($0)" } ?? ToolWords.outcome(of: "Bash", text: output, error: row.isError)
                row.trouble = row.isError ? ToolWords.trouble(in: output) : nil
                row.output = output.isEmpty ? nil : String(output.prefix(6000))
            }
            return [row]
        case "fileChange":
            func name(_ path: String) -> String { (path as NSString).lastPathComponent }
            return (item["changes"] as? [[String: Any]] ?? []).enumerated().map { index, raw in
                let change = CodexFileChange(raw)
                var row = row(change.kind == "add" ? "Write" : "Edit", name(change.path), id: "\(id)#\(index)")
                if change.kind == "delete" || change.from != nil { row.title = change.words(name) }
                row.path = change.path
                row.unified = TranscriptParser.cap(change.patch)
                return row
            }
        case "mcpToolCall":
            let name = "mcp__\(item["server"] as? String ?? "")__\(item["tool"] as? String ?? "")"
            var row = row(name, TranscriptParser.tool(id: id, name: name, input: item["arguments"] as? [String: Any] ?? [:]).detail)
            guard status != "inProgress" else { return [row] }
            let content = (item["result"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            let failure = (item["error"] as? [String: Any])?["message"] as? String
            let text = (failure ?? Transcript.text(of: content)).trimmingCharacters(in: .whitespacesAndNewlines)
            row.output = text.isEmpty ? nil : String(text.prefix(6000))
            row.result = row.isError ? row.result : ToolWords.outcome(of: name, text: text, error: false, images: content.count { $0["type"] as? String == "image" })
            // The last line of a chain of causes is the server's own.
            row.trouble = !row.isError ? nil : failure?.split(separator: "\n").last.map {
                $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: #"^Mcp error: (-?\d+: )?"#, with: "", options: .regularExpression)
            } ?? ToolWords.trouble(in: text)
            return [row]
        case "webSearch":
            let action = item["action"] as? [String: Any] ?? [:], query = item["query"] as? String ?? ""
            let asked = query.isEmpty ? action["query"] as? String ?? (action["queries"] as? [String])?.joined(separator: ", ") ?? "…" : query
            guard let url = action["url"] as? String, !url.isEmpty else { return [row("WebSearch", asked)] }
            guard let pattern = action["pattern"] as? String, !pattern.isEmpty else { return [row("WebFetch", url)] }
            return [row("Search", "“\(pattern)” in \(url)")]
        case "imageView":
            let path = item["path"] as? String ?? ""
            var row = row("Read", (path as NSString).lastPathComponent)
            row.path = path
            return [row]
        case "imageGeneration":
            var row = row("Create image", item["revisedPrompt"] as? String ?? "")
            row.path = item["savedPath"] as? String
            if item["failure"] is [String: Any] { row.isError = true; row.result = "Failed"; row.trouble = "Usage limit reached" }
            return [row]
        default:
            return []
        }
    }
}

#if canImport(Combine)
extension SessionTranscript: ObservableObject {}
#endif
