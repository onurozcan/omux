import Foundation

// What omux on the phone and omux on the Mac say to each other. They can be of different versions:
// what one doesn't know it leaves alone, and every new part is one that may be missing.

/// How each introduces itself.
public struct RemoteIntroduction: Codable, Equatable, Sendable {
    public var name: String
    public var version: String
    /// Its clock. A phone goes by the Mac's: see `MacClock`.
    public var at: Date
    public init(name: String, version: String, at: Date = Date()) { self.name = name; self.version = version; self.at = at }
}

/// The Mac's clock as its phone knows it: what the Mac said as they met, and the time since then.
/// That word took a moment to arrive, so this clock is slow and never fast. What is held back on
/// its way can only seem older than it is, and isn't done then.
public struct MacClock: Sendable {
    private let said: Date, heard: ContinuousClock.Instant
    public init(_ said: Date, heard: ContinuousClock.Instant = .now) { self.said = said; self.heard = heard }

    public func now(_ now: ContinuousClock.Instant = .now) -> Date {
        let since = (now - heard).components
        return said.addingTimeInterval(Double(since.seconds) + Double(since.attoseconds) / 1e18)
    }
}

/// How much of a chat a phone has from before: which reading of it on the Mac, how far it had come,
/// and the names of the pictures. Only what changed since has to be sent.
public struct RemoteStamp: Codable, Equatable, Sendable {
    public var run: String
    public var version: Int
    public var pictures: [String]?
    public init(run: String, version: Int, pictures: [String]? = nil) { self.run = run; self.version = version; self.pictures = pictures }
}

public enum FromPhone: Codable, Equatable, Sendable {
    /// The session whose chat is on the phone's screen, and what it has of it; nil when none is.
    case look(UUID?, has: RemoteStamp? = nil)
    /// When it was asked for, by the Mac's clock. What was on its way for too long isn't done: by
    /// then the phone has said that it didn't work.
    case ask(Int, RemoteRequest, at: Date)
}

/// What a phone can have done. Each says what it is about, so nothing is answered that wasn't read.
public enum RemoteRequest: Codable, Equatable, Sendable {
    case send(session: UUID, text: String)
    case start(project: UUID, text: String, agent: String, branch: Bool)
    case stop(session: UUID)
    /// One of a card's choices, with what to do instead where the card takes words.
    case choose(session: UUID, card: String, choice: String, words: String?)
    /// The answers to a card's questions, or none to go on without.
    case answer(session: UUID, card: String, replies: [String: RemoteReply]?)
    /// Read on the phone: no longer new on the Mac either.
    case seen(session: UUID)
    /// The phone doesn't belong to this Mac any more.
    case leave
}

public struct RemoteReply: Codable, Equatable, Sendable {
    public var picked: [Int]
    public var text: String?
    public init(picked: [Int] = [], text: String? = nil) { self.picked = picked; self.text = text }
}

public enum FromMac: Codable, Equatable, Sendable {
    case home(RemoteHome)
    /// A request was done, or why it wasn't. Starting a session gives the session.
    case done(Int, problem: String?, session: UUID?)
    /// The session whose chat was asked for is gone.
    case gone(UUID)
    /// The phone was removed on the Mac. It has to be connected anew.
    case forgotten
}

/// Where a Mac can be found. It changes with the network it is in, so the phone keeps the newest.
public struct RemoteWays: Codable, Equatable, Sendable {
    public var hosts: [String]
    public var port: UInt16
    public var server: String?
    public init(hosts: [String], port: UInt16, server: String?) { self.hosts = hosts; self.port = port; self.server = server }
}

/// Everything the phone lists. It is sent whole whenever something in it changed, so a phone that
/// was away is up to date with the first one.
public struct RemoteHome: Codable, Equatable, Sendable {
    public var mac: String
    public var projects: [RemoteProject]
    public var sessions: [RemoteSession]
    /// Home's lists, in their order.
    public var needs: [UUID]
    public var working: [UUID]
    public var recent: [UUID]
    /// The agents a session can be started with.
    public var agents: [RemoteAgent]
    public var ways: RemoteWays?

    public init(mac: String, projects: [RemoteProject] = [], sessions: [RemoteSession] = [], needs: [UUID] = [], working: [UUID] = [],
                recent: [UUID] = [], agents: [RemoteAgent] = []) {
        self.mac = mac
        self.projects = projects
        self.sessions = sessions
        self.needs = needs
        self.working = working
        self.recent = recent
        self.agents = agents
    }
}

public struct RemoteAgent: Codable, Equatable, Hashable, Identifiable, Sendable {
    /// "claude", "codex", "gemini"
    public var id: String
    public var name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

public struct RemoteProject: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// The letters on its tile.
    public var tile: String
    /// The agent its sessions have.
    public var agent: String
    public var sessions: [UUID]
    /// A session of it can have a branch of its own, and has one unless told otherwise.
    public var canBranch: Bool
    public var branches: Bool
    /// Claude Code acts in it without asking first. That is set on the Mac.
    public var unasked: Bool
    /// Claude Code's own word for how it asks there, such as "auto"; nil when nothing was set.
    public var mode: String?
    /// The machine it is on, when that isn't the Mac.
    public var host: String?

    public init(id: UUID, name: String, tile: String, agent: String, sessions: [UUID] = [], canBranch: Bool = false, branches: Bool = false,
                unasked: Bool = false, host: String? = nil) {
        self.id = id
        self.name = name
        self.tile = tile
        self.agent = agent
        self.sessions = sessions
        self.canBranch = canBranch
        self.branches = branches
        self.unasked = unasked
        self.host = host
    }
}

public struct RemoteSession: Codable, Equatable, Identifiable, Sendable {
    public enum State: String, Codable, Sendable {
        case needs, working, fresh, failed, idle
        public init(from decoder: Decoder) throws { self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .idle }
    }

    public var id: UUID
    public var project: UUID
    public var name: String
    public var agent: String
    public var state: State
    /// What it says of itself in a line, and what follows that as it is written: a command, a file.
    public var line: String?
    public var code: String?
    /// The last answer's first words.
    public var said: String?
    public var added = 0
    public var removed = 0
    public var step: Int?
    public var steps: Int?
    public var at: Date?
    public var branch: String?
    /// It takes messages from the phone: an agent's session, not a shell.
    public var talks = true
    /// A message on its way to it, which the conversation doesn't show yet.
    public var sent: String?
    /// What became of the last one, when it didn't arrive.
    public var problem: String?
    public var card: RemoteCard?

    public init(id: UUID, project: UUID, name: String, agent: String, state: State) {
        self.id = id
        self.project = project
        self.name = name
        self.agent = agent
        self.state = state
    }
}

/// What a session asks.
public struct RemoteCard: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case permission, questions, plan, dialog
        /// One that is answered on the Mac only.
        case elsewhere
        public init(from decoder: Decoder) throws { self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .elsewhere }
    }

    public struct Choice: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var title: String
        /// The one the card is there for. The others are quieter.
        public var main = false
        /// A choice beyond this one time, below the two it is usually about.
        public var more = false
        public init(id: String, title: String, main: Bool = false, more: Bool = false) { self.id = id; self.title = title; self.main = main; self.more = more }
    }

    /// Part of a file it wants to change.
    public struct Change: Codable, Equatable, Sendable {
        public var file: String?
        /// Each line begins with "+", "-" or a space. An empty one stands for lines left out.
        public var lines: [String]
        /// It is longer than that.
        public var cut: Bool
        public init(file: String?, lines: [String], cut: Bool) { self.file = file; self.lines = lines; self.cut = cut }
    }

    public struct Prompt: Codable, Equatable, Identifiable, Sendable {
        public struct Option: Codable, Equatable, Sendable {
            public var title: String
            public var detail: String?
            public init(title: String, detail: String?) { self.title = title; self.detail = detail }
        }
        public var id: String
        public var question: String
        public var detail: String?
        public var options: [Option]
        public var several: Bool
        /// It takes words of one's own, and what they look like.
        public var open: Bool
        public var hint: String?
        public var secret: Bool
        public var optional: Bool
        /// What is filled in to begin with.
        public var suggested: RemoteReply?
        public init(id: String, question: String, detail: String? = nil, options: [Option] = [], several: Bool = false, open: Bool = true, hint: String? = nil,
                    secret: Bool = false, optional: Bool = false, suggested: RemoteReply? = nil) {
            self.id = id
            self.question = question
            self.detail = detail
            self.options = options
            self.several = several
            self.open = open
            self.hint = hint
            self.secret = secret
            self.optional = optional
            self.suggested = suggested
        }
    }

    /// Another request has another one, so an answer only ever counts for what was on the screen.
    public var id: String
    public var kind: Kind
    /// Who asks, when it isn't the session's own agent.
    public var asker: String?
    /// What it is for, or what is asked.
    public var title: String?
    /// What makes it weigh more than its words say.
    public var notes: [String] = []
    /// The command or file in full.
    public var subject: String?
    public var changes: [Change] = []
    /// A plan, as Markdown.
    public var text: String?
    public var prompts: [Prompt] = []
    public var choices: [Choice] = []
    /// The choice that can go with words, and what to write there.
    public var wordsFor: String?
    public var wordsHint: String?
    /// The way on without an answer, where there is one.
    public var skip: String?
    /// It was answered, and the agent hasn't gone on yet.
    public var sending = false
    public var problem: String?

    public init(id: String, kind: Kind) { self.id = id; self.kind = kind }
}

public enum RemoteCoding {
    public static func data<Value: Encodable>(_ value: Value) -> Data { (try? JSONEncoder().encode(value)) ?? Data() }
    public static func read<Value: Decodable>(_ type: Value.Type, _ data: Data) -> Value? { try? JSONDecoder().decode(type, from: data) }

    /// The page's next drawing of a session, with the session it is for.
    public static func chat(_ session: UUID, _ payload: String) -> Data { withUnsafeBytes(of: session.uuid) { Data($0) } + Data(payload.utf8) }
    public static func chat(_ data: Data) -> (session: UUID, payload: String)? {
        guard data.count > 16 else { return nil }
        let id = data.prefix(16).withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) }
        return (UUID(uuid: id), String(decoding: data.dropFirst(16), as: UTF8.self))
    }
}
