import Foundation

/// A Claude Code subagent of one session. Claude Code writes each one to
/// ~/.claude/projects/<project>/<session>/subagents/agent-<id>.meta.json, with its
/// transcript next to it as agent-<id>.jsonl.
public struct SubAgent: Identifiable, Equatable {
    /// One run of Claude Code's Workflow tool, whose agents come and go by the dozen.
    public struct Run: Hashable {
        /// "wf_2ec10bbf-76d", as the step that started it names it.
        public let id: String
        public let name: String
        public let started: Date
        /// How many of its agents are through. Only those at work are listed.
        public let done: Int

        public init(id: String, name: String, started: Date, done: Int) {
            self.id = id; self.name = name; self.started = started; self.done = done
        }

        public var elapsedText: String { SubAgent.elapsed(from: started, to: Date()) }
    }

    public let id: String
    public let type: String
    public let description: String
    public let background: Bool
    public let depth: Int
    public var finished: Bool
    public let started: Date
    public var ended: Date?
    public let transcript: URL
    public var activity: String?
    public var toolCount: Int
    /// It waits for an answer: by what Claude Code asks omux itself, or by the session's OSC 7501
    /// child records when one matches this agent.
    public var blocked = false
    /// The workflow that started it, when one did.
    public var run: Run?

    public var elapsedText: String { Self.elapsed(from: started, to: ended ?? Date()) }

    private static func elapsed(from start: Date, to end: Date) -> String {
        let seconds = Int(max(0, end.timeIntervalSince(start)))
        return seconds >= 3600 ? "\(seconds / 3600)h \(seconds % 3600 / 60)m" : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// The tool it's using, for tight spaces: "Grep".
    public var shortActivity: String {
        if blocked { return "needs you" }
        if finished { return "done" }
        return activity?.split(separator: " ").first.map(String.init) ?? "starting"
    }
}

/// The file work behind AgentMonitor. Used only on the monitor's queue.
/// Only ever used on AgentMonitor's serial queue.
public final class AgentScanner: @unchecked Sendable {
    public struct Session: Sendable {
        public let tab: UUID
        public let session: String
        public let active: Bool
        /// The ~/.claude/projects folder the session's files appear under, when known.
        public let project: URL?

        public init(tab: UUID, session: String, active: Bool, project: URL?) {
            self.tab = tab; self.session = session; self.active = active; self.project = project
        }
    }

    public init() {}

    private struct Meta: Decodable {
        var agentType: String?
        var description: String?
        var requestShape: String?
        var spawnDepth: Int?
        var finished: Bool?
        var workflowPhase: String?
    }

    /// What a workflow's journal has said so far.
    private struct Journal {
        var offset: UInt64 = 0
        var remainder = Data()
        var running: [String] = []
        var done: Set<String> = []
    }

    private struct Progress {
        var offset: UInt64 = 0
        var remainder = Data()
        var tools = 0
        var activity: String?
    }

    /// How long a finished agent stays listed.
    public static let lingerForeground: TimeInterval = 20
    public static let lingerBackground: TimeInterval = 120

    private var folders: [String: URL] = [:]
    private var misses: [String: Date] = [:]
    private var progress: [String: Progress] = [:]
    private var journals: [String: Journal] = [:]

    /// The agents per session, and the paths whose changes call for another scan: the subagents
    /// folder and the files of agents still running, or, before the folder exists, the nearest
    /// folder on the way to it.
    public func scan(_ sessions: [Session]) -> (agents: [UUID: [SubAgent]], watch: Set<String>) {
        var result: [UUID: [SubAgent]] = [:]
        var watch: Set<String> = []
        for session in sessions {
            guard let folder = folder(for: session.session, in: session.project) else {
                if let project = session.project {
                    let sessionDir = project.appendingPathComponent(session.session)
                    watch.insert(FileManager.default.fileExists(atPath: sessionDir.path) ? sessionDir.path : project.path)
                }
                continue
            }
            watch.insert(folder.path)
            var agents = agents(in: folder, active: session.active)
            if session.active { agents += workflowAgents(in: folder, watch: &watch) }
            for agent in agents where !agent.finished {
                watch.insert(agent.transcript.path)
                watch.insert(agent.transcript.deletingPathExtension().appendingPathExtension("meta.json").path)
            }
            if !agents.isEmpty { result[session.tab] = agents }
        }
        return (result, watch)
    }

    /// The session's subagents folder; it appears with the first subagent.
    private func folder(for session: String, in project: URL? = nil) -> URL? {
        if let folder = folders[session] { return folder }
        // Where the session's files are known to be: a remote session's copy isn't under ~/.claude.
        if let known = project?.appendingPathComponent(session).appendingPathComponent("subagents"),
           FileManager.default.fileExists(atPath: known.path) {
            folders[session] = known
            return known
        }
        if let miss = misses[session], Date().timeIntervalSince(miss) < 3 { return nil }
        let projects = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/projects")
        for name in (try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? [] {
            let folder = projects.appendingPathComponent(name).appendingPathComponent(session).appendingPathComponent("subagents")
            if FileManager.default.fileExists(atPath: folder.path) {
                folders[session] = folder
                return folder
            }
        }
        misses[session] = Date()
        return nil
    }

    /// The agents a workflow has at work. Each run has a folder of its own under the session's
    /// subagents, with a journal that names every agent as it starts and as it is through.
    private func workflowAgents(in subagents: URL, watch: inout Set<String>) -> [SubAgent] {
        let fm = FileManager.default
        let folder = subagents.appendingPathComponent("workflows")
        guard let ids = try? fm.contentsOfDirectory(atPath: folder.path) else { return [] }
        watch.insert(folder.path)
        let records = subagents.deletingLastPathComponent().appendingPathComponent("workflows")
        let scripts = (try? fm.contentsOfDirectory(atPath: records.appendingPathComponent("scripts").path)) ?? []
        return ids.sorted().flatMap { id -> [SubAgent] in
            let run = folder.appendingPathComponent(id), url = run.appendingPathComponent("journal.jsonl")
            let written = modified(url) ?? Date()
            var journal = journals[url.path] ?? Journal()
            guard !journal.running.isEmpty || Date().timeIntervalSince(written) < 1800 else { return [] }
            for line in Transcript.newObjects(url, offset: &journal.offset, remainder: &journal.remainder) {
                guard let agent = line["agentId"] as? String else { continue }
                journal.running.removeAll { $0 == agent }
                if line["type"] as? String == "started" { journal.running.append(agent) } else { journal.done.insert(agent) }
            }
            // The record of a run is written as it ends or is stopped. A run that is taken up again
            // keeps it, and goes on in its journal.
            let over = modified(records.appendingPathComponent(id + ".json")).map { $0.addingTimeInterval(1) > written } ?? false
            if over { journal.running = [] }
            journals[url.path] = journal
            guard !over else { return [] }
            watch.formUnion([run.path, url.path])
            let name = scripts.first { $0.hasSuffix("-\(id).js") }.map { String($0.dropLast(id.count + 4)) }
            let started = try? fm.attributesOfItem(atPath: url.path)[.creationDate] as? Date
            return agents(in: run, active: true, only: journal.running.map { "agent-" + $0 },
                          run: .init(id: id, name: name ?? "Workflow", started: started ?? written, done: journal.done.count))
        }
    }

    private func agents(in folder: URL, active: Bool, only ids: [String]? = nil, run: SubAgent.Run? = nil) -> [SubAgent] {
        let fm = FileManager.default
        let now = Date()
        var agents: [SubAgent] = []
        let names = ids.map { $0.map { $0 + ".meta.json" } } ?? (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasSuffix(".meta.json") {
            let id = String(name.dropLast(".meta.json".count))
            let metaURL = folder.appendingPathComponent(name)
            let transcript = folder.appendingPathComponent(id + ".jsonl")
            let metaDate = modified(metaURL) ?? .distantPast
            let transcriptDate = modified(transcript) ?? metaDate
            // Old agents are skipped by date alone, without opening their files: a running
            // agent keeps writing its transcript, a finished one only lingers briefly.
            let recentlyWritten = now.timeIntervalSince(transcriptDate) < 1800
            guard now.timeIntervalSince(metaDate) < Self.lingerBackground || (active && recentlyWritten) else { continue }
            guard let data = fm.contents(atPath: metaURL.path), let meta = try? JSONDecoder().decode(Meta.self, from: data) else { continue }
            let finished = meta.finished ?? false
            let background = meta.requestShape == "background"
            if finished {
                let linger = background ? Self.lingerBackground : Self.lingerForeground
                guard now.timeIntervalSince(metaDate) < linger else { continue }
            } else {
                guard active, recentlyWritten else { continue }
            }
            var state = progress[transcript.path] ?? Progress()
            read(transcript, into: &state)
            progress[transcript.path] = state
            let started = (try? fm.attributesOfItem(atPath: transcript.path)[.creationDate] as? Date) ?? metaDate
            agents.append(SubAgent(
                id: id,
                type: meta.agentType == "workflow-subagent" ? meta.workflowPhase ?? "agent" : meta.agentType ?? "agent",
                description: meta.description ?? id,
                background: background,
                depth: max(1, meta.spawnDepth ?? 1),
                finished: finished,
                started: started,
                ended: finished ? metaDate : nil,
                transcript: transcript,
                activity: state.activity,
                toolCount: state.tools,
                run: run
            ))
        }
        return agents.sorted { $0.started < $1.started }
    }

    private func modified(_ url: URL) -> Date? {
        try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
    }

    /// Reads only what was appended since last time, counting tool calls.
    private func read(_ url: URL, into state: inout Progress) {
        for object in Transcript.newObjects(url, offset: &state.offset, remainder: &state.remainder) {
            guard object["type"] as? String == "assistant",
                  let content = (object["message"] as? [String: Any])?["content"] as? [[String: Any]] else { continue }
            for item in content where item["type"] as? String == "tool_use" {
                state.tools += 1
                state.activity = Transcript.summary(name: item["name"] as? String ?? "Tool", input: item["input"] as? [String: Any] ?? [:])
            }
        }
    }
}
