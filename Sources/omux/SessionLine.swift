import Darwin
import OmuxCore
import SwiftUI

// What a session's row says of it, in the list and in the menu bar.

/// What it wants, what it is at, or what it did last.
struct SessionLine: Equatable {
    enum Tone { case asks, works, done, failed, quiet }
    var tone: Tone
    var text: String
    /// What follows that as it is written: a command, a file.
    var code: String?
    /// Where it stands in its own list of tasks.
    var step: Int?
    var steps: Int?
    /// Lines its last turn put in and took out.
    var added = 0
    var removed = 0

    /// nil while there is nothing to say: the row stays one line. It stays while the agent is up,
    /// also once it was seen, so the list doesn't move with every turn.
    init?(_ rt: TabRuntime, glance: SessionGlance? = nil, question: String? = nil, agents: Int = 0, program: String? = nil, starting: Bool = false) {
        if rt.needsDecision || rt.awaitsPermission {
            let wish = Self.wish(rt, question: question)
            (tone, text, code) = (.asks, wish.words, wish.code)
        } else if rt.shownState == .error {
            (tone, text) = (.failed, rt.shownDetail ?? "Stopped with an error")
        } else if rt.shownState == .working {
            (tone, text) = (.works, agents > 1 ? "\(agents) agents at work" : glance?.doing ?? rt.shownDetail ?? "Working…")
            (step, steps) = (glance?.step, glance?.steps)
        } else if starting {
            (tone, text) = (.quiet, "Starting…")
        } else if let program {
            (tone, text) = (.quiet, program)
        } else if rt.exited, !rt.hasNews {
            return nil
        } else if rt.statusKind == TabRuntime.background {
            (tone, text, code) = (.quiet, "Still runs", rt.statusDetail ?? "a command")
        } else if rt.statusKind == "interrupted" {
            (tone, text) = (.quiet, "Stopped by you")
        } else if let glance, rt.shownState != nil, glance.files > 0 || glance.said != nil {
            tone = rt.hasNews ? .done : .quiet
            if glance.files > 0 {
                text = "Done · \(glance.files) file\(glance.files == 1 ? "" : "s")"
                (added, removed) = (glance.added, glance.removed)
            } else { text = glance.said ?? "Done" }
        } else if rt.hasNews, rt.shownState == .done {
            (tone, text) = (.done, "Done")
        } else { return nil }
    }

    var color: Color {
        switch tone {
        case .asks: WorkspaceStyle.amber
        case .works: WorkspaceStyle.ice
        case .done: WorkspaceStyle.mint
        case .failed: WorkspaceStyle.red
        case .quiet: WorkspaceStyle.muted
        }
    }

    /// As one text, for a tooltip or a notification.
    var words: String {
        let place = step.flatMap { step in steps.map { ", task \(step) of \($0)" } } ?? ""
        let stat = added + removed > 0 ? " +\(added) −\(removed)" : ""
        return [text, code].compactMap { $0 }.joined(separator: " ") + place + stat
    }

    private static func wish(_ rt: TabRuntime, question: String?) -> (words: String, code: String?) {
        if let wants = rt.wants { return (wants.message, nil) }
        let detail = rt.shownDetail
        if detail == TabRuntime.Ask.plan.message || detail?.hasPrefix("approve ExitPlanMode:") == true { return ("Has a plan to review", nil) }
        if rt.asks?.isStart == true, let detail { return (detail, nil) }
        if rt.awaitsPermission { return wish(detail) }
        if let question { return (question, nil) }
        // Claude Code names the first of its questions, also when that one has its answer.
        if rt.provider == .claude || detail == nil { return (rt.shownKind == "auth" ? "Needs you to sign in" : "Waits for your answer", nil) }
        return (detail ?? "Waits for your answer", nil)
    }

    /// "approve Bash: npm test" as what it wants to do. Codex and Gemini only name what it is about.
    static func wish(_ detail: String?) -> (words: String, code: String?) {
        guard let detail, detail != "permission prompt", detail != "permission" else { return ("Wants your permission", nil) }
        guard detail.hasPrefix("approve ") else { return ("Wants your OK for", detail) }
        let asked = String(detail.dropFirst("approve ".count))
        if let call = asked.wholeMatch(of: #/(.+) - (\S+) \(MCP\)(?:: .*)?/#) {
            return ("Wants to use \(call.2.replacing("_", with: " ")) from \(call.1)", nil)
        }
        guard let colon = asked.firstRange(of: ": ") else { return ("Wants to use \(asked)", nil) }
        let tool = String(asked[..<colon.lowerBound]), about = String(asked[colon.upperBound...])
        var file: String { (about as NSString).lastPathComponent }
        switch tool {
        case "Bash", "PowerShell": return ("Wants to run", about)
        case "Edit", "MultiEdit", "NotebookEdit": return ("Wants to edit", file)
        case "Write": return ("Wants to write", file)
        case "Read": return ("Wants to read", file)
        case "WebFetch": return ("Wants to open", about)
        case "WebSearch": return ("Wants to search the web for", about)
        default: return ("Wants to use \(tool.replacing("_", with: " "))", nil)
        }
    }
}

/// The line under a session's name, and how far it is along its tasks.
struct SessionLineView: View {
    let line: SessionLine

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Self.text(line.text, line.color, code: line.code).lineLimit(1)
                if line.added + line.removed > 0 { Stat(added: line.added, removed: line.removed).fixedSize() }
            }
            if let step = line.step, let steps = line.steps { TaskBar(step: step, steps: steps) }
        }
        .help(line.words)
        .accessibilityElement(children: .ignore).accessibilityLabel(line.words)
    }

    static func text(_ words: String, _ color: Color, code: String?, size: CGFloat = 11) -> Text {
        let said = Text(verbatim: words).foregroundStyle(color)
        guard let code else { return said.font(.system(size: size)) }
        return (said + Text(verbatim: " ") + Text(verbatim: code).font(.system(size: size, design: .monospaced)).foregroundStyle(WorkspaceStyle.ink))
            .font(.system(size: size))
    }
}

/// An agent's own list of tasks: those done, the one it is at, and the rest.
struct TaskBar: View {
    let step: Int
    let steps: Int

    var body: some View {
        // Too many to tell apart are one bar.
        let parts = steps > 14 ? 14 : steps, at = steps > 14 ? Int((Double(step - 1) / Double(steps) * 14).rounded(.down)) + 1 : step
        HStack(spacing: 3) {
            ForEach(0..<parts, id: \.self) { part in
                RoundedRectangle(cornerRadius: 1)
                    .fill(part < at - 1 ? WorkspaceStyle.ice : part == at - 1 ? WorkspaceStyle.ice.opacity(0.45) : WorkspaceStyle.stroke)
                    .frame(height: 3)
            }
        }
        .accessibilityHidden(true)
    }
}

/// How long ago, as short as it goes: "4m". It moves on by itself.
struct SessionAge: View {
    let date: Date?

    var body: some View {
        if let date {
            TimelineView(.everyMinute) { _ in
                Text(verbatim: Self.words(date)).font(.system(size: 10)).monospacedDigit().foregroundStyle(WorkspaceStyle.faint).fixedSize()
            }
        }
    }

    static func words(_ date: Date, now: Date = Date()) -> String {
        let minutes = Int(max(0, now.timeIntervalSince(date)) / 60)
        switch minutes {
        case 0: return "now"
        case ..<60: return "\(minutes)m"
        case ..<1440: return "\(minutes / 60)h"
        case ..<10_080: return "\(minutes / 1440)d"
        case ..<525_600: return "\(minutes / 10_080)w"
        default: return "\(minutes / 525_600)y"
        }
    }
}

/// Draws its content again when what is known of one session's last turn changes, and not with
/// every other session's.
struct WithGlance<Content: View>: View {
    private let id: UUID
    private let content: (SessionGlance?) -> Content
    @State private var glance: SessionGlance?

    init(_ id: UUID, @ViewBuilder content: @escaping (SessionGlance?) -> Content) {
        self.id = id
        self.content = content
        _glance = State(initialValue: HomeFeed.shared.glances[id])
    }

    var body: some View {
        content(glance).onReceive(HomeFeed.shared.$glances.map { [id] in $0[id] }.removeDuplicates()) { glance = $0 }
    }
}

extension Store {
    /// A question a session asks, when it is a single one: the others have a card to go through.
    func question(of id: UUID) -> String? {
        let asked = runtime[id]?.provider == .codex ? CodexManager.shared.question(for: id) : ClaudeHooks.shared.existing(id)?.questions as AgentQuestions?
        guard let asked, asked.form == nil, let first = asked.prompts.first else { return nil }
        return asked.prompts.count == 1 ? first.question : "\(asked.prompts.count) questions for you"
    }

    /// Something runs in it: its agent, also between two turns, or a program in a plain shell.
    func isRunning(_ tab: TabItem) -> Bool {
        guard let rt = runtime[tab.id], !rt.exited else { return false }
        guard transcriptProvider(of: tab).isAgent else { return ShellPrograms.shared.words[tab.id] != nil }
        return rt.busy || rt.agentConnected || [.working, .blocked].contains(rt.shownState) || isStarting(tab.id)
            || startTyped[tab.id].map { Date().timeIntervalSince($0) < 8 } == true
    }

    /// A project's sessions with those that run first. Each part keeps its order.
    func runningFirst(_ tabs: [TabItem]) -> [TabItem] {
        let running = Set(tabs.filter(isRunning).map(\.id))
        return running.isEmpty ? tabs : tabs.filter { running.contains($0.id) } + tabs.filter { !running.contains($0.id) }
    }
}

// MARK: - Plain shells

/// What runs in the plain shells, as "npm run dev · localhost:5173".
@MainActor
final class ShellPrograms: ObservableObject {
    static let shared = ShellPrograms()
    @Published private(set) var words: [UUID: String] = [:]
    /// Seen once. A command that is over in a moment never gets a name here, and the list stays as it is.
    private var seen: [UUID: pid_t] = [:]
    private var looking = false

    func look(in store: Store) {
        guard !looking else { return }
        let shells = store.allTabs.compactMap { tab, group -> (id: UUID, pid: pid_t)? in
            guard !group.isRemote, !store.transcriptProvider(of: tab).isAgent, let view = store.terminal(ifRunning: tab.id) else { return nil }
            return (tab.id, view.process.shellPid)
        }
        guard !shells.isEmpty || !words.isEmpty else { return }
        looking = true
        Task {
            let found = await ProcessTree.look { shells.map { ($0.id, Self.program(under: $0.pid)) } }
            looking = false
            var now: [UUID: String] = [:], first: [UUID: pid_t] = [:]
            for (id, program) in found {
                guard let program else { continue }
                first[id] = program.pid
                if seen[id] == program.pid { now[id] = program.words }
            }
            seen = first
            if now != words { words = now }
        }
    }

    nonisolated private static func program(under shell: pid_t) -> (pid: pid_t, words: String)? {
        // The last one that was started: the others were sent to the background.
        guard let pid = ProcessTree.children(of: shell).max(), let words = words(ProcessTree.arguments(of: pid)) else { return nil }
        let port = ([pid] + ProcessTree.descendants(of: pid)).lazy.compactMap { ProcessTree.listeningPorts(of: $0).min() }.first
        return (pid, words + (port.map { " · localhost:\($0)" } ?? ""))
    }

    /// The command as it was typed: "npm run dev", which runs as "node /opt/homebrew/bin/npm run dev".
    nonisolated static func words(_ arguments: [String]) -> String? {
        var parts = arguments.filter { !$0.isEmpty }
        func name(_ path: String) -> String { path.contains("/") && !path.contains(" ") ? (path as NSString).lastPathComponent : path }
        guard let first = parts.first else { return nil }
        let interpreters = ["node", "bun", "deno", "python", "python3", "ruby", "perl", "sh", "bash", "zsh"]
        if parts.count > 1, interpreters.contains(name(first).lowercased()), parts[1].contains("/") { parts.removeFirst() }
        parts[0] = name(parts[0])
        // The Mac's own runs as the app inside its framework.
        if parts[0] == "Python" { parts[0] = "python3" }
        let words = parts.joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.isEmpty ? nil : words.count > 80 ? words.prefix(79) + "…" : words
    }
}

extension ProcessTree {
    /// What a process was started with, its own name first.
    static func arguments(of pid: pid_t) -> [String] {
        var limit: Int32 = 0, length = MemoryLayout<Int32>.size
        var name: [Int32] = [CTL_KERN, KERN_ARGMAX]
        guard sysctl(&name, 2, &limit, &length, nil, 0) == 0, limit > 0 else { return [] }
        var bytes = [UInt8](repeating: 0, count: Int(limit)), size = bytes.count
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        guard sysctl(&mib, 3, &bytes, &size, nil, 0) == 0 else { return [] }
        return Store.processArguments(Array(bytes.prefix(size))).arguments
    }

    /// The TCP ports a process takes connections on.
    static func listeningPorts(of pid: pid_t) -> [Int] {
        let stride = MemoryLayout<proc_fdinfo>.stride, room = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard room > 0 else { return [] }
        var files = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(room) / stride + 8)
        let filled = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &files, Int32(files.count * stride))
        guard filled > 0 else { return [] }
        return files.prefix(Int(filled) / stride).compactMap { file in
            guard file.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) else { return nil }
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.stride)
            guard proc_pidfdinfo(pid, file.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size, info.psi.soi_kind == Int32(SOCKINFO_TCP),
                  info.psi.soi_proto.pri_tcp.tcpsi_state == Int32(TSI_S_LISTEN) else { return nil }
            return Int(UInt16(truncatingIfNeeded: info.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport).byteSwapped)
        }
    }
}
