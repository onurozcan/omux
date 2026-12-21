import Foundation

/// Thin, synchronous wrappers around the git CLI. Call them off the main thread.
public enum Git {
    public struct Result {
        public let status: Int32
        public let out: String
        public let err: String
        public var ok: Bool { status == 0 }
        /// The most useful text to show when the command failed.
        public var message: String {
            let text = err.isEmpty ? out : err
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Runs git directly. `GIT_OPTIONAL_LOCKS=0` keeps status checks from fighting
    /// with whatever git the session itself is running. `timeout` is for what polls in the
    /// background; what the user started (a commit with hooks, a merge) gets all the time it needs.
    ///
    /// The repository's hooks and filters run, as they do in a terminal: this is for what the
    /// user asked for. What omux looks at by itself goes through `read`.
    @discardableResult
    public static func run(_ args: [String], in dir: String, timeout: TimeInterval? = nil) -> Result {
        let args = guards + args
        // A folder on another machine: the same command, run there, over the connection the
        // session already holds.
        if let remote = RemotePath.parse(dir) {
            let script = RemotePath.entering(remote.path) + "GIT_OPTIONAL_LOCKS=0 GIT_TERMINAL_PROMPT=0 exec git " + args.map(quote).joined(separator: " ")
            let answer = RemotePath.run(script, on: remote.host, deadline: timeout)
            return Result(status: answer.status, out: answer.text, err: answer.error)
        }
        return exec("/usr/bin/git", args, in: dir, env: ["GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0", "PATH": loginPath], timeout: timeout)
    }

    /// Settings a repository could use to start a command at any git call: a file monitor, a
    /// bare repository hidden among a clone's files, a signature check in the log.
    static let guards = ["-c", "core.fsmonitor=false", "-c", "safe.bareRepository=explicit", "-c", "log.showSignature=false"]
    /// The same, for a git written into a script that runs on another machine.
    public static let shellGuards = guards.joined(separator: " ")

    /// Runs a git command that only looks, in a folder that may not be trusted: opening one
    /// must not run what its own .git/config, attributes or hooks name. `contents` is for
    /// commands that compare files with the working tree, which would pass them through the
    /// repository's filters. A partial clone's missing objects aren't fetched, since the
    /// repository also says how to fetch them.
    public static func read(_ args: [String], in dir: String, timeout: TimeInterval? = nil, contents: Bool = false) -> Result {
        let args = guards + ["-c", "core.hooksPath=/dev/null"] + args
        if let remote = RemotePath.parse(dir) {
            let script = RemotePath.entering(remote.path) + (contents ? remoteFilterGuard : "")
                + "GIT_NO_LAZY_FETCH=1 GIT_OPTIONAL_LOCKS=0 GIT_TERMINAL_PROMPT=0 exec git " + args.map(quote).joined(separator: " ")
            let answer = RemotePath.run(script, on: remote.host, deadline: timeout)
            return Result(status: answer.status, out: answer.text, err: answer.error)
        }
        var env = ["GIT_NO_LAZY_FETCH": "1", "GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0", "PATH": loginPath]
        if contents {
            let listed = exec("/usr/bin/git", ["config", "--show-scope", "-z", "--get-regexp", filterKeys], in: dir, env: env, timeout: timeout)
            // 1 is "none set". Anything else leaves the filters unknown, so nothing is read.
            guard listed.ok || listed.status == 1 else { return listed }
            let overrides = filterOverrides(listed.out)
            if !overrides.isEmpty {
                env["GIT_CONFIG_COUNT"] = String(overrides.count)
                for (index, item) in overrides.enumerated() {
                    env["GIT_CONFIG_KEY_\(index)"] = item.key
                    env["GIT_CONFIG_VALUE_\(index)"] = item.value
                }
            }
        }
        return exec("/usr/bin/git", args, in: dir, env: env, timeout: timeout)
    }

    private static let filterKeys = #"^(filter\..*\.(clean|process|required)|lfs\.extension\..*)$"#
    /// What `git lfs install --local` writes: these stay, or every LFS file would look changed.
    private static let lfsFilters: Set<String> = ["git-lfs clean -- %f", "git-lfs filter-process"]

    /// The settings that undo a repository's own filters: each goes back to what the user's
    /// configuration says, or to nothing. Takes `git config --show-scope -z` output, in which
    /// every setting is its scope, then its key and value on separate lines.
    static func filterOverrides(_ listing: String) -> [(key: String, value: String)] {
        var trusted: [String: String] = [:], local: [String: String] = [:]
        let parts = listing.split(separator: "\0", omittingEmptySubsequences: false)
        for i in stride(from: 0, to: parts.count - 1, by: 2) {
            let setting = parts[i + 1].split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            let value = setting.count > 1 ? setting[1] : "true"
            if ["local", "worktree"].contains(parts[i]) { local[setting[0]] = value } else { trusted[setting[0]] = value }
        }
        return local.filter { !lfsFilters.contains($0.value) }.map { ($0.key, trusted[$0.key] ?? "") }.sorted { $0.0 < $1.0 }
    }

    /// `filterOverrides` for another machine, in sh.
    static let remoteFilterGuard = #"""
    n=0
    while IFS= read -r k; do
      [ -n "$k" ] || continue
      case "$(git config --get "$k")" in "git-lfs clean -- %f"|"git-lfs filter-process") continue ;; esac
      v=$(git config --global --includes --get "$k" || git config --system --includes --get "$k")
      export "GIT_CONFIG_KEY_$n=$k" "GIT_CONFIG_VALUE_$n=$v"
      n=$((n + 1))
    done <<OMUX_KEYS
    $(git config --show-scope --name-only --get-regexp '\#(filterKeys)' | awk -F '\t' '$1 == "local" || $1 == "worktree" { sub(/^[^\t]*\t/, ""); print }' | sort -u)
    OMUX_KEYS
    export GIT_CONFIG_COUNT=$n

    """#

    /// What every diff omux reads is given: no diff program or text converter of the
    /// repository's, and no look inside submodules, whose own filters would run.
    public static let plainDiff = ["--no-ext-diff", "--no-textconv", "--ignore-submodules=dirty"]

    /// The login shell's PATH, looked up once. Opened from Finder, omux only has
    /// /usr/bin:/bin, where hooks, signing and LFS filters can't find npx, gpg or git-lfs.
    public static let loginPath: String = {
        // A lookup that timed out may have stopped partway through a line; don't trust it.
        let r = login(#"printf '\n%s' "$PATH""#, in: NSHomeDirectory(), timeout: lookupLimit)
        let path = r.ok ? r.out.components(separatedBy: "\n").last ?? "" : ""
        return path.contains("/") ? path : "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    }()

    /// Runs a command through the user's login shell, so PATH and credential helpers
    /// match their terminal (needed for push and anything that may call gh).
    @discardableResult
    public static func login(_ command: String, in dir: String, timeout: TimeInterval? = nil) -> Result {
        // Pushing and pull requests from another machine aren't done from here.
        if RemotePath.isRemote(dir) { return Result(status: -1, out: "", err: "Not available for a project on another machine") }
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        return exec(shell, ["-lc", command], in: dir, env: ["GIT_TERMINAL_PROMPT": "0"], timeout: timeout)
    }

    /// For looking up where things are through the login shell: as long as ShellPath waits for it.
    private static let lookupLimit: TimeInterval = 8

    /// For what the Changes panel and the sidebar read in the background: a stuck git leaves
    /// the numbers stale for a while instead of stopping their refreshes for good.
    private static let readLimit: TimeInterval = 30

    private static func exec(_ path: String, _ args: [String], in dir: String, env extra: [String: String], timeout: TimeInterval?) -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        process.currentDirectoryURL = URL(fileURLWithPath: dir)
        var env = ProcessInfo.processInfo.environment
        extra.forEach { env[$0.key] = $0.value }
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        let output = ChildProcess.run(process, timeout: timeout)
        return Result(status: output.status,
                      out: String(decoding: output.out, as: UTF8.self),
                      err: String(decoding: output.err, as: UTF8.self))
    }

    public static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// Where the login shell finds gh, looked up once so polling doesn't start a shell
    /// each time. nil when gh isn't installed.
    public static let ghPath: String? = {
        let r = login("command -v gh", in: NSHomeDirectory(), timeout: lookupLimit)
        let path = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        return r.ok && path.hasPrefix("/") ? path : nil
    }()

    /// Runs the GitHub CLI, or returns nil when it isn't installed.
    public static func gh(_ args: [String], in dir: String, timeout: TimeInterval? = nil) -> Result? {
        guard let ghPath else { return nil }
        return exec(ghPath, args, in: dir, env: ["GH_PROMPT_DISABLED": "1", "GIT_TERMINAL_PROMPT": "0"], timeout: timeout)
    }

    // MARK: Repository facts

    public static func topLevel(_ dir: String) -> String? {
        let r = read(["rev-parse", "--show-toplevel"], in: dir)
        return r.ok ? r.out.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }

    /// The folder with this checkout's HEAD and index. A linked worktree's is under the
    /// main repository's .git, and a subfolder's is above it, so neither is inside `dir`.
    public static func gitDirectory(_ dir: String) -> String? {
        let r = read(["rev-parse", "--absolute-git-dir"], in: dir)
        return r.ok ? r.out.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }

    public static func currentBranch(_ dir: String) -> String? {
        let r = read(["symbolic-ref", "--quiet", "--short", "HEAD"], in: dir)
        return r.ok ? r.out.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }

    public static func branches(_ dir: String) -> [String] {
        read(["for-each-ref", "--format=%(refname:short)", "refs/heads"], in: dir).out
            .split(separator: "\n").map(String.init)
    }

    public static func hasUncommittedChanges(_ dir: String) -> Bool {
        uncommittedFileCount(dir) > 0
    }

    /// Changed and new files, a new folder counting once. New files are listed even when
    /// the user's status.showUntrackedFiles=no hides them from `git status`.
    public static func uncommittedFileCount(_ dir: String) -> Int {
        read(["status", "--porcelain", "--untracked-files=normal"], in: dir, contents: true).out.split(separator: "\n").count
    }

    /// Commits on `branch` that aren't in `commit`, or nil when git doesn't have that commit.
    /// `commit` comes from GitHub, so only an object id is taken.
    public static func commitCount(after commit: String, on branch: String, in repo: String) -> Int? {
        guard commit.range(of: #"^[0-9a-f]{40,64}\z"#, options: .regularExpression) != nil else { return nil }
        return Int(run(["rev-list", "--count", "\(commit)..refs/heads/\(branch)"], in: repo).out
            .trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// A branch name from free text: "Fix the login bug" → "fix-the-login-bug".
    public static func slug(_ text: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_/."))
        let words = text.lowercased().components(separatedBy: allowed.inverted).filter { !$0.isEmpty }
        // Git rejects "..", "//" and components starting with ".": keep only the first of such a run.
        let joined = words.joined(separator: "-").replacingOccurrences(of: #"([./])[./]+"#, with: "$1", options: .regularExpression)
        return String(joined.prefix(48)).trimmingCharacters(in: CharacterSet(charactersIn: "-./"))
    }

    // MARK: Worktrees

    /// Where a branch's worktree lives: next to the repo, in `<repo>.worktrees/<branch>`.
    public static func worktreePath(repo: String, branch: String) -> String {
        let url = URL(fileURLWithPath: repo)
        return url.deletingLastPathComponent()
            .appendingPathComponent(url.lastPathComponent + ".worktrees")
            .appendingPathComponent(branch.replacingOccurrences(of: "/", with: "-")).path
    }

    /// Creates the worktree, reusing the branch when it already exists.
    public static func addWorktree(repo: String, branch: String, base: String) -> Result {
        // git builds `git branch <branch> <base>` from these, so "-D" would delete the base.
        guard !branch.hasPrefix("-"), run(["check-ref-format", "--branch", branch], in: repo).ok else {
            return Result(status: 1, out: "", err: "“\(branch)” isn't a valid branch name.")
        }
        let path = worktreePath(repo: repo, branch: branch)
        // "a/b" and "a-b" share a folder; git would create the branch before refusing it.
        if let items = try? FileManager.default.contentsOfDirectory(atPath: path), !items.isEmpty {
            return Result(status: 1, out: "", err: "\(path) is already in use. Pick another branch name.")
        }
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        if branches(repo).contains(branch) {
            return run(["worktree", "add", path, branch], in: repo)
        }
        return run(["worktree", "add", "-b", branch, path, base], in: repo)
    }

    public static func removeWorktree(_ worktree: Worktree, path: String) -> Result {
        let removed = run(["worktree", "remove", "--force", path], in: worktree.repo)
        guard removed.ok else { return removed }
        return run(["branch", "-D", worktree.branch], in: worktree.repo)
    }

    public static func commitAll(in dir: String, message: String) -> Result {
        let added = run(["add", "-A"], in: dir)
        guard added.ok else { return added }
        return run(["commit", "-m", message], in: dir)
    }

    /// Merges the worktree's branch into its base in the main checkout.
    public static func merge(_ worktree: Worktree) -> Result {
        guard let current = currentBranch(worktree.repo) else {
            return Result(status: 1, out: "", err: "Couldn't read the branch checked out in \(worktree.repo).")
        }
        guard current == worktree.base else {
            return Result(status: 1, out: "", err: "\(worktree.repo) has “\(current)” checked out. Check out “\(worktree.base)” there first.")
        }
        return run(["merge", "--no-edit", worktree.branch], in: worktree.repo)
    }

    /// Pushes the branch and returns the page for opening a pull request, when the
    /// remote is on GitHub.
    public static func pushForPullRequest(_ worktree: Worktree, path: String) -> (Result, URL?) {
        let pushed = login("git push -u origin \(quote(worktree.branch))", in: path)
        guard pushed.ok else { return (pushed, nil) }
        let remote = run(["remote", "get-url", "origin"], in: path).out.trimmingCharacters(in: .whitespacesAndNewlines)
        return (pushed, compareURL(remote: remote, base: worktree.base, branch: worktree.branch))
    }

    public static func compareURL(remote: String, base: String, branch: String) -> URL? {
        var slug = remote
        for prefix in ["git@github.com:", "ssh://git@github.com/", "https://github.com/", "http://github.com/"] where slug.hasPrefix(prefix) {
            slug = String(slug.dropFirst(prefix.count))
        }
        guard slug != remote else { return nil }
        if slug.hasSuffix(".git") { slug = String(slug.dropLast(4)) }
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "?#"))
        let b = base.addingPercentEncoding(withAllowedCharacters: allowed) ?? base
        let h = branch.addingPercentEncoding(withAllowedCharacters: allowed) ?? branch
        return URL(string: "https://github.com/\(slug)/compare/\(b)...\(h)?expand=1")
    }

    // MARK: Diffs

    /// What a session's changes are measured against: the merge base with the worktree's
    /// base branch, or HEAD for an ordinary checkout. nil when there is no commit yet.
    public static func diffBase(dir: String, worktree: Worktree?) -> String? {
        if let worktree {
            let r = read(["merge-base", "HEAD", worktree.base], in: dir, timeout: readLimit)
            if r.ok { return r.out.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        return read(["rev-parse", "--verify", "--quiet", "HEAD"], in: dir, timeout: readLimit).ok ? "HEAD" : nil
    }

    /// Changed and untracked files, compared with `base` (working tree included).
    public static func changedFiles(dir: String, base: String?) -> [ChangedFile] {
        changedListing(dir: dir, base: base).files
    }

    /// The untracked files listed at most; the rest are left out.
    private static let untrackedLimit = 300

    /// `changedFiles`, and how far to trust the list: `ok` is false when a read failed (timed
    /// out, the machine unreachable), `truncated` when untracked files were left out.
    public static func changedListing(dir: String, base: String?) -> (files: [ChangedFile], ok: Bool, truncated: Bool) {
        var files: [ChangedFile] = []
        var ok = true
        // Before the first commit, staged files are measured against the empty tree.
        if let base = base ?? emptyTree(dir) {
            // --relative: paths from `dir`, as ls-files and the diff below take them.
            let numstatRun = read(["diff", "--numstat", "-z", "--no-renames", "--relative"] + plainDiff + [base], in: dir, timeout: readLimit, contents: true)
            let statusRun = read(["diff", "--name-status", "-z", "--no-renames", "--relative"] + plainDiff + [base], in: dir, timeout: readLimit, contents: true)
            ok = numstatRun.ok && statusRun.ok
            let numstat = numstatRun.out, status = statusRun.out
            var kinds: [String: ChangedFile.Status] = [:]
            let parts = status.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            var i = 0
            while i + 1 < parts.count {
                kinds[parts[i + 1]] = parts[i].hasPrefix("A") ? .added : parts[i].hasPrefix("D") ? .deleted : .modified
                i += 2
            }
            for record in numstat.split(separator: "\0") {
                let fields = record.split(separator: "\t", maxSplits: 2).map(String.init)
                guard fields.count == 3 else { continue }
                files.append(ChangedFile(path: fields[2], added: Int(fields[0]), removed: Int(fields[1]),
                                         status: kinds[fields[2]] ?? .modified))
            }
        } else {
            ok = false
        }
        if let remote = RemotePath.parse(dir) {
            // Counted there, in one go: a look at each file from here would be a connection each.
            let script = RemotePath.entering(remote.path) + #"""
            git \#(shellGuards) ls-files --others --exclude-standard 2>/dev/null | head -\#(untrackedLimit + 1) | while IFS= read -r f; do
              n=$(wc -l < "$f" 2>/dev/null | tr -d ' '); printf '%s\t%s\n' "$n" "$f"
            done
            """#
            let answer = RemotePath.run(script, on: remote.host, deadline: readLimit)
            let rows = answer.text.split(whereSeparator: \.isNewline)
            for line in rows.prefix(untrackedLimit) {
                let fields = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                guard fields.count == 2, !fields[1].isEmpty else { continue }
                let lines = Int(fields[0])
                files.append(ChangedFile(path: fields[1], added: lines, removed: lines == nil ? nil : 0, status: .untracked))
            }
            return (files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending },
                    ok && answer.status == 0, rows.count > untrackedLimit)
        }
        let untrackedRun = read(["ls-files", "--others", "--exclude-standard", "-z"], in: dir, timeout: readLimit)
        let untracked = untrackedRun.out.split(separator: "\0").map(String.init)
        for path in untracked.prefix(untrackedLimit) {
            let full = (dir as NSString).appendingPathComponent(path)
            let lines = textLines(atPath: full)?.count
            files.append(ChangedFile(path: path, added: lines, removed: lines == nil ? nil : 0, status: .untracked))
        }
        return (files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending },
                ok && untrackedRun.ok, untracked.count > untrackedLimit)
    }

    /// The blob id of each file's current content in `dir`, in one git call while all of them
    /// hash. "" for a path git can't hash (a folder, a submodule, a file removed meanwhile);
    /// nil when git didn't run (timed out, the machine unreachable).
    public static func blobIDs(dir: String, paths: [String]) -> [String: String]? {
        guard !paths.isEmpty else { return [:] }
        let r = read(["hash-object", "--no-filters", "--"] + paths, in: dir, timeout: readLimit)
        let ids = r.out.split(whereSeparator: \.isNewline).map(String.init)
        var all = Dictionary(zip(paths, ids), uniquingKeysWith: { first, _ in first })
        if r.ok, ids.count == paths.count { return all }
        // git hashes the paths in order and stops with 128 at the first it can't: that one
        // gets "", and the ones after it go again.
        guard r.status == 128, ids.count < paths.count,
              let rest = blobIDs(dir: dir, paths: Array(paths[(ids.count + 1)...])) else { return nil }
        all[paths[ids.count]] = ""
        return all.merging(rest) { first, _ in first }
    }

    private static func emptyTree(_ dir: String) -> String? {
        let r = read(["hash-object", "-t", "tree", "/dev/null"], in: dir, timeout: readLimit)
        return r.ok ? r.out.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }

    /// The lines of a small text file in `dir`, which may be on another machine; nil for
    /// binaries and big files.
    public static func fileLines(dir: String, path: String) -> [String]? {
        guard let remote = RemotePath.parse(dir) else { return textLines(atPath: (dir as NSString).appendingPathComponent(path)) }
        let script = RemotePath.entering(remote.path) + "F=" + quote(path) + #"; [ "$(wc -c < "$F" 2>/dev/null || echo 9999999)" -lt 1000000 ] && cat -- "$F""#
        let answer = RemotePath.run(script, on: remote.host, deadline: readLimit)
        guard answer.status == 0, !answer.output.prefix(8000).contains(0), let text = String(data: answer.output, encoding: .utf8) else { return nil }
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    /// The lines of a small text file, or nil for binaries and big files.
    public static func textLines(atPath path: String) -> [String]? {
        // Sized through symlinks, since contents(atPath:) follows them.
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: (path as NSString).resolvingSymlinksInPath),
              (attrs[.size] as? Int ?? .max) < 1_000_000,
              let data = FileManager.default.contents(atPath: path),
              !data.prefix(8000).contains(0),
              let text = String(data: data, encoding: .utf8) else { return nil }
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    public static func diff(dir: String, base: String?, file: ChangedFile) -> [DiffLine] {
        if file.status == .untracked || base == nil {
            guard let lines = fileLines(dir: dir, path: file.path) else {
                return [DiffLine(index: 0, kind: .info, oldNumber: nil, newNumber: nil, text: "Binary or large file")]
            }
            return [DiffLine(index: 0, kind: .hunk, oldNumber: nil, newNumber: nil, text: "New file")] +
                lines.prefix(3000).enumerated().map { DiffLine(index: $0.offset + 1, kind: .added, oldNumber: nil, newNumber: $0.offset + 1, text: $0.element) }
        }
        // Literal, so a name like "a*" or ":x" isn't read as a pattern.
        let out = read(["--literal-pathspecs", "diff", "--no-color", "--no-renames"] + plainDiff + [base!, "--", file.path], in: dir, timeout: readLimit, contents: true).out
        return parseDiff(out)
    }

    public static func parseDiff(_ text: String) -> [DiffLine] {
        var lines: [DiffLine] = []
        var old = 0, new = 0, inHunk = false
        let header = try! NSRegularExpression(pattern: #"^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@(.*)$"#)
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false).prefix(6000) {
            let line = String(raw)
            if line.hasPrefix("@@"), let m = header.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
               let o = Range(m.range(at: 1), in: line), let n = Range(m.range(at: 2), in: line) {
                old = Int(line[o]) ?? 0
                new = Int(line[n]) ?? 0
                inHunk = true
                lines.append(DiffLine(index: lines.count, kind: .hunk, oldNumber: nil, newNumber: nil, text: line))
            } else if line.hasPrefix("diff ") {
                // A type change (symlink ↔ file) diffs as two files; skip the second's header.
                inHunk = false
            } else if line.hasPrefix("Binary files") {
                lines.append(DiffLine(index: lines.count, kind: .info, oldNumber: nil, newNumber: nil, text: "Binary file changed"))
            } else if !inHunk {
                continue
            } else if line.hasPrefix("+") {
                lines.append(DiffLine(index: lines.count, kind: .added, oldNumber: nil, newNumber: new, text: String(line.dropFirst())))
                new += 1
            } else if line.hasPrefix("-") {
                lines.append(DiffLine(index: lines.count, kind: .removed, oldNumber: old, newNumber: nil, text: String(line.dropFirst())))
                old += 1
            } else if line.hasPrefix(" ") {
                lines.append(DiffLine(index: lines.count, kind: .context, oldNumber: old, newNumber: new, text: String(line.dropFirst())))
                old += 1
                new += 1
            }
        }
        return lines
    }
}

public struct ChangedFile: Identifiable, Hashable {
    public enum Status { case modified, added, deleted, untracked }
    public let path: String
    /// nil for binary files.
    public let added: Int?
    public let removed: Int?
    public let status: Status
    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }
    public var folder: String { (path as NSString).deletingLastPathComponent }
}

extension Array where Element == ChangedFile {
    /// Lines added and removed; binary files count for neither.
    public var totals: DiffStat {
        DiffStat(added: reduce(0) { $0 + ($1.added ?? 0) }, removed: reduce(0) { $0 + ($1.removed ?? 0) })
    }
}

public struct DiffStat: Equatable {
    public let added: Int
    public let removed: Int
    public var isEmpty: Bool { added == 0 && removed == 0 }
}

public struct DiffLine: Identifiable, Hashable {
    public enum Kind { case hunk, context, added, removed, info }
    public let index: Int
    public let kind: Kind
    public let oldNumber: Int?
    public let newNumber: Int?
    public let text: String
    public var id: Int { index }
    /// The line number a review note refers to.
    public var number: Int? { newNumber ?? oldNumber }
}
