import Foundation
import Combine
import Darwin
import OmuxCLIProtocol
import OmuxCore
import SwiftTerm

/// Folder and role are part of the grant. Moving a tab or repointing a project
/// must not carry the authority along to an unrelated workspace.
struct CoordinatorAccess: Codable, Equatable {
    enum Mode: String, Codable, CaseIterable { case off = "Off", read = "Read", control = "Control" }
    struct Grant: Codable, Equatable {
        let root: String
        let mode: Mode
    }
    let source: UUID
    let sourceRoot: String
    let folder: String
    let provider: String
    var grants: [UUID: Grant] = [:]
    var resume = false

    static func localFolder(_ group: TabGroup) -> String? {
        guard let path = group.workflowRoot, path.hasPrefix("/") else { return nil }
        return path
    }

    static func root(_ group: TabGroup) -> String? {
        guard let path = localFolder(group) else { return nil }
        return URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    init?(tab: TabItem, group: TabGroup) {
        guard let root = Self.root(group), tab.resolvedProvider(in: group) != .custom else { return nil }
        source = group.id
        sourceRoot = root
        folder = tab.directory.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL.resolvingSymlinksInPath().path } ?? root
        provider = tab.resolvedProvider(in: group).rawValue
    }

    func matches(_ tab: TabItem, in group: TabGroup) -> Bool {
        guard let current = Self(tab: tab, group: group) else { return false }
        return sameSource(as: current)
    }

    func sameSource(as other: Self) -> Bool {
        source == other.source && sourceRoot == other.sourceRoot && folder == other.folder && provider == other.provider
    }

    func mode(_ group: TabGroup) -> Mode {
        guard let grant = grants[group.id], Self.root(group) == grant.root else { return .off }
        return grant.mode
    }

    mutating func set(_ mode: Mode, for group: TabGroup) {
        guard mode != .off, let root = Self.root(group) else { grants[group.id] = nil; return }
        grants[group.id] = Grant(root: root, mode: mode)
    }

    /// Apply a one-time selection to the same rows the user can see. New
    /// projects never inherit a grant, even when their name matches the filter.
    struct Selection {
        let projects: [TabGroup]
        let filtered: Bool
        let total: Int

        init(_ groups: [TabGroup], filter: String) {
            let local = groups.filter { CoordinatorAccess.localFolder($0) != nil }
            let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
            total = local.count
            filtered = !query.isEmpty
            projects = filtered ? local.filter { $0.name.localizedCaseInsensitiveContains(query) } : local
        }

        func apply(_ mode: Mode, to draft: inout CoordinatorAccess) {
            if mode == .off && !filtered {
                // Include stale grants for projects that are no longer local or open.
                draft.grants.removeAll()
                return
            }
            for project in projects { draft.set(mode, for: project) }
        }
    }

    /// Keep a project grant from reaching a tab explicitly placed in another
    /// repository. Worktrees are allowed only for their recorded parent repo.
    func contains(_ tab: TabItem, in group: TabGroup, cwd: String? = nil) -> Bool {
        guard let grant = grants[group.id], mode(group) != .off else { return false }
        if let cwd, !cwd.isEmpty, !CLIScope.allowed(directory: cwd, within: [grant.root]) {
            guard tab.worktree != nil, let dir = tab.directory, CLIScope.allowed(directory: cwd, within: [dir]) else { return false }
        }
        guard let dir = tab.directory, !dir.isEmpty else { return true }
        if CLIScope.allowed(directory: dir, within: [grant.root]) { return true }
        guard let tree = tab.worktree, CLIScope.allowed(directory: tree.repo, within: [grant.root]),
              tree.branch != "..", !tree.branch.isEmpty else { return false }
        let expected = Git.worktreePath(repo: tree.repo, branch: tree.branch)
        return dir == expected && URL(fileURLWithPath: dir).resolvingSymlinksInPath().path == expected
    }
}

struct CoordinatorJob: Codable, Identifiable, Equatable {
    enum State: String, Codable {
        case queued, starting, sent, working, review, done, failed, cancelled
        var active: Bool { self == .starting || self == .sent || self == .working }
        var pending: Bool { self == .queued || self == .review || self == .starting }
    }
    let id: UUID
    let owner: UUID
    let project: UUID
    let session: UUID
    let provider: String
    let folder: String?
    let key: String?
    let created: Date
    var changed: Date
    var state = State.queued
    var prompt: String
    var detail = ""
    var reviewMode: CoordinatorMode?
    private(set) var approvedMode: CoordinatorMode?

    init(owner: UUID, group: TabGroup, target: TabItem, text: String, key: String?, now: Date = Date()) {
        id = UUID()
        self.owner = owner
        project = group.id
        session = target.id
        provider = target.resolvedProvider(in: group).rawValue
        folder = target.directory
        self.key = key
        created = now
        changed = now
        prompt = text
    }

    mutating func transition(_ next: State, _ message: String = "") {
        reviewMode = nil
        approvedMode = nil
        state = next
        changed = Date()
        detail = message
        if !next.pending { prompt = "" }
    }

    mutating func hold(for mode: CoordinatorMode) {
        transition(.review, mode.rawValue + " · " + mode.explanation)
        reviewMode = mode
    }

    mutating func approveOnce(_ mode: CoordinatorMode) throws {
        guard state == .review, reviewMode == mode, mode.policy == .review else {
            throw CLIUsageError("Agent permissions changed. Review the prompt again.")
        }
        transition(.queued)
        approvedMode = mode
    }

    func allows(_ mode: CoordinatorMode) -> Bool {
        mode.policy == .send || (mode.policy == .review && approvedMode == mode)
    }

    enum LaunchCheck { case proceed, wait, review }

    /// An idle or done status can outlive the process that reported it. Allow
    /// time for the shell to start the TUI after Codex's server connects.
    func checkLaunch(_ runtime: TabRuntime, atShell: Bool, now: Date) -> LaunchCheck {
        if state == .starting && runtime.statusState == .error { return .review }
        guard (state == .starting && runtime.exited) || (runtime.provider != .gemini && atShell) else { return .proceed }
        let since = max(changed, runtime.agentConnectedAt ?? changed)
        return now.timeIntervalSince(since) < 5 ? .wait : .review
    }
}

struct CoordinatorState: Codable {
    var access: [UUID: CoordinatorAccess] = [:]
    var jobs: [CoordinatorJob] = []

    mutating func reconcile() {
        expireReviews()
        for i in jobs.indices {
            switch jobs[i].state {
            case .queued, .starting: jobs[i].transition(.review, "Confirm delivery after reopening omux.")
            case .sent, .working: jobs[i].transition(.failed, "Delivery may have succeeded. Check the conversation before retrying.")
            default: break
            }
        }
    }

    mutating func expireReviews(now: Date = Date()) {
        for i in jobs.indices where jobs[i].state == .review && now.timeIntervalSince(jobs[i].changed) >= 86400 {
            jobs[i].transition(.cancelled, "Review expired after 24 hours.")
        }
    }

    mutating func checkQueueSpace(for owner: UUID) throws {
        expireReviews()
        let pending = jobs.filter { $0.state.pending }
        guard pending.count < 64, pending.filter({ $0.owner == owner }).count < 32 else {
            throw CLIUsageError("Queue full. Cancel or review pending prompts.")
        }
    }

    mutating func configure(_ id: UUID, access value: CoordinatorAccess?) {
        let previous = access[id]
        access[id] = value
        jobs.removeAll { job in
            guard job.owner == id || job.session == id else { return false }
            if job.session == id { return value != nil }
            guard let value, previous?.sameSource(as: value) == true,
                  let grant = value.grants[job.project], grant.mode == .control,
                  previous?.grants[job.project] == grant else { return true }
            return false
        }
    }

    /// Different sessions can work concurrently. A single terminal takes
    /// prompts in arrival order, even when they come from different owners.
    func canDispatch(_ job: CoordinatorJob) -> Bool {
        guard access[job.owner] != nil, job.state == .queued else { return false }
        return !jobs.contains { $0.session == job.session && $0.state.active } &&
            jobs.first(where: { $0.session == job.session && $0.state == .queued })?.id == job.id
    }
}

@MainActor
final class CoordinatorHub: ObservableObject {
    static let shared = CoordinatorHub(file: Persistence.directory.appendingPathComponent("Coordination/access.json"), automatic: true)
    private let storage: AuthenticatedSettingsFile
    private let automatic: Bool
    @Published private(set) var state = CoordinatorState()
    @Published private(set) var issue: String?
    private(set) var readable = true
    private(set) var canArchive = false
    private var timer: Timer?
    private var expiryTimer: Timer?
    private var readers: Set<ObjectIdentifier> = []

    /// Polling one conversation only needs a single short-lived reader.
    func readBriefly(_ model: SessionTranscript) {
        let key = ObjectIdentifier(model)
        guard readers.insert(key).inserted else { return }
        TranscriptModels.shared.show(model)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            TranscriptModels.shared.hide(model)
            readers.remove(key)
        }
    }

    init(file: URL, automatic: Bool = false, key: SettingsSigningKey = .keychain) {
        storage = AuthenticatedSettingsFile(file, key: key)
        self.automatic = automatic
        do {
            guard let data = try storage.read() else { return }
            var saved = try JSONDecoder().decode(CoordinatorState.self, from: data)
            saved.reconcile()
            state = saved
            schedule()
        } catch SettingsFileError.keychain {
            readable = false
            issue = SettingsFileError.keychain.description + " Reopen Omux to reload access."
        } catch SettingsFileError.noKeychain {
            readable = false
            issue = SettingsFileError.noKeychain.description
        } catch {
            readable = false
            canArchive = true
            issue = "Omux couldn’t verify the saved project access. All coordinator grants are disabled."
        }
    }

    /// Explicitly start over, preserving the original file for inspection.
    func archiveUnverifiedAccess() throws {
        guard !readable, canArchive else { return }
        try storage.archive()
        state = CoordinatorState()
        readable = true
        canArchive = false
        issue = nil
    }

    /// Persist before acting. A failed write must not dispatch an unrecorded prompt.
    func commit(_ edit: (inout CoordinatorState) throws -> Void) throws {
        guard readable else { throw CLIUsageError("Coordinator access is unavailable.") }
        var next = state
        try edit(&next)
        try storage.write(JSONEncoder().encode(next))
        state = next
        issue = nil
        schedule()
    }

    func configure(_ id: UUID, _ value: CoordinatorAccess?) throws {
        if value != nil, state.jobs.contains(where: { $0.session == id && $0.state.active }) {
            throw CLIUsageError("Wait for the delegated prompt to finish before granting access.")
        }
        try commit { $0.configure(id, access: value) }
    }

    func forget(_ id: UUID) {
        guard state.access[id] != nil || state.jobs.contains(where: { $0.session == id }) else { return }
        do {
            try commit { data in
                data.configure(id, access: nil)
                data.jobs.removeAll { $0.session == id }
            }
        } catch { issue = error.localizedDescription }
    }

    func access(_ id: UUID, in store: Store) -> CoordinatorAccess? {
        guard Store.cliEnabled, Persistence.workspaceEnabled, let grant = state.access[id],
              let group = store.group(containing: id), let tab = store.tab(id),
              grant.matches(tab, in: group) else { return nil }
        return grant
    }

    func update(_ id: UUID, _ next: CoordinatorJob.State, _ note: String = "") throws {
        guard let i = state.jobs.firstIndex(where: { $0.id == id }) else { return }
        try commit { $0.jobs[i].transition(next, note) }
    }

    /// Only the local review sheet can grant a one-off exception. Compare the
    /// entire displayed job and the live mode before putting it back in the queue.
    func review(_ shown: CoordinatorJob, allow: Bool, store: Store) throws {
        guard let i = state.jobs.firstIndex(of: shown), shown.state.pending else {
            throw CLIUsageError("The prompt changed. Review the latest request.")
        }
        guard allow else { try update(shown.id, .cancelled, "Declined in Omux."); return }
        guard shown.state == .review, Date().timeIntervalSince(shown.changed) < 86400,
              authorized(shown, in: store) != nil, Self.validPrompt(shown.prompt) else {
            throw CLIUsageError("Access changed or this request expired. Send a new prompt.")
        }
        let current = CoordinatorMode.current(shown.session, in: store)
        try commit { data in
            if current.policy == .send || shown.reviewMode == nil {
                data.jobs[i].transition(.queued)
            } else if shown.reviewMode != current || current.policy == .hold {
                data.jobs[i].hold(for: current)
            } else {
                try data.jobs[i].approveOnce(current)
            }
        }
    }

    private func schedule() {
        guard automatic else { return }
        expiryTimer?.invalidate()
        if let oldest = state.jobs.filter({ $0.state == .review }).map(\.changed).min() {
            let delay = max(1, oldest.addingTimeInterval(86400).timeIntervalSinceNow)
            expiryTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
                Task { @MainActor in
                    do { try self?.commit { $0.expireReviews() } }
                    catch { self?.issue = "Could not expire old coordinator prompts." }
                }
            }
        }
        guard state.jobs.contains(where: { $0.state.active || $0.state == .queued }) else {
            timer?.invalidate()
            timer = nil
            return
        }
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.75, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick(in: Store.shared) }
        }
    }

    func record(_ tab: UUID, status: TabRuntime.StatusState?, interrupted: Bool = false) {
        guard let job = state.jobs.first(where: { $0.session == tab && ($0.state == .sent || $0.state == .working) }) else { return }
        do {
            if interrupted { try update(job.id, .failed, "Interrupted."); return }
            switch status {
            case .working, .blocked:
                if job.state == .sent { try update(job.id, .working) }
            case .error: try update(job.id, .failed, "Agent reported an error.")
            case .done: try update(job.id, .done)
            case .idle where job.state == .working: try update(job.id, .done)
            default: break
            }
        } catch { issue = error.localizedDescription }
    }
}

extension CoordinatorHub {
    static func blocked(_ id: UUID, in store: Store) -> Bool {
        store.runtime[id]?.statusState == .blocked || store.runtime[id]?.statusKind == "optionalQuestion"
            || store.gemini[id]?.approvals.isEmpty == false || store.inputDialogOpen(id)
    }

    static func supported(_ tab: TabItem, in group: TabGroup) -> Bool {
        let provider = tab.resolvedProvider(in: group)
        guard provider.isAgent, !group.isRemote, (tab.command ?? group.command) == provider.command else { return false }
        return provider != .claude || (!tab.skipsPermissions(in: group) && !UserDefaults.standard.bool(forKey: Prefs.bypassPermissions))
    }

    func tick(in store: Store) {
        for job in state.jobs where job.state.active || job.state == .queued {
            do { try advance(job, in: store) } catch {
                issue = "Could not save coordinator state. Delivery paused."
                timer?.invalidate()
                timer = nil
                return
            }
        }
    }

    private func authorized(_ job: CoordinatorJob, in store: Store) -> CoordinatorAccess? {
        guard let grant = access(job.owner, in: store), let group = store.group(containing: job.session),
              let target = store.tab(job.session), group.id == job.project,
              grant.mode(group) == .control, grant.contains(target, in: group, cwd: store.runtime[target.id]?.cwd),
              job.owner != target.id, state.access[target.id] == nil,
              Self.supported(target, in: group), target.directory == job.folder,
              target.resolvedProvider(in: group).rawValue == job.provider else { return nil }
        return grant
    }

    private func advance(_ job: CoordinatorJob, in store: Store) throws {
        if job.state == .queued && !state.canDispatch(job) { return }
        guard let grant = authorized(job, in: store) else {
            try update(job.id, .cancelled, "Access changed.")
            return
        }
        let id = job.session
        let rt = store.runtime[id] ?? TabRuntime(exited: true)
        let now = Date()
        let elapsed = now.timeIntervalSince(job.changed)
        if job.state == .sent || job.state == .working {
            if rt.exited || rt.statusState == .error {
                try update(job.id, .failed, "Agent stopped. Check its conversation.")
            } else if job.state == .sent && elapsed > 30 {
                try update(job.id, .failed, "No acknowledgement. Check the session before retrying.")
            } else if elapsed > 7200 {
                try update(job.id, .failed, "Tracking timed out. The agent may still be running.")
            }
            return
        }
        if elapsed > (job.state == .starting ? 120 : 3600) {
            try update(job.id, .review, "Not delivered. Check the target and retry.")
            return
        }
        guard Self.validPrompt(job.prompt) else {
            try update(job.id, .cancelled, "Invalid prompt. Send a new message.")
            return
        }
        guard !store.isStarting(id), !Self.blocked(id, in: store) else { return }
        switch job.checkLaunch(rt, atShell: store.terminalAtShell(id), now: now) {
        case .wait: return
        case .review:
            try update(job.id, .review, "Not delivered. Check the target terminal, start the agent and requeue this prompt.")
            return
        case .proceed: break
        }
        guard rt.statusState != .working else { return }
        guard let target = store.tab(id), let folder = store.directory(of: target),
              Self.folderExists(folder), SessionProvider.claude.startsAutomatically(in: folder) else {
            try update(job.id, .failed, "Choose an existing project folder.")
            return
        }
        if rt.statusState == .error {
            try update(job.id, .failed, "Check the agent error in the target session.")
            return
        }
        let stopped = rt.exited || store.terminal(ifRunning: id) == nil ||
            (rt.statusState == nil && !rt.agentConnected && !rt.busy && !store.shellRunsAgent(id))
        if stopped {
            guard job.state != .starting else { return }
            guard job.approvedMode == nil else {
                try update(job.id, .review, "The agent stopped. Review again after starting it.")
                return
            }
            guard grant.resume, rt.exited || store.terminal(ifRunning: id) == nil || rt.provider == .gemini else {
                try update(job.id, .review, "Start the agent in omux before retrying.")
                return
            }
            try update(job.id, .starting)
            store.launch(id)
            return
        }
        guard rt.provider?.rawValue == job.provider else { return }
        var claudePID: pid_t?
        switch rt.provider {
        case .codex:
            guard rt.agentConnected, CodexManager.shared.isConnected(id) else { return }
        case .gemini:
            guard store.gemini[id]?.ready == true, store.gemini[id]?.changing == false else { return }
        case .claude:
            claudePID = store.foregroundClaude(id)
            guard claudePID != nil, Self.claudeReady(id, store: store) else { return }
        default: return
        }
        let mode = CoordinatorMode.current(id, in: store)
        guard job.allows(mode) else {
            try commit { data in
                if let i = data.jobs.firstIndex(of: job) { data.jobs[i].hold(for: mode) }
            }
            Notices.shared.post("Review prompt for \(target.name)", detail: mode.rawValue + " · Open coordinator activity.", isError: false)
            return
        }
        try update(job.id, .sent)
        Notices.shared.post("Coordinator → \(target.name)", detail: "Sending an agent prompt.", isError: false)
        switch rt.provider {
        case .codex:
            Task { @MainActor in
                guard self.state.jobs.contains(where: { $0.id == job.id && $0.state == .sent }),
                      self.authorized(job, in: store) != nil, !Self.blocked(id, in: store),
                      CoordinatorMode.current(id, in: store) == mode else {
                    try? self.update(job.id, .failed, "Target changed before delivery."); return
                }
                do { try await CodexManager.shared.coordinatorPrompt(job.prompt, tabID: id) }
                catch { try? self.update(job.id, .failed, "Codex did not confirm delivery. Check the session.") }
            }
        case .gemini:
            if store.gemini[id]?.send(job.prompt) != true { try update(job.id, .failed, "Gemini is unavailable.") }
        case .claude:
            // Claude Code is a TUI. Only paste at an empty prompt with bracketed
            // paste enabled. Recheck the agent and the grant before Return.
            guard let view = store.terminal(ifRunning: id), let claudePID, store.foregroundClaude(id) == claudePID,
                  Self.claudeReady(id, store: store, mode: mode) else {
                try update(job.id, .failed, "Claude input changed before delivery.")
                return
            }
            let generation = view.interruptGeneration
            view.paste(job.prompt)
            Task { @MainActor [weak view] in
                try? await Task.sleep(for: .milliseconds(200))
                guard let view, self.state.jobs.contains(where: { $0.id == job.id && $0.state == .sent }),
                      self.authorized(job, in: store) != nil, store.foregroundClaude(id) == claudePID,
                      store.terminal(ifRunning: id) === view, view.interruptGeneration == generation,
                      Self.claudeReady(id, store: store, pasted: job.prompt, mode: mode) else {
                    // Do not erase a user's draft or send cleanup keys to an unverified process.
                    let warning = "Unsent coordinator text may remain in Claude. Delete it before pressing Return."
                    Notices.shared.post("Delivery stopped · \(target.name)", detail: warning, isError: true)
                    try? self.update(job.id, .failed, warning)
                    return
                }
                view.send(txt: "\r")
            }
        default: break
        }
    }

    private static func claudeReady(_ id: UUID, store: Store, pasted: String? = nil, mode: CoordinatorMode? = nil) -> Bool {
        guard let view = store.terminal(ifRunning: id),
              let rt = store.runtime[id], rt.provider == .claude, rt.statusState != .working,
              rt.statusState != .error, !Self.blocked(id, in: store),
              let screen = view.terminalContentSnapshot(region: .history(maximumScrollbackRows: 0)) else { return false }
        return claudeInput(screen, pasted: pasted, mode: mode)
    }

    static func claudeInput(_ screen: TerminalContentSnapshot, pasted: String?, mode: CoordinatorMode?) -> Bool {
        guard screen.inputState.bracketedPasteMode else { return false }
        var rows = screen.rows[...]
        while let last = rows.last, last.text.isEmpty { rows = rows.dropLast() }
        rows = rows.suffix(18)
        let lines = rows.map(\.text)
        if let mode, CoordinatorMode.claude(lines) != mode { return false }
        if claudeInput(lines, pasted: pasted) { return true }

        // Claude draws an example at the cursor on a fresh session. A real draft
        // with the same words is still a draft. Only ignore a styled hint at the
        // start of an otherwise empty composer, never during post-paste checks.
        guard pasted == nil,
              let i = rows.firstIndex(where: { $0.absoluteRow == screen.cursorRow }),
              let marker = rows[i].cells.firstIndex(where: { $0.text == "❯" }),
              rows[i].text.trimmingCharacters(in: .whitespaces).hasPrefix("❯"),
              let first = rows[i].cells.dropFirst(marker + 1).firstIndex(where: {
                  !$0.text.trimmingCharacters(in: .whitespaces).isEmpty
              }), screen.cursorColumn == first else { return false }
        let hint = rows[i].cells[first...].filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty && $0.text != "\0" }
        let text = rows[i].text.trimmingCharacters(in: .whitespaces).dropFirst()
            .trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\u{a0}", with: " ")
        guard text.hasPrefix("Try \""), text.hasSuffix("\""), hint.count > 5,
              hint.dropFirst().allSatisfy({ cell in
                  let a = cell.attribute
                  if a.style.contains(.dim) { return true }
                  switch a.fg {
                  case let .trueColor(red, green, blue): return red == green && green == blue
                  case let .ansi256(code): return code == 8 || (232...255).contains(code)
                  default: return false
                  }
              }) else { return false }
        var stripped = lines
        stripped[i - rows.startIndex] = "❯"
        return claudeInput(stripped, pasted: nil)
    }

    static func claudeInput(_ lines: [String], pasted: String?) -> Bool {
        let rows = lines.map { $0.trimmingCharacters(in: .whitespaces) }
        let rules = rows.indices.filter { rows[$0].count > 10 && rows[$0].allSatisfy { $0 == "─" } }
        guard rules.count >= 2, !Store.showsChoice(rows) else { return false }
        let box = rows[(rules[rules.count - 2] + 1)..<rules[rules.count - 1]].filter { !$0.isEmpty }
        guard let first = box.first, first.hasPrefix("❯") || first.hasPrefix(">") else { return false }
        let input = ([String(first.dropFirst())] + box.dropFirst()).joined().filter { !$0.isWhitespace }
        guard let pasted else { return input.isEmpty }
        return !input.isEmpty && input == pasted.filter { !$0.isWhitespace }
    }
}
