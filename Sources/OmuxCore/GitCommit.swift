import Foundation

/// Committing what was changed in a folder: chosen files as they are, and the way back.
extension Git {
    /// A folder's uncommitted files, and where a commit of them would go.
    public struct CommitPlace: Equatable {
        public let root: String
        /// nil without a branch checked out.
        public let branch: String?
        public let files: [ChangedFile]
        /// Nothing was committed here yet.
        public let first: Bool
        /// What is under way there, "merge" or "rebase": git only takes that as a whole.
        public let underway: String?
        /// Where a push goes. nil without a remote, or with several and none of them chosen.
        public let remote: String?
        /// The titles of the latest commits.
        public let titles: [String]

        public init(root: String, branch: String?, files: [ChangedFile], first: Bool = false, underway: String? = nil, remote: String? = nil, titles: [String] = []) {
            (self.root, self.branch, self.files, self.first, self.underway, self.remote, self.titles) = (root, branch, files, first, underway, remote, titles)
        }
    }

    public struct Commit: Equatable, Sendable {
        public let id: String
        public let branch: String?
        public let files: [String]
        /// The branch it was made from, when it began one of its own.
        public let from: String?
    }

    private static func line(_ result: Result) -> String? {
        let text = result.out.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.ok && !text.isEmpty ? text : nil
    }

    public static func head(_ dir: String) -> String? { line(read(["rev-parse", "--verify", "--quiet", "HEAD"], in: dir, timeout: 30)) }

    /// Looks at the whole repository a folder is in. nil when it is in none.
    public static func commitPlace(_ dir: String) -> CommitPlace? {
        guard !RemotePath.isRemote(dir), let root = topLevel(dir), let folder = gitDirectory(dir) else { return nil }
        let begun = head(root) != nil, branch = currentBranch(root)
        let underway = [("MERGE_HEAD", "merge"), ("rebase-merge", "rebase"), ("rebase-apply", "rebase"), ("CHERRY_PICK_HEAD", "cherry-pick"), ("REVERT_HEAD", "revert")]
            .first { FileManager.default.fileExists(atPath: folder + "/" + $0.0) }?.1
        let titles = begun ? read(["log", "-20", "--format=%s"], in: root, timeout: 30).out.split(separator: "\n").map(String.init) : []
        return CommitPlace(root: root, branch: branch, files: changedListing(dir: root, base: begun ? "HEAD" : nil).files, first: !begun,
                           underway: underway, remote: pushRemote(root, branch: branch), titles: titles)
    }

    /// The remote git itself would push a branch to, else "origin" or the only one there is.
    public static func pushRemote(_ dir: String, branch: String?) -> String? {
        let remotes = read(["remote"], in: dir, timeout: 30).out.split(separator: "\n").map(String.init).filter { !$0.hasPrefix("-") }
        guard !remotes.isEmpty else { return nil }
        func set(_ key: String) -> String? { line(read(["config", "--get", key], in: dir, timeout: 30)).flatMap { remotes.contains($0) ? $0 : nil } }
        return branch.flatMap { set("branch.\($0).pushRemote") } ?? set("remote.pushDefault") ?? branch.flatMap { set("branch.\($0).remote") }
            ?? (remotes.contains("origin") ? "origin" : remotes.count == 1 ? remotes[0] : nil)
    }

    /// Commits the files as they are now, and nothing else: what is staged of others stays staged.
    /// A new branch is made first. When git refuses, everything is as it was, and `problem` says why.
    /// Hooks run, as in a terminal.
    public static func commit(_ files: [ChangedFile], in root: String, title: String, details: String = "", newBranch: String? = nil) -> (commit: Commit?, problem: String) {
        guard !files.isEmpty else { return (nil, "No file is ticked.") }
        let before = currentBranch(root), start = head(root)
        if let newBranch {
            // It is an argument to git: "-D" would be an option.
            guard !newBranch.hasPrefix("-"), run(["check-ref-format", "--branch", newBranch], in: root).ok else { return (nil, "“\(newBranch)” isn't a valid branch name.") }
            guard !branches(root).contains(newBranch) else { return (nil, "There is a branch “\(newBranch)” already.") }
            let made = run(["switch", "-q", "-c", newBranch], in: root)
            guard made.ok else { return (nil, made.message) }
        }
        let new = files.filter { $0.status == .untracked }.map(\.path)
        func refused(_ result: Result) -> (Commit?, String) {
            if !new.isEmpty { forget(new, in: root) }
            if let newBranch {
                if let before { run(["switch", "-q", before], in: root) } else if let start { run(["switch", "-q", "--detach", start], in: root) }
                run(["branch", "-q", "-D", newBranch], in: root)
            }
            return (nil, result.message.isEmpty ? "git didn't say why." : result.message)
        }
        // Only a file that git knows of can be named.
        if !new.isEmpty {
            let added = run(["--literal-pathspecs", "add", "--intent-to-add", "--"] + new, in: root)
            guard added.ok else { return refused(added) }
        }
        let message = ["-m", title] + (details.isEmpty ? [] : ["-m", details])
        let made = run(["--literal-pathspecs", "commit", "-q", "--only"] + message + ["--"] + files.map(\.path), in: root, timeout: 900)
        guard made.ok, let id = head(root), id != start else { return refused(made) }
        return (Commit(id: id, branch: newBranch ?? before, files: files.map(\.path), from: newBranch == nil ? nil : before), "")
    }

    /// New to git again; the files themselves stay.
    private static func forget(_ paths: [String], in root: String) {
        run(["--literal-pathspecs", "rm", "-q", "--cached", "--force", "--ignore-unmatch", "--"] + paths, in: root)
    }

    /// Takes a commit back: its files count as changed again, and none of them is touched.
    /// Says why it can't: something came after it, or others have it already.
    public static func undo(_ commit: Commit, in root: String) -> String? {
        guard head(root) == commit.id else { return "Something was committed after it." }
        let remote = read(["for-each-ref", "--contains", commit.id, "--format=%(refname:short)", "refs/remotes"], in: root, timeout: 30)
        guard remote.ok, line(remote) == nil else { return "It was pushed already." }
        if line(read(["rev-parse", "--verify", "--quiet", commit.id + "^"], in: root, timeout: 30)) != nil {
            let back = run(["reset", "-q", "--soft", commit.id + "^"], in: root)
            guard back.ok else { return back.message }
            run(["--literal-pathspecs", "reset", "-q", "--"] + commit.files, in: root)
        } else {
            let back = run(["update-ref", "-d", "HEAD", commit.id], in: root)
            guard back.ok else { return back.message }
            forget(commit.files, in: root)
        }
        if let from = commit.from, let branch = commit.branch, run(["switch", "-q", from], in: root).ok {
            run(["branch", "-q", "-D", branch], in: root)
        }
        return nil
    }

    /// Pushes the branch a commit is on, through the user's shell for its keys and passwords. A new
    /// one follows its namesake on the remote from then on.
    public static func push(_ commit: Commit, to remote: String, in root: String) -> Result {
        guard let branch = commit.branch else { return Result(status: 1, out: "", err: "No branch is checked out.") }
        let follows = read(["rev-parse", "--verify", "--quiet", "--symbolic-full-name", "refs/heads/\(branch)@{upstream}"], in: root, timeout: 30).ok
        return login(follows ? "git push" : "git push -u -- \(quote(remote)) \(quote(branch))", in: root, timeout: 300)
    }

    /// GitHub's page for a pull request of a pushed branch; nil for a remote elsewhere.
    public static func pullRequestPage(_ commit: Commit, remote: String, in root: String) -> URL? {
        guard let branch = commit.branch, let base = commit.from, let url = line(read(["remote", "get-url", "--", remote], in: root, timeout: 30)) else { return nil }
        return compareURL(remote: url, base: base, branch: branch)
    }

    /// Which changed files are a session's own: those its steps edited, and those that changed while
    /// it was at work, as a lockfile does under an install. With another agent in the same folder the
    /// time says nothing.
    public static func own(_ files: [ChangedFile], edited: Set<String>, spans: [ClosedRange<Date>], alone: Bool, changedAt: (String) -> Date?) -> Set<String> {
        Set(files.map(\.path).filter { path in
            edited.contains(path) || alone && changedAt(path).map { at in spans.contains { $0.contains(at) } } == true
        })
    }

    /// When a file was last changed. For one that is gone its folder knows.
    public static func changedAt(_ path: String, in root: String) -> Date? {
        let full = (root as NSString).appendingPathComponent(path)
        func date(_ path: String) -> Date? { (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date }
        return date(full) ?? date((full as NSString).deletingLastPathComponent)
    }
}
