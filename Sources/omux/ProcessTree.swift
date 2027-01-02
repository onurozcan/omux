import Darwin
import Foundation
import os

/// The processes under a session's shell.
///
/// Read one parent at a time, never as the whole process list: for that list macOS waits on
/// every process that is just starting, and while an iPhone simulator brought up its few
/// hundred, one read took three seconds, on the main thread. A parent's children come back in
/// microseconds whatever else is starting.
enum ProcessTree {
    /// Where the looks that repeat are made, so that none of them holds the window.
    private static let queue = DispatchQueue(label: "omux.processes", qos: .userInitiated)

    static func look<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    static func children(of pid: pid_t) -> [pid_t] {
        // 0 is a shell that hasn't started, not the kernel.
        guard pid > 0 else { return [] }
        var room = 64
        while true {
            var pids = [pid_t](repeating: 0, count: room)
            let count = Int(proc_listchildpids(pid, &pids, Int32(room * MemoryLayout<pid_t>.stride)))
            guard count > 0 else { return [] }
            // Filled to the last place: there may be more.
            if count < room || room >= 1 << 16 { return Array(pids.prefix(min(count, room))) }
            room *= 4
        }
    }

    static func hasChild(_ pid: pid_t) -> Bool { !children(of: pid).isEmpty }

    /// The folder a process works in.
    static func folder(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return path.isEmpty ? nil : path
    }

    /// Every process under `pid`: the shell's children, theirs, and so on.
    static func descendants(of pid: pid_t) -> [pid_t] {
        var found = children(of: pid)
        var seen = Set(found).union([pid])
        var next = 0
        while next < found.count {
            found += children(of: found[next]).filter { seen.insert($0).inserted }
            next += 1
        }
        return found
    }

    /// Whether an agent runs under `shell`: `claude` or `codex` themselves, or the node that runs them.
    static func runsAgent(under shell: pid_t) -> Bool {
        descendants(of: shell).contains { name(of: $0).map(Store.isAgentProcess) == true }
    }

    /// Whether `group`, the program in front of `shell`'s terminal, is an agent. That is mostly its
    /// first process; a script or an npm that starts one is before it.
    static func isAgent(_ group: pid_t, under shell: pid_t) -> Bool {
        isAgent(group) || descendants(of: shell).contains { getpgid($0) == group && isAgent($0) }
    }

    /// Anything can run in a node: one that is an agent was started with its name.
    private static func isAgent(_ pid: pid_t) -> Bool {
        guard let name = name(of: pid) else { return false }
        let agents = ["claude", "codex"], words = arguments(of: pid)
        return agents.contains(name) || words.first.map { agents.contains(($0 as NSString).lastPathComponent) } == true
            || Store.isAgentProcess(name) && words.dropFirst().prefix(2).contains { word in agents.contains { word.contains($0) } }
    }

    /// The short name (`p_comm`) of the process.
    static func name(of pid: pid_t) -> String? {
        info(of: pid).map { info in
            withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
    }

    /// When the process started, which tells a pid's process from a later one with the same pid.
    static func startTime(of pid: pid_t) -> String? {
        info(of: pid).map { "\($0.kp_proc.p_starttime.tv_sec).\($0.kp_proc.p_starttime.tv_usec)" }
    }

    private static func info(of pid: pid_t) -> kinfo_proc? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info
    }

    /// The environment one of the user's own processes was started with.
    static func environment(of pid: pid_t) -> [String: String] {
        var argmax: Int32 = 0
        var length = MemoryLayout<Int32>.size
        var limit: [Int32] = [CTL_KERN, KERN_ARGMAX]
        guard sysctl(&limit, 2, &argmax, &length, nil, 0) == 0, argmax > 0 else { return [:] }
        var bytes = [UInt8](repeating: 0, count: Int(argmax))
        var size = bytes.count
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        guard sysctl(&mib, 3, &bytes, &size, nil, 0) == 0 else { return [:] }
        return Store.processArguments(Array(bytes.prefix(size))).environment
    }
}

/// The conversations the `claude` processes under a shell are on. Claude Code records each in
/// <config>/sessions/<pid>.json and keeps it current through /clear and /resume. <config> is the
/// process's CLAUDE_CONFIG_DIR when it runs with one, else ~/.claude. Usable from any thread.
final class ClaudeProcesses: Sendable {
    static let shared = ClaudeProcesses()

    /// The CLAUDE_CONFIG_DIR each process was started with, "" for none, by pid and start time:
    /// read once per process, since the sessions are looked up many times a minute.
    private let configDirectories = OSAllocatedUnfairLock<[String: String]>(initialState: [:])

    func sessions(under shell: pid_t) -> [String] {
        ProcessTree.descendants(of: shell).compactMap(session(of:))
    }

    func session(of pid: pid_t) -> String? {
        Store.claudeSessionID(pidFile: Store.claudePidFile(pid, configDirectory: configDirectory(of: pid), home: NSHomeDirectory()))
    }

    private func configDirectory(of pid: pid_t) -> String {
        guard let started = ProcessTree.startTime(of: pid) else { return "" }
        let key = "\(pid)@\(started)"
        if let known = configDirectories.withLock({ $0[key] }) { return known }
        // A build starts thousands of processes that are gone in a moment, and each read takes
        // a megabyte of buffer: only a process that has stayed a few seconds is asked. `claude`
        // has, by the time its conversation matters; until then it is looked for in ~/.claude.
        guard let since = Double(started), Date().timeIntervalSince1970 - since > 3 else { return "" }
        let directory = ProcessTree.environment(of: pid)["CLAUDE_CONFIG_DIR"] ?? ""
        configDirectories.withLock {
            if $0.count > 512 { $0.removeAll() }
            $0[key] = directory
        }
        return directory
    }
}

/// What it takes to find the conversation a session's `claude` is on, gathered on the main
/// actor so that the looking can be done off it.
struct ClaudeLook: Sendable {
    /// The conversation omux started the session with.
    let pinned: String
    /// The session's shell, while it runs.
    let shell: pid_t?
    let project: URL?
    /// Where it keeps its files, when that isn't ~/.claude.
    let config: String?

    private var live: [String] { shell.map(ClaudeProcesses.shared.sessions(under:)) ?? [] }

    func transcript() -> URL? {
        Store.claudeTranscriptURL(pinned: pinned, live: live) { Store.claudeTranscriptURL($0, config: config) }
    }

    func conversation() -> (session: String, project: URL?) {
        Store.claudeConversation(pinned: pinned, live: live, project: project) { Store.claudeTranscriptURL($0, config: config) }
    }
}
