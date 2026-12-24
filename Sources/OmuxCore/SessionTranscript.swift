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
    public typealias Meta = TranscriptParser.Meta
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
    /// When the latest prompt was sent and when the agent last wrote, for "worked for" durations.
    public private(set) var lastPrompt: Date? { willSet { changing() } }
    public private(set) var lastWrite: Date? { willSet { changing() } }
    /// Tokens over the session, each message counted once, and the latest reply's context and model.
    public private(set) var totalOut = 0 { willSet { changing() } }
    public private(set) var lastContext: Int? { willSet { changing() } }
    public private(set) var lastModel: String? { willSet { changing() } }
    /// Prompts sent from the panel this run, newest last, each with how many prompts the
    /// conversation held when it went out; `history` puts them in among the conversation's own.
    private var sentPrompts: [(text: String, after: Int)] = []
    /// The conversation's prompts in order.
    private var conversationPrompts: [String] {
        var list: [String] = []
        for block in blocks where block.kind == .user && block.pending != .removed {
            let text = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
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
    private var toolRows: [String: (block: Int, row: Int)] = [:]
    /// Tool calls without a result yet, oldest first.
    private var running: [String] = []
    /// Queued prompts Claude Code took together; the next prompt record stands for them all.
    private var takenEchoes: Set<Int> = []
    /// Prompts taken one at a time from the queue whose records haven't arrived yet.
    private var dequeues = 0
    /// Blocks before this index came from an earlier agent; Codex's items fill in after them.
    private var codexBase = 0
    /// The reply Codex is writing, from its deltas, and the block showing it.
    private var codexLive: (id: String, text: String)?
    private var codexLiveBlock: Int?
    /// The newest item read from the thread. Coming back to Codex shows only what follows it,
    /// since the earlier items are already in view above the hand-over line.
    private var codexLastItem: String?
    private var codexSkipThrough: String?
    private var codexReloadPending = false
    /// The thread the last read was of.
    private var codexReadThread: String?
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
    private var loading = false
    /// A change came in while a read was in flight: read again as soon as it lands.
    private var reloadWanted = false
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

    /// Stops reading while no panel shows the session; what was read stays.
    public func pause() {
        paused = true
        pausedAt = Date()
        stopReading()
    }

    /// Lets go of the conversation while nothing shows it; `resume` reads it again from the file
    /// or the thread. Drafts, history and the provider stay.
    public func unload() {
        guard paused else { return }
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
        running = []; takenEchoes = []; dequeues = 0; countedMessages = []; commandNote = nil
        lastPrompt = nil; awaitingThumbnails = [:]
        var list = blocks
        for index in list.indices where list[index].kind == .user && list[index].pending != nil { list[index].pending = .removed }
        list.append(ChatBlock(id: next, kind: .note, text: "Continued with \(to.label)" + (from.isAgent ? ", handed the conversation so far" : ""))); next += 1
        codexBase = list.count
        codexLive = nil; codexLiveBlock = nil; codexReloadPending = false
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
        codexLive = nil; codexLiveBlock = nil; codexLastItem = nil; codexSkipThrough = nil; codexReloadPending = false
        codexReadThread = nil; codexAtRest = false
        startAtEnd = false
        loading = false
        url = nil; offset = 0; remainder = Data()
        blocks = []; encoded = []; encodedBytes = 0; changeLog = []; trimmedUpTo = 0
        toolRows = [:]; running = []; takenEchoes = []; dequeues = 0; countedMessages = []; imagesKept = 0; awaitingThumbnails = [:]; commandNote = nil; next = 0
        lastPrompt = nil; lastWrite = nil; totalOut = 0; lastContext = nil; lastModel = nil
        promptCount = 0; firstPrompt = nil; filesTouched = []
        truncated = false; notice = nil; loaded = false
        version += 1
    }

    /// Reads again, catching up on what was written meanwhile.
    public func resume() {
        guard paused else { return }
        paused = false
        pausedAt = nil
        if provider == .shell || provider == .custom, !loaded { switchTo(provider, force: true); return }
        startReading()
    }

    private func startReading() {
        switch provider {
        case .claude:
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
        codex?.listen(tabID, nil)
    }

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
        guard url != nil else { return }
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
        guard url != nil, let now, now != url else { return }
        stopReading()
        // A read of the old file still in flight is dropped when it lands.
        generation += 1
        loading = false
        url = now; offset = 0; remainder = Data()
        watch(now)
        note("New conversation")
        startReading()
    }

    /// The safety net's turn: whatever the watchers would have said.
    private func tick() {
        watchFolder()
        followNewConversation()
        load()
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
            watch(url)
        }
        guard let url else { return }
        // The file was replaced or truncated under us: read it from the start.
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? UInt64, size < offset {
            offset = 0; remainder = Data()
        }
        loading = true
        var offset = self.offset
        var remainder = self.remainder
        let generation = generation
        Task.detached {
            var events: [Event] = []
            for object in Transcript.newObjects(url, offset: &offset, remainder: &remainder) {
                events.append(contentsOf: TranscriptParser.events(of: object))
            }
            let (read, rest, found) = (offset, remainder, events)
            await MainActor.run {
                guard generation == self.generation else { return }
                self.offset = read
                self.remainder = rest
                if !found.isEmpty { self.notice = nil; Timing.mark("read", self.tabID, "\(found.count) events") }
                self.apply(found)
                self.loading = false
                self.loaded = true
                if self.reloadWanted { self.reloadWanted = false; self.load() }
            }
        }
    }

    /// The byte after the first newline at or past `size - keep`, or 0 for a short file.
    private static func tailStart(_ url: URL, keep: UInt64) -> UInt64 {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return 0 }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > keep else { return 0 }
        let start = size - keep
        try? handle.seek(toOffset: start)
        let chunk = handle.readData(ofLength: 1 << 20)
        guard let newline = chunk.firstIndex(of: 0x0A) else { return 0 }
        return start + UInt64(newline - chunk.startIndex) + 1
    }



    private func apply(_ events: [Event]) {
        guard !events.isEmpty else { return }
        var list = blocks
        var touched: Set<Int> = []
        var lookups: [String] = []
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
        for event in events {
            switch event {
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
                guard let index = pendingIndex(for: text) else { continue }
                finishWaiting(index)
                list[index].time = time ?? list[index].time
                promptCount += 1
                if firstPrompt == nil { firstPrompt = time }
            case .taken(let text):
                // Taken together with the others waiting; one record with them all follows.
                if let index = pendingIndex(for: text) { takenEchoes.insert(index) }
            case .unqueued(let text):
                guard let index = pendingIndex(for: text) else { continue }
                finishWaiting(index, removed: true)
            case .dequeued:
                dequeues += 1
            case .summary(let text):
                append(ChatBlock(id: next, kind: .summary, text: text))
            case .user(let text, let images, let time):
                // Prompts taken all at once arrive as one record: the first keeps it, the rest go.
                var taken = takenEchoes.sorted().filter { list.indices.contains($0) && list[$0].pending != nil }
                takenEchoes = []
                // One taken from the queue: the oldest waiting prompt is the one this record is.
                if taken.isEmpty, dequeues > 0, let oldest = waiting.first {
                    dequeues -= 1
                    taken = [oldest]
                }
                if let first = taken.first {
                    for index in taken.dropFirst() { finishWaiting(index, removed: true) }
                    list[first].text = text
                    list[first].time = time
                    list[first].images = keep(images)
                    awaitingThumbnails[list[first].id] = nil
                    finishWaiting(first)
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
                    list[index].text = text
                    list[index].time = time
                    list[index].images = keep(images)
                    awaitingThumbnails[list[index].id] = nil
                    finishWaiting(index)
                    lastPrompt = time
                    lastWrite = time
                    promptCount += 1
                    if firstPrompt == nil { firstPrompt = time }
                    commandNote = nil
                    continue
                }
                // Close the previous turn with how long the agent worked on it.
                if let start = lastPrompt, let end = lastWrite, end.timeIntervalSince(start) >= 2 {
                    append(ChatBlock(id: next, kind: .note, text: "Worked for " + Self.duration(end.timeIntervalSince(start))))
                }
                // Anything still waiting from long before this prompt was never taken: hide it.
                for index in waiting where list[index].time.map({ (time ?? Date()).timeIntervalSince($0) > 600 }) ?? false {
                    finishWaiting(index, removed: true)
                }
                append(ChatBlock(id: next, kind: .user, text: text, time: time, images: keep(images)))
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
            case .command(let name, let args):
                commandNote = nil
                if let text = TranscriptParser.describe(command: name, args: args) {
                    commandNote = list.count
                    append(ChatBlock(id: next, kind: .note, text: text))
                }
            case .bridge(let text):
                // What /remote-control did, in place of "Ran /remote-control"; else on its own.
                if let index = commandNote, list.indices.contains(index) {
                    list[index].text = text; touched.insert(index)
                } else if list.last?.text != text {
                    append(ChatBlock(id: next, kind: .note, text: text))
                }
                commandNote = nil
            case .commandOutput(let output):
                // The command's own words, in place of ours, when it said something.
                if let index = commandNote, list.indices.contains(index), let summary = TranscriptParser.commandSummary(output),
                   !list[index].text.hasPrefix("Model changed"), !list[index].text.hasPrefix("Effort changed") {
                    list[index].text = summary
                    touched.insert(index)
                }
                // Claude Code can't restart itself under Remote Control; omux can. Only for a
                // refusal that just happened, not one read back from the file.
                if TranscriptParser.isRestartRefusal(output), loaded {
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
            case .result(let id, let text, let error, let images, let time):
                wrote(time)
                running.removeAll { $0 == id }
                guard let place = toolRows[id], list.indices.contains(place.block),
                      list[place.block].tools.indices.contains(place.row) else { continue }
                let firstLine = text.split(separator: "\n").first.map(String.init) ?? "Done"
                var row = list[place.block].tools[place.row]
                row.result = firstLine.count > 120 ? String(firstLine.prefix(120)) + "…" : (images.isEmpty ? firstLine : "\(images.count) image\(images.count == 1 ? "" : "s")")
                row.output = text.isEmpty ? nil : String(text.prefix(60000))
                row.isError = error
                row.images = keep(images)
                list[place.block].tools[place.row] = row
                touched.insert(place.block)
                if !error, row.path != nil, row.new != nil, row.name == "Edit" || row.name == "MultiEdit" { lookups.append(id) }
            }
        }
        commit(list, touched: touched)
        for id in lookups { lookUpLine(for: id) }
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
            for json in encoded[list.count...] { encodedBytes -= json.utf8.count }
            encoded.removeLast(encoded.count - list.count)
        }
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
        guard sent != version else { return nil }
        var ids: [Int]
        var full = false
        // Versions are consecutive, so the log reaches back far enough when its first entry after `sent` is the next one.
        if sent >= 0, let start = changeLog.firstIndex(where: { $0.version > sent }), changeLog[start].version == sent + 1 {
            var set: Set<Int> = []
            for entry in changeLog[start...] { set.formUnion(entry.ids) }
            ids = set.filter { $0 < encoded.count }.sorted()
        } else {
            full = true
            ids = Array(encoded.indices)
        }
        return "{\"full\":\(full),\"total\":\(encoded.count),\"blocks\":[" + ids.map { encoded[$0] }.joined(separator: ",") + "]}"
    }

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
        apply(objects.flatMap { TranscriptParser.events(of: $0) })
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
        // The previous turn closes here, where its record would otherwise close it.
        if !queued, let start = lastPrompt, let end = lastWrite, end.timeIntervalSince(start) >= 2 {
            list.append(ChatBlock(id: next, kind: .note, text: "Worked for " + Self.duration(end.timeIntervalSince(start)))); next += 1
            lastPrompt = nil
        }
        let inline = TranscriptParser.inlineImages(in: text, thumbnails: false)
        var block = ChatBlock(id: next, kind: .user, text: inline.text, time: Date())
        // "queuing" until Claude Code's own queue record confirms it; then it can be reordered.
        block.pending = queued ? .queuing : .sent
        list.append(block); next += 1
        commit(list, touched: [])
        Timing.mark("echo", tabID, queued ? "queued" : "sent")
        // Image paths came out of the text: their thumbnails follow, made off the main thread.
        if inline.text != text { addThumbnails(of: text, to: block) }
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

    /// Pulls back the prompts the agent never took: their echoes go, and the text comes back
    /// for the compose box. Nil when none was waiting.
    public func takeUnsent() -> String? {
        let waiting = blocks.indices.filter { blocks[$0].isWaiting }
        guard !waiting.isEmpty else { return nil }
        var list = blocks
        for index in waiting { list[index].pending = .removed }
        commit(list, touched: Set(waiting))
        return waiting.map { blocks[$0].text }.joined(separator: "\n\n")
    }

    /// Whether a prompt still shows as waiting in the agent's queue.
    public var hasQueuedEchoes: Bool { blocks.contains { $0.kind == .user && ($0.pending == .queued || $0.pending == .queuing) } }

    /// Called once the agent has been idle for a moment. An agent with a prompt in its queue
    /// starts on it at once, so whatever still shows as queued then was taken without a record
    /// this reader matched: the prompts stand as sent, where they are, and no label waits on a
    /// record that isn't coming.
    public func settleQueue() {
        var list = blocks
        var touched: Set<Int> = []
        for index in list.indices where list[index].inQueue {
            list[index].pending = nil
            touched.insert(index)
        }
        guard !touched.isEmpty else { return }
        takenEchoes = []; dequeues = 0
        commit(list, touched: touched)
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
        blocks.last { $0.kind == .user && $0.pending == nil && !$0.text.isEmpty && !Self.isHandoffPrompt($0.text) }?.text
    }

    /// Whether a prompt is one omux wrote to hand a conversation to the next agent.
    public nonisolated static func isHandoffPrompt(_ text: String) -> Bool {
        text.hasPrefix("Continue my work from a conversation with ") || text.hasPrefix("I continued this work with ")
    }

    public func handoff(from agent: String, recent: Bool = false, limit: Int = 60_000) -> String {
        var parts: [String] = []
        for block in blocks[(recent ? switchIndex : 0)...] {
            switch block.kind {
            case .user where block.pending == nil && !block.text.isEmpty:
                parts.append("**User:** " + block.text)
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
        func append(_ kind: ChatBlock.Kind, _ text: String) {
            if !history, kind == .assistant || kind == .thinking, let index = list.indices.last, list[index].kind == kind {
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
                append(.user, text)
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
        guard provider == .codex, !paused else { return }
        switch event {
        case .delta(let item, let text):
            codexDelta(item: item, text: text)
        case .item(let id, _, let completed):
            if completed, codexLive?.id == id { codexLive = nil }
            loadCodex()
        case .turn(let completed):
            if completed { codexLive = nil }
            loadCodex()
        }
    }

    /// A piece of the reply Codex is writing: shown at the end, and replaced by the thread's own
    /// record of the message when it completes.
    public func codexDelta(item: String, text: String) {
        var list = blocks
        if codexLive?.id == item, let index = codexLiveBlock, list.indices.contains(index), list[index].kind == .assistant {
            codexLive?.text += text
            list[index].text = codexLive?.text ?? text
            commit(list, touched: [index])
        } else {
            codexLive = (item, text)
            list.append(ChatBlock(id: list.count, kind: .assistant, text: text))
            codexLiveBlock = list.count - 1
            commit(list, touched: [])
        }
        next = blocks.count
    }

    /// Codex keeps the thread; its app-server lists the latest items, so the list is rebuilt each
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
        codexAtRest = codex?.isConnected(tabID) != true
        let generation = generation
        Task {
            defer {
                if generation == self.generation, codexReloadPending { codexReloadPending = false; loadCodex() }
            }
            do {
                var items = try await codex?.transcriptItems(threadID: thread, tabID: tabID) ?? []
                guard generation == self.generation else { return }
                loading = false; loaded = true
                if let skip = codexSkipThrough, let index = items.lastIndex(where: { $0["id"] as? String == skip }) {
                    items.removeFirst(index + 1)
                }
                if let last = items.last?["id"] as? String { codexLastItem = last }
                let base = min(codexBase, blocks.count)
                // Settings cards and action results belong to omux. The server never echoes
                // them back. Keep their positions so buttons still address the same card.
                var list = Array(blocks.prefix(base))
                let sameThread = codexReadThread == nil || codexReadThread == thread
                let previous = sameThread ? blocks[base...] : blocks[base..<base]
                Self.appendCodex(items, skipping: codexLive?.id, to: &list, keeping: previous)
                // A settings card can follow a prompt the server hasn't recorded yet.
                var echoes = blocks[base...].filter(\.isWaiting)
                if !echoes.isEmpty {
                    Self.reconcileCodexPrompts(&echoes, records: list[base...], previous: previous, firstRead: codexReadThread != thread)
                }
                codexReadThread = thread
                codexLiveBlock = nil
                if let live = codexLive {
                    Self.keepLocalCards(in: &list, from: previous)
                    list.append(ChatBlock(id: list.count, kind: .assistant, text: live.text))
                    codexLiveBlock = list.count - 1
                }
                // Thumbnails still being made follow their echo to its new place.
                var awaiting: [Int: UUID] = [:]
                for echo in echoes {
                    Self.keepLocalCards(in: &list, from: previous)
                    var block = ChatBlock(id: list.count, kind: .user, text: echo.text, time: echo.time, images: echo.images)
                    block.pending = echo.pending
                    awaiting[block.id] = awaitingThumbnails[echo.id]
                    list.append(block)
                }
                awaitingThumbnails = awaiting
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

    /// Codex returns a sliding window of items. A new prompt can replace an
    /// older one without increasing the number of prompts in the window.
    private static func reconcileCodexPrompts(_ echoes: inout [ChatBlock], records: ArraySlice<ChatBlock>,
                                              previous: ArraySlice<ChatBlock>, firstRead: Bool) {
        let prompts = records.filter { $0.kind == .user }
        guard !prompts.isEmpty else { return }
        let last = previous.last { $0.kind == .user && $0.pending == nil }
        if let id = last?.messageID, let index = prompts.lastIndex(where: { $0.messageID == id }) {
            // Repeated prompts are distinct. A re-read of the same item takes nothing.
            echoes.removeFirst(min(echoes.count, prompts.count - index - 1))
        } else if !firstRead && last == nil {
            echoes.removeFirst(min(echoes.count, prompts.count))
        } else {
            // First read, no overlap, or a server without item IDs. Match only
            // the trailing records, never consume a draft just because history loaded.
            let oldCount = previous.lazy.filter { $0.kind == .user && $0.pending == nil }.count
            let limit = !firstRead && last?.messageID == nil ? max(0, prompts.count - oldCount) : prompts.count
            for count in stride(from: min(limit, echoes.count), through: 1, by: -1) {
                if zip(echoes.prefix(count), prompts.suffix(count)).allSatisfy({ echo, record in
                    let text = echo.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    // Local echoes display image paths as thumbnails.
                    return text == record.text || TranscriptParser.inlineImages(in: record.text, thumbnails: false).text == text
                }) {
                    echoes.removeFirst(count)
                    break
                }
            }
        }
    }

    private static func keepLocalCards(in list: inout [ChatBlock], from previous: ArraySlice<ChatBlock>) {
        while previous.indices.contains(list.count) {
            let block = previous[list.count]
            guard block.kind == .info || block.kind == .note else { break }
            list.append(block)
        }
    }

    /// `skipping` is the message still streaming in, shown from its deltas instead.
    private static func appendCodex(_ items: [[String: Any]], skipping live: String?, to list: inout [ChatBlock],
                                    keeping previous: ArraySlice<ChatBlock>) {
        let base = list.count
        func add(_ kind: ChatBlock.Kind, _ text: String, tools: [ToolRow] = []) {
            keepLocalCards(in: &list, from: previous)
            list.append(ChatBlock(id: list.count, kind: kind, text: text, tools: tools))
        }
        func tool(_ row: ToolRow) {
            if list.count > base, list.last?.kind == .tools { list[list.count - 1].tools.append(row) }
            else { add(.tools, "", tools: [row]) }
        }
        func finish(_ row: inout ToolRow, status: String) {
            if status != "inProgress" { row.result = status.isEmpty ? "Done" : status.capitalized; row.isError = status == "failed" }
        }
        var prompt: Int?
        var linkedAgents = Set<String>()
        for item in items {
            let id = item["id"] as? String ?? UUID().uuidString
            let status = item["status"] as? String ?? ""
            switch item["type"] as? String {
            case "userMessage":
                let content = item["content"] as? [[String: Any]] ?? []
                let text = content.compactMap { $0["text"] as? String }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    add(.user, text)
                    list[list.count - 1].messageID = item["id"] as? String
                    prompt = list.count - 1
                }
            case "collabAgentToolCall", "subAgentActivity":
                guard let prompt else { continue }
                for agent in CodexAgentActivity.events(in: item) where linkedAgents.insert(agent.id).inserted {
                    list[prompt].agentIDs.append(agent.id)
                }
            case "agentMessage":
                guard id != live else { break }
                let text = (item["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { add(.assistant, text) }
            case "reasoning":
                let parts = (item["summary"] as? [String] ?? []) + (item["content"] as? [String] ?? [])
                let text = parts.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { add(.thinking, text) }
            case "commandExecution":
                let output = (item["aggregatedOutput"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let exit = item["exitCode"] as? Int
                var row = ToolRow(id: id, name: "Bash", detail: (item["command"] as? String ?? "").replacingOccurrences(of: "\n", with: " "))
                if status != "inProgress" {
                    let firstLine = output.split(separator: "\n").first.map(String.init) ?? "Done"
                    row.result = exit.map { $0 == 0 ? "Done" : "Exit \($0)" } ?? (firstLine.isEmpty ? "Done" : firstLine)
                    row.output = output.isEmpty ? nil : String(output.prefix(6000))
                    row.isError = (exit ?? 0) != 0 || status == "failed"
                }
                tool(row)
            case "fileChange":
                let changes = item["changes"] as? [[String: Any]] ?? []
                let paths = changes.compactMap { ($0["path"] as? String).map { ($0 as NSString).lastPathComponent } }
                var row = ToolRow(id: id, name: "Edit", detail: paths.isEmpty ? "files" : paths.joined(separator: ", "))
                let diffs = changes.compactMap { $0["diff"] as? String }
                if !diffs.isEmpty { row.unified = String(diffs.joined(separator: "\n").prefix(20000)) }
                finish(&row, status: status)
                tool(row)
            case "mcpToolCall":
                var row = ToolRow(id: id, name: item["tool"] as? String ?? "MCP", detail: item["server"] as? String ?? "")
                finish(&row, status: status)
                tool(row)
            case "webSearch":
                var row = ToolRow(id: id, name: "Search", detail: item["query"] as? String ?? "")
                row.result = "Done"
                tool(row)
            default:
                break
            }
        }
    }
}

#if canImport(Combine)
extension SessionTranscript: ObservableObject {}
#endif
