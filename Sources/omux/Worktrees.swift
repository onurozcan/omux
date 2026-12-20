import AppKit
import SwiftUI

/// Sessions whose close or clean-up alert is on its way, so a second ⌘W doesn't ask twice.
@MainActor private var asking: Set<UUID> = []

// MARK: - Actions

extension Store {
    /// The folder a session runs in, with ~ expanded.
    func directory(of tab: TabItem) -> String? {
        (tab.directory ?? group(containing: tab.id)?.directory).map { ($0 as NSString).expandingTildeInPath }
    }

    /// Creates the worktree off the main thread, then adds a session that runs in it.
    /// `completion` gets an error message, or nil on success.
    func createWorktreeSession(groupID: UUID, name: String, branch: String, base: String, provider: SessionProvider? = nil,
                               draft: WorkspaceSessionDraft? = nil, completion: @escaping (String?) -> Void) {
        guard let dir = groups.first(where: { $0.id == groupID })?.directory.map({ ($0 as NSString).expandingTildeInPath }) else {
            completion("This project has no folder.")
            return
        }
        Task.detached {
            guard let repo = Git.topLevel(dir) else {
                await MainActor.run { completion("\(dir) isn't a Git repository.") }
                return
            }
            let result = Git.addWorktree(repo: repo, branch: branch, base: base)
            let path = Git.worktreePath(repo: repo, branch: branch)
            await MainActor.run {
                guard result.ok else { completion(result.message); return }
                var tab = TabItem(name: name, directory: path, worktree: Worktree(branch: branch, base: base, repo: repo))
                tab.provider = provider
                tab.command = provider?.command
                let setup = self.groups.first { $0.id == groupID }?.worktreeSetup
                self.addSession(tab, to: groupID, setup: setup)
                draft?.apply(to: tab.id, in: self)
                completion(nil)
            }
        }
    }

    /// ⌘W: a worktree session asks whether to keep its worktree; others close at once.
    func requestClose(_ id: UUID) {
        guard let tab = tab(id), let worktree = tab.worktree, let path = directory(of: tab),
              FileManager.default.fileExists(atPath: path) else {
            closeTab(id)
            return
        }
        guard asking.insert(id).inserted else { return }
        let merged = PullRequestMonitor.shared.requests[id].flatMap { $0.state == .merged ? $0 : nil }
        Task {
            defer { asking.remove(id) }
            // git status takes a while in a big repo or on a slow disk: the window stays live meanwhile.
            let (dirty, ahead, afterMerge) = await Task.detached {
                // nil when git can't compare, e.g. the base branch was deleted or renamed: unknown, not zero.
                (Git.uncommittedFileCount(path),
                 Int(Git.run(["rev-list", "--count", "\(worktree.base)..\(worktree.branch)"], in: worktree.repo).out
                    .trimmingCharacters(in: .whitespacesAndNewlines)),
                 merged.map { Self.commitsAfterMerge(worktree, pr: $0) })
            }.value
            // Closed some other way meanwhile.
            guard let tab = self.tab(id) else { return }
            var facts: [String] = []
            if dirty > 0 { facts.append("\(dirty) uncommitted file\(dirty == 1 ? "" : "s")") }
            if let ahead, ahead > 0 { facts.append("\(ahead) commit\(ahead == 1 ? "" : "s") not in \(worktree.base)") }
            if ahead == nil { facts.append("commits that couldn't be compared with \(worktree.base)") }

            let alert = NSAlert()
            alert.messageText = "Close “\(tab.name)”?"
            if let pr = merged, let afterMerge {
                // A squash or rebase merge leaves the branch's commits "not in" the base.
                alert.informativeText = "Its pull request #\(pr.number) was merged."
                    + afterMerge
                    + (dirty > 0 ? " The worktree has \(dirty) uncommitted file\(dirty == 1 ? "" : "s")." : "")
            } else {
                alert.informativeText = facts.isEmpty
                    ? "Its worktree on “\(worktree.branch)” has nothing that isn't already in \(worktree.base)."
                    : "Its worktree on “\(worktree.branch)” has \(facts.joined(separator: " and "))."
            }
            alert.addButton(withTitle: "Keep Worktree")
            let delete = alert.addButton(withTitle: "Delete Worktree and Branch")
            delete.hasDestructiveAction = true
            alert.addButton(withTitle: "Cancel")
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                closeTab(id)
            case .alertSecondButtonReturn:
                closeAndDeleteWorktree(id, worktree: worktree, path: path)
            default:
                break
            }
        }
    }

    /// Offered once the session's pull request is merged: closes the session and deletes
    /// its worktree and local branch.
    func cleanUpMergedWorktree(_ id: UUID) {
        guard let tab = tab(id), let worktree = tab.worktree, let path = directory(of: tab),
              FileManager.default.fileExists(atPath: path), asking.insert(id).inserted else { return }
        let pr = PullRequestMonitor.shared.requests[id]
        Task {
            defer { asking.remove(id) }
            let (dirty, afterMerge) = await Task.detached {
                (Git.uncommittedFileCount(path), pr.map { Self.commitsAfterMerge(worktree, pr: $0) } ?? "")
            }.value
            guard let tab = self.tab(id) else { return }
            let number = pr.map { " in #\($0.number)" } ?? ""

            let alert = NSAlert()
            alert.messageText = "Delete the worktree for “\(tab.name)”?"
            alert.informativeText = "“\(worktree.branch)” was merged\(number). This closes the session and deletes its worktree and local branch."
                + afterMerge
                + (dirty > 0 ? " \(dirty) uncommitted file\(dirty == 1 ? "" : "s") will be lost." : "")
            let delete = alert.addButton(withTitle: "Delete Worktree and Branch")
            delete.hasDestructiveAction = true
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            closeAndDeleteWorktree(id, worktree: worktree, path: path)
        }
    }

    /// Commits on the branch that the merged pull request doesn't hold, e.g. made after the
    /// merge, which deleting the branch would lose. Unknown when git doesn't have its last commit.
    /// Runs git: call it off the main thread.
    nonisolated private static func commitsAfterMerge(_ worktree: Worktree, pr: PullRequest) -> String {
        switch pr.head.flatMap({ Git.commitCount(after: $0, on: worktree.branch, in: worktree.repo) }) {
        case 0: return ""
        case let count?: return " “\(worktree.branch)” has \(count) commit\(count == 1 ? "" : "s") that \(count == 1 ? "isn't" : "aren't") in it."
        case nil: return " Commits on “\(worktree.branch)” couldn't be compared with it."
        }
    }

    private func closeAndDeleteWorktree(_ id: UUID, worktree: Worktree, path: String) {
        Task {
            do {
                if let tab = tab(id), provider(of: tab) == .codex {
                    try await CodexManager.shared.detach(id)
                }
                closeTab(id)
                deleteWorktree(worktree, path: path)
            } catch { Self.showError("Couldn't stop the Codex session", error.localizedDescription) }
        }
    }

    private func deleteWorktree(_ worktree: Worktree, path: String) {
        Task.detached {
            let result = Git.removeWorktree(worktree, path: path)
            if !result.ok {
                await MainActor.run { Self.showError("Couldn't delete the worktree", result.message) }
            }
        }
    }

    /// Commits, pushes the branch and opens GitHub's pull request page.
    func createPullRequest(_ id: UUID) {
        guard let tab = tab(id), let worktree = tab.worktree, let path = directory(of: tab), gitActivity[id] == nil else { return }
        Task {
            guard await commitIfNeeded(id, path: path, branch: worktree.branch, suggestion: tab.name) else { return }
            gitActivity[id] = "Pushing \(worktree.branch)…"
            Task.detached {
                let (result, url) = Git.pushForPullRequest(worktree, path: path)
                await MainActor.run {
                    self.gitActivity[id] = nil
                    if !result.ok {
                        Self.showError("Couldn't push “\(worktree.branch)”", result.message)
                    } else if let url {
                        NSWorkspace.shared.open(url)
                    } else {
                        Self.showInfo("Pushed “\(worktree.branch)”", "The remote isn't on GitHub, so open the pull request on your host.")
                    }
                }
            }
        }
    }

    /// Merges the session's branch into its base branch in the main checkout.
    func mergeWorktree(_ id: UUID) {
        guard let tab = tab(id), let worktree = tab.worktree, let path = directory(of: tab), gitActivity[id] == nil else { return }
        Task {
            guard await commitIfNeeded(id, path: path, branch: worktree.branch, suggestion: tab.name) else { return }
            gitActivity[id] = "Merging into \(worktree.base)…"
            Task.detached {
                let result = Git.merge(worktree)
                await MainActor.run {
                    self.gitActivity[id] = nil
                    if result.ok {
                        Self.showInfo("Merged “\(worktree.branch)” into “\(worktree.base)”", result.out.trimmingCharacters(in: .whitespacesAndNewlines))
                    } else {
                        Self.showError("Couldn't merge “\(worktree.branch)”", result.message)
                    }
                }
            }
        }
    }

    /// Offers to commit uncommitted work first. Returns false when the user cancels or the
    /// commit fails. Git runs off the main thread, shown in the footer meanwhile: the commit
    /// runs the user's hooks, which can take minutes.
    private func commitIfNeeded(_ id: UUID, path: String, branch: String, suggestion: String) async -> Bool {
        gitActivity[id] = "Checking for changes…"
        let dirty = await Task.detached { Git.uncommittedFileCount(path) }.value
        gitActivity[id] = nil
        guard dirty > 0 else { return true }
        let alert = NSAlert()
        alert.messageText = "Commit \(dirty) changed file\(dirty == 1 ? "" : "s") first?"
        alert.informativeText = "They'll be committed to “\(branch)”. Uncommitted changes aren't part of a merge or pull request."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = suggestion
        field.placeholderString = "Commit message"
        alert.accessoryView = field
        alert.addButton(withTitle: "Commit")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        let message = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        gitActivity[id] = "Committing to \(branch)…"
        let result = await Task.detached { Git.commitAll(in: path, message: message.isEmpty ? suggestion : message) }.value
        gitActivity[id] = nil
        if !result.ok { Self.showError("Couldn't commit", result.message) }
        return result.ok
    }

    static func showError(_ title: String, _ detail: String) {
        Notices.shared.post(title, detail: detail, isError: true)
    }

    static func showInfo(_ title: String, _ detail: String) {
        Notices.shared.post(title, detail: detail, isError: false)
    }
}

// MARK: - New session sheet

struct WorktreeSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let groupID: UUID

    @State private var name = ""
    @State private var branch = ""
    @State private var branchEdited = false
    @State private var base = ""
    @State private var branches: [String] = []
    @State private var repo: String?
    @State private var loaded = false
    @State private var error: String?
    @State private var working = false
    @State private var provider: SessionProvider?
    @State private var draft: WorkspaceSessionDraft?

    private var group: TabGroup? { store.groups.first { $0.id == groupID } }

    private var canCreate: Bool {
        repo != nil && !working && !name.trimmingCharacters(in: .whitespaces).isEmpty
            && !branch.isEmpty && !branch.contains(" ") && !base.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("New Session in Worktree").font(.headline)
                Text("The session works on its own branch in its own folder, so sessions don't touch each other's files.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if loaded && repo == nil {
                Label("\(group?.directory ?? "This project's folder") isn't a Git repository.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Palette.needs)
            } else {
                Form {
                    TextField("Name", text: $name)
                    Picker("Agent", selection: $provider) {
                        Text("Project default").tag(Optional<SessionProvider>.none)
                        Text("Claude Code").tag(Optional(SessionProvider.claude))
                        Text("Codex").tag(Optional(SessionProvider.codex))
                        if Persistence.workspaceEnabled { Text("Gemini").tag(Optional(SessionProvider.gemini)) }
                    }
                    LabeledContent("Branch") {
                        TextField("Branch", text: Binding(get: { branch }, set: { branch = $0; branchEdited = true }))
                            .labelsHidden()
                            .font(.system(.body, design: .monospaced))
                    }
                    Picker("From", selection: $base) {
                        ForEach(branches, id: \.self) { Text($0).tag($0) }
                    }
                    if let repo, !branch.isEmpty {
                        LabeledContent("Folder") {
                            Text((Git.worktreePath(repo: repo, branch: branch) as NSString).abbreviatingWithTildeInPath)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    TextField("Setup", text: Binding(
                        get: { group?.worktreeSetup ?? "" },
                        set: { value in store.updateGroup(groupID) { $0.worktreeSetup = value } }
                    ), prompt: Text("cp \"$OMUX_REPO/.env\" . && npm install"))
                    .font(.system(.body, design: .monospaced))
                    Text(WorktreeSetupHint.text)
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Toggle("Use worktrees for new sessions in \(group?.name ?? "this project")", isOn: Binding(
                    get: { group?.useWorktrees ?? false },
                    set: { value in store.updateGroup(groupID) { $0.useWorktrees = value } }
                ))
            }
            if let error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(Palette.error)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") { create() }.keyboardShortcut(.defaultAction).disabled(!canCreate)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onChange(of: name) { _, value in if !branchEdited { branch = Git.slug(value) } }
        .task { await load() }
    }

    private func load() async {
        draft = store.newWorktreeDraft
        store.newWorktreeDraft = nil
        provider = store.newWorktreeProvider
        store.newWorktreeProvider = nil
        name = "Session \((group?.tabs.count ?? 0) + 1)"
        guard let dir = group?.directory.map({ ($0 as NSString).expandingTildeInPath }) else { loaded = true; return }
        let info = await Task.detached { () -> (String?, [String], String?) in
            guard let repo = Git.topLevel(dir) else { return (nil, [], nil) }
            return (repo, Git.branches(repo), Git.currentBranch(repo))
        }.value
        repo = info.0
        branches = info.1
        base = info.2 ?? info.1.first ?? ""
        loaded = true
    }

    private func create() {
        working = true
        error = nil
        let finalName = name.trimmingCharacters(in: .whitespaces)
        store.createWorktreeSession(groupID: groupID, name: finalName, branch: branch, base: base, provider: provider, draft: draft) { message in
            working = false
            if let message { error = message } else { dismiss() }
        }
    }
}

enum WorktreeSetupHint {
    static let text = "Runs in each new worktree before the session starts, and only starts it if setup succeeds. "
        + "$OMUX_REPO is the main checkout, for copying files Git ignores. Saved with the project."
}

/// Shown in the header strip of a worktree session; opens the Changes tab.
struct BranchChip: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var changes = Changes.shared
    let tabID: UUID
    let worktree: Worktree

    var body: some View {
        Button { store.showPanel(.changes) } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.triangle.branch")
                Text(worktree.branch).lineLimit(1)
                if changes.tabID == tabID, !changes.files.isEmpty {
                    let totals = changes.files.totals
                    Text("+\(totals.added)").foregroundStyle(Palette.done)
                    Text("−\(totals.removed)").foregroundStyle(Palette.error)
                }
            }
            .padding(.horizontal, 7)
            .frame(height: 18)
            .overlay(Capsule().strokeBorder(.primary.opacity(0.15)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("Changes on \(worktree.branch) since \(worktree.base) (⌥⌘2)")
    }
}

/// Allow / Deny for Claude Code's permission prompt, without switching to the session.
struct PermissionButtons: View {
    @EnvironmentObject var store: Store
    let tabID: UUID
    @ObservedObject private var codex = CodexManager.shared
    @State private var details = false

    var body: some View {
        let shown = codex.approval(for: tabID)
        let gemini = store.gemini[tabID]?.approvals.first
        HStack(spacing: 6) {
            if let approval = shown {
                Button { details.toggle() } label: { Image(systemName: "info.circle") }
                    .help(approval.detail)
                    .popover(isPresented: $details) {
                        ScrollView { Text(approval.detail).font(.system(.body, design: .monospaced)).textSelection(.enabled).padding() }
                            .frame(width: 420, height: 180)
                    }
            }
            Button("Allow") { store.answerPermission(tabID, allow: true, codexApproval: shown, geminiApproval: gemini?.id) }
                .buttonStyle(.borderedProminent)
                .disabled(gemini.map { !$0.options.contains { $0.kind == "allow_once" } } ?? false)
            Button("Deny") { store.answerPermission(tabID, allow: false, codexApproval: shown, geminiApproval: gemini?.id) }
                .buttonStyle(.bordered)
        }
        .controlSize(.small)
        .disabled(codex.approval(for: tabID).map { codex.answering.contains($0) } ?? false)
    }
}
