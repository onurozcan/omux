import AppKit
import Combine
import SwiftUI

struct DiffNote: Identifiable, Hashable {
    let id = UUID()
    let path: String
    /// The diff row the note sits under, in `diff`.
    var lineIndex: Int
    var lineNumber: Int?
    var text: String
    /// The file's diff the note was last seen in, to find its line again once that changes.
    var diff: [DiffLine] = []

    /// Goes along with its line to the diff as it is now. A line that is gone leaves its note at
    /// the nearest one above it that isn't.
    mutating func follow(to lines: [DiffLine]) {
        // The rows a note can be at. Without any it stays: a file caught while it was being
        // written has none for a moment, only a row that says it can't be shown.
        let places = lines.filter { $0.kind != .hunk && $0.kind != .info }
        guard lines != diff, let first = places.first else { return }
        let origins = lines.origins(in: diff)
        func origin(_ line: DiffLine) -> Int { origins[line.index] ?? .max }
        let line = places.filter { origin($0) <= lineIndex }.max { origin($0) < origin($1) } ?? first
        lineIndex = line.index
        lineNumber = line.number
        diff = lines
    }
}

/// A row of the open diff. It keeps its id while the diff changes around it, so what is being
/// read or typed there stays in its place.
struct DiffRow: Identifiable {
    let id: Int
    let line: DiffLine

    static func rows(_ lines: [DiffLine], after old: [DiffRow]) -> [DiffRow] {
        var next = (old.map(\.id).max() ?? -1) + 1
        return zip(lines, lines.origins(in: old.map(\.line))).map { line, origin in
            if let origin { return DiffRow(id: old[origin].id, line: line) }
            defer { next += 1 }
            return DiffRow(id: next, line: line)
        }
    }
}

extension [DiffLine] {
    /// For each line the row it had in `old`, nil for a new one. A line that is found once in both
    /// is the same one, and so are those around it for as long as both read alike.
    func origins(in old: [DiffLine]) -> [Int?] {
        // Headers count as equal: their line numbers move with every line added above them.
        func text(_ line: DiffLine) -> String { line.kind == .hunk ? "@@\n" : line.text }
        func places(_ lines: [DiffLine]) -> [String: [Int]] { Dictionary(grouping: lines.indices) { text(lines[$0]) } }
        var origins = [Int?](repeating: nil, count: count), taken = Set<Int>()
        func match(_ from: Int, _ row: Int, _ step: Int) {
            var from = from, row = row
            while old.indices.contains(from), indices.contains(row), origins[row] == nil, !taken.contains(from),
                  text(old[from]) == text(self[row]) {
                origins[row] = from
                taken.insert(from)
                from += step
                row += step
            }
        }
        match(0, 0, 1)
        match(old.count - 1, count - 1, -1)
        let before = places(old), now = places(self)
        for row in indices {
            guard let from = before[text(self[row])], from.count == 1, now[text(self[row])]?.count == 1 else { continue }
            match(from[0], row, 1)
            match(from[0] - 1, row - 1, -1)
        }
        return origins
    }
}

/// Files marked as viewed, by path, with what their change looked like then: its kind, its
/// line counts and the blob id of its content. The mark goes when any of them moves.
enum ViewedMarks {
    static func signature(_ file: ChangedFile, blob: String?) -> String {
        "\(file.statusLetter) \(file.added.map(String.init) ?? "-") \(file.removed.map(String.init) ?? "-") \(blob ?? "")"
    }

    /// The marks still true for `files`. A file whose content wasn't read this time keeps its mark;
    /// so does every file when the listing failed, and a file left out of a truncated one.
    static func kept(_ marks: [String: String], files: [ChangedFile], blobs: [String: String]?,
                     ok: Bool = true, truncated: Bool = false) -> [String: String] {
        guard ok else { return marks }
        let listed = Dictionary(files.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        return marks.filter { path, mark in
            guard let file = listed[path] else { return truncated }
            let blob = blobs?[path]
            if blob == nil, file.status != .deleted { return true }
            return mark == signature(file, blob: blob)
        }
    }

    /// "2/5 viewed", or nil while nothing is marked.
    static func label(viewed: Int, of total: Int) -> String? {
        viewed > 0 ? "\(viewed)/\(total) viewed" : nil
    }
}

/// The selected session's changes, kept fresh while its folder changes.
@MainActor
final class Changes: ObservableObject {
    static let shared = Changes()

    @Published private(set) var tabID: UUID?
    @Published private(set) var files: [ChangedFile] = []
    @Published private(set) var isRepo = false
    /// Something in it isn't committed. A worktree's files are also those its branch has committed.
    @Published private(set) var uncommitted = false
    /// Whether the folder has been looked at. Until then nothing says it is no repository.
    @Published private(set) var looked = true
    /// What the files are compared with, for display: the base branch or HEAD.
    @Published private(set) var baseName = "HEAD"
    /// Review notes per session, until they're sent.
    @Published var notes: [UUID: [DiffNote]] = [:]
    @Published var reviewFindings: [UUID: [String: String]] = [:]
    /// Files marked as viewed per session, by path, with `ViewedMarks.signature` at the time.
    /// Kept across relaunches, and only for files still listed.
    @Published private(set) var viewed: [UUID: [String: String]] = Changes.loadViewed()
    private static let viewedKey = "changesViewed"
    /// Files of this session marked a moment ago, shown checked while their content is read.
    @Published private var pendingViewed: Set<String> = []

    /// Told after every look at the folder, also one that found the same files: an edit can
    /// change a diff and leave its counts.
    let refreshed = PassthroughSubject<Void, Never>()

    private(set) var dir: String?
    private var worktree: Worktree?
    private var base: String?
    private var watcher: FolderWatcher?
    /// Commits and resets touch only HEAD and the index, which can be outside `dir`.
    private var gitWatcher: FolderWatcher?
    private var remotePoll: Timer?
    private var refreshing = false
    private var again = false
    /// What was last listed in the folders shown a moment ago. Going back to one shows that at
    /// once, and the look that follows corrects it: the panel was taken down and built again on
    /// every change of session, and said "Not a Git repository" in between.
    private struct Listing { let base: String?, baseName: String, files: [ChangedFile] }
    private var known: [String: Listing] = [:]
    private static let maxKnown = 12
    private var key: String? { dir.map { [$0, worktree?.branch ?? "", worktree?.base ?? ""].joined(separator: "\n") } }

    /// Follows the selected session. Folders outside a repo aren't watched, so a session
    /// in the home folder costs nothing.
    func track(tabID: UUID?, dir: String?, worktree: Worktree?) {
        guard tabID != self.tabID || dir != self.dir || worktree != self.worktree else { return }
        self.tabID = tabID
        if !pendingViewed.isEmpty { pendingViewed = [] }
        // Another session in the same folder has the same changes; only its marks are its own.
        if dir != nil, dir == self.dir, worktree == self.worktree {
            if let tabID, viewed[tabID] != nil { refresh() }
            return
        }
        if let key, isRepo {
            if known.count >= Self.maxKnown { known.removeAll() }
            known[key] = Listing(base: base, baseName: baseName, files: files)
        }
        self.dir = dir
        self.worktree = worktree
        remotePoll?.invalidate(); remotePoll = nil
        watcher = nil
        gitWatcher = nil
        let last = key.flatMap { known[$0] }
        base = last?.base
        baseName = last?.baseName ?? worktree?.base ?? "HEAD"
        files = last?.files ?? []
        if uncommitted { uncommitted = false }
        isRepo = last != nil
        looked = dir == nil || last != nil
        if let dir { detectRepo(dir) }
    }

    private func detectRepo(_ dir: String) {
        Task.detached { [weak self] in
            let inRepo = Git.mayBeInRepository(dir) && Git.topLevel(dir) != nil
            let gitDir = inRepo ? Git.gitDirectory(dir) : nil
            await MainActor.run { [weak self] in
                guard let self, self.dir == dir else { return }
                if !self.looked { self.looked = true }
                guard inRepo else {
                    // Listed before, and no repository any more.
                    if self.isRepo, self.watcher == nil, self.remotePoll == nil { self.isRepo = false; self.files = []; self.key.map { self.known[$0] = nil } }
                    return
                }
                guard !self.isRepo || self.watcher == nil && self.remotePoll == nil else { return }
                if !self.isRepo { self.isRepo = true }
                // A folder on another machine tells nothing when it changes: look every few
                // seconds while its session is the one in view.
                if RemotePath.isRemote(dir) {
                    self.remotePoll?.invalidate()
                    self.remotePoll = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                        Task { @MainActor in if let self, self.dir == dir { self.refresh() } }
                    }
                    self.refresh()
                    return
                }
                self.watcher = FolderWatcher(path: dir) { [weak self] in self?.refresh() }
                if let gitDir, !gitDir.hasPrefix(dir + "/") {
                    self.gitWatcher = FolderWatcher(path: gitDir) { [weak self] in self?.refresh() }
                }
                self.refresh()
            }
        }
    }

    func refresh() {
        guard let dir else { return }
        guard isRepo else { detectRepo(dir); return }
        if refreshing { again = true; return }
        refreshing = true
        let worktree = self.worktree
        let tabID = self.tabID
        let marked = tabID.flatMap { viewed[$0] } ?? [:]
        Task.detached {
            let base = Git.diffBase(dir: dir, worktree: worktree)
            let listing = Git.changedListing(dir: dir, base: base)
            let files = listing.files
            let uncommitted = worktree == nil ? !files.isEmpty : Git.uncommittedFileCount(dir) > 0
            // Read only while something is marked, and only for the marked files.
            let blobs = marked.isEmpty ? nil
                : Git.blobIDs(dir: dir, paths: files.filter { marked[$0.path] != nil && $0.status != .deleted }.map(\.path))
            await MainActor.run {
                self.refreshing = false
                // Found to be no repository any more since this look began: then its list is over.
                if self.dir == dir, self.isRepo {
                    self.base = base
                    if self.files != files { self.files = files }
                    if self.uncommitted != uncommitted { self.uncommitted = uncommitted }
                    if let tabID, tabID == self.tabID, let marks = self.viewed[tabID] {
                        let kept = ViewedMarks.kept(marks, files: files, blobs: blobs, ok: listing.ok, truncated: listing.truncated)
                        if kept != marks { self.setViewed(kept, for: tabID) }
                    }
                    if worktree != nil, let tabID = self.tabID { DiffStatMonitor.shared.update(tabID, files.totals) }
                    self.refreshed.send()
                }
                if self.again || self.dir != dir {
                    self.again = false
                    self.refresh()
                }
            }
        }
    }

    func diff(for file: ChangedFile) async -> [DiffLine] {
        guard let dir else { return [] }
        let base = self.base
        return await Task.detached { Git.diff(dir: dir, base: base, file: file) }.value
    }

    func isViewed(_ file: ChangedFile) -> Bool {
        pendingViewed.contains(file.path) || tabID.flatMap { viewed[$0]?[file.path] } != nil
    }

    /// Marks the file as viewed, or takes the mark off. A second click while its content is
    /// still being read takes the mark back too.
    func toggleViewed(_ file: ChangedFile) {
        guard let tabID, let dir else { return }
        if isViewed(file) {
            pendingViewed.remove(file.path)
            var marks = viewed[tabID] ?? [:]
            marks[file.path] = nil
            setViewed(marks, for: tabID)
            return
        }
        pendingViewed.insert(file.path)
        Task.detached {
            let blob = file.status == .deleted ? nil : Git.blobIDs(dir: dir, paths: [file.path])?[file.path]
            await MainActor.run {
                guard self.tabID == tabID, self.dir == dir, self.pendingViewed.remove(file.path) != nil,
                      blob != nil || file.status == .deleted else { return }
                var marks = self.viewed[tabID] ?? [:]
                marks[file.path] = ViewedMarks.signature(file, blob: blob)
                self.setViewed(marks, for: tabID)
            }
        }
    }

    /// Drops a closed session's marks.
    func forgetViewed(tab id: UUID) {
        if viewed[id] != nil { setViewed([:], for: id) }
    }

    private func setViewed(_ marks: [String: String], for tabID: UUID) {
        viewed[tabID] = marks.isEmpty ? nil : marks
        let kept = viewed.reduce(into: [String: [String: String]]()) { $0[$1.key.uuidString] = $1.value }
        if kept.isEmpty { UserDefaults.standard.removeObject(forKey: Self.viewedKey) } else { UserDefaults.standard.set(kept, forKey: Self.viewedKey) }
    }

    private static func loadViewed() -> [UUID: [String: String]] {
        (UserDefaults.standard.dictionary(forKey: viewedKey) as? [String: [String: String]] ?? [:])
            .reduce(into: [UUID: [String: String]]()) { if let id = UUID(uuidString: $1.key) { $0[id] = $1.value } }
    }

    /// Leaves a note at a row of the file's open diff, in place of `old` when that one was edited.
    func setNote(_ text: String, at row: Int, of rows: [DiffRow], path: String, replacing old: UUID? = nil) {
        guard let tabID, let line = rows.first(where: { $0.id == row })?.line else { return }
        var list = notes[tabID] ?? []
        list.removeAll { $0.id == old }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            list.append(DiffNote(path: path, lineIndex: line.index, lineNumber: line.number, text: trimmed, diff: rows.map(\.line)))
        }
        notes[tabID] = list
    }

    /// The file's diff is `diff` now: its notes go along with their lines.
    func moveNotes(path: String, to diff: [DiffLine]) {
        guard let tabID, var list = notes[tabID] else { return }
        for index in list.indices where list[index].path == path { list[index].follow(to: diff) }
        if list != notes[tabID] { notes[tabID] = list }
    }

    func removeNote(_ note: DiffNote) {
        guard let tabID else { return }
        notes[tabID]?.removeAll { $0.id == note.id }
    }

    /// Sessions whose notes are on their way, waiting for the agent to come up.
    @Published private(set) var sendingNotes: Set<UUID> = []

    /// Hands the notes' message to the session and says whether it was typed. A session whose
    /// agent has quit sits at its shell prompt, and a shell runs what is typed into it:
    /// `$(…)` in a note or a file name would run, and Return runs every line. So the agent is
    /// started first, as the message box does, and the message waits for its prompt. A custom
    /// command doesn't report its state; what runs in it takes the message, as it does from
    /// the message box.
    var deliver: @MainActor (_ text: String, _ tabID: UUID, _ done: @escaping @MainActor (Bool) -> Void) -> Void = { text, tabID, done in
        let store = Store.shared
        if store.tab(tabID).map(store.provider(of:)) == .custom {
            done(store.sendText(text, to: tabID, submit: true))
        } else {
            store.deliver(text, to: tabID, done: done)
        }
    }

    /// Types every note into the session as one message and submits it.
    func sendNotes() {
        guard let tabID, let list = notes[tabID], !list.isEmpty, !sendingNotes.contains(tabID) else { return }
        let body = list.map { note in
            // The name comes from the repository and can hold newlines, which Return would run.
            "- \(CheckLog.plain(note.path))\(note.lineNumber.map { ":\($0)" } ?? ""): \(note.text)"
        }.joined(separator: "\n")
        let sent = Set(list.map(\.id))
        sendingNotes.insert(tabID)
        deliver("Review notes on your changes:\n" + body, tabID) { [weak self] delivered in
            guard let self else { return }
            self.sendingNotes.remove(tabID)
            // Kept when the agent didn't take them, so they can be sent once it does.
            guard delivered else {
                Store.showError("Couldn't send the notes", "The agent didn't come up to take them. They're kept here: send them again once it's at its prompt.")
                return
            }
            // Notes left while the agent was starting weren't in the message: they stay.
            self.notes[tabID]?.removeAll { sent.contains($0.id) }
        }
    }
}

/// Lines changed in each worktree session, for the sidebar. The selected session updates
/// with its Changes panel, the others about once a minute and on coming back to omux.
@MainActor
final class DiffStatMonitor: ObservableObject {
    static let shared = DiffStatMonitor()

    @Published private(set) var stats: [UUID: DiffStat] = [:]

    private let queue = DispatchQueue(label: "omux.diffstats", qos: .utility)
    private var polling = false
    private var timer: Timer?

    private init() {
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            Task { @MainActor in DiffStatMonitor.shared.poll() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in DiffStatMonitor.shared.poll() }
        }
        DispatchQueue.main.async { self.poll() }
    }

    func update(_ id: UUID, _ stat: DiffStat) {
        if stats[id] != stat { stats[id] = stat }
    }

    func poll() {
        guard !polling else { return }
        let store = Store.shared
        let sessions = store.allTabs.compactMap { entry -> (id: UUID, dir: String, worktree: Worktree)? in
            guard let worktree = entry.tab.worktree, let dir = store.directory(of: entry.tab),
                  FileManager.default.fileExists(atPath: dir) else { return nil }
            return (entry.tab.id, dir, worktree)
        }
        polling = true
        queue.async {
            var found: [UUID: DiffStat] = [:]
            for session in sessions {
                let base = Git.diffBase(dir: session.dir, worktree: session.worktree)
                found[session.id] = Git.changedFiles(dir: session.dir, base: base).totals
            }
            DispatchQueue.main.async {
                self.polling = false
                if found != self.stats { self.stats = found }
            }
        }
    }
}

// MARK: - Panel

struct ChangesPanel: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var changes = Changes.shared
    @ObservedObject private var reviews = SessionReviews.shared
    let theme: Theme
    @AppStorage(Prefs.previewWrapLines) private var wrapLines = true
    @State private var selected: String?
    @FocusState private var listFocused: Bool
    @State private var rows: [DiffRow] = []
    @State private var request = UUID()
    /// The row a note is being typed at, by its id, and the note it takes the place of.
    @State private var editing: (row: Int, note: UUID?)?
    @State private var draft = ""

    private var file: ChangedFile? { changes.files.first { $0.path == selected } }
    private var notes: [DiffNote] { store.selectedTabID.flatMap { changes.notes[$0] } ?? [] }
    private var worktree: Worktree? { store.selectedTab?.worktree }

    var body: some View {
        Group {
            if store.selectedTabID == nil {
                placeholder("No session", "Start a session in this project to see its changes.")
            } else if !changes.looked {
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !changes.isRepo {
                placeholder("Not a Git repository", "Changes show up for sessions inside a Git repository.")
            } else if changes.files.isEmpty {
                VStack(spacing: 0) {
                    placeholder("No changes", "Nothing differs from \(changes.baseName) yet.")
                    footer
                }
            } else {
                VStack(spacing: 0) {
                    // As in Files: the list on top, what is picked in it below.
                    VSplitView {
                        VStack(spacing: 0) {
                            listHeader
                            fileList
                        }
                        .frame(minHeight: 130, idealHeight: 220)
                        diffArea
                            .frame(minHeight: 160)
                            .layoutPriority(1)
                    }
                    if let id = changes.tabID { ReviewResults(tabID: id) }
                    footer
                }
            }
        }
        .background(theme.surface)
        .onAppear { changes.refresh(); pickFile() }
        .onChange(of: changes.files) { _, _ in pickFile() }
        .onReceive(changes.refreshed) { pickFile(); reload() }
        .onChange(of: selected) { _, _ in editing = nil; rows = []; reload() }
        .onChange(of: changes.tabID) { _, _ in selected = nil; editing = nil; rows = []; pickFile(); reload() }
        .onChange(of: reviews.showing) { _, finding in
            reviews.showing = nil
            guard let file = finding?.file, changes.files.contains(where: { $0.path == file }) else { return }
            selected = file
        }
        // Folders outside a repo aren't watched, but a session can run git init in one.
        .task(id: changes.isRepo) {
            while !changes.isRepo, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                changes.refresh()
            }
        }
    }

    private func placeholder(_ title: String, _ detail: String) -> some View {
        EmptyState(icon: "plusminus", title: title, detail: detail)
    }

    /// Something is typed for a note. What would take its line away waits until it is done.
    private var typing: Bool { editing != nil && !draft.isEmpty }

    private func pickFile() {
        guard !typing else { return }
        if selected == nil || !changes.files.contains(where: { $0.path == selected }) {
            selected = changes.files.first?.path
        }
    }

    /// Reads the open file's diff again; where it differs it changes in place.
    private func reload() {
        let token = UUID()
        request = token
        let tab = changes.tabID
        guard let file else { return }
        Task {
            let result = await changes.diff(for: file)
            guard request == token, file.path == selected, changes.tabID == tab else { return }
            if rows.map(\.line) != result {
                let next = DiffRow.rows(result, after: rows)
                if let editing, !next.contains(where: { $0.id == editing.row }) {
                    guard !typing else { return }
                    self.editing = nil
                }
                rows = next
            }
            changes.moveNotes(path: file.path, to: result)
        }
    }

    // MARK: Diff

    private var diffArea: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if let file {
                    Text(file.name).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                    Text(file.folder).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    Spacer()
                    Stat(added: file.added, removed: file.removed)
                    if let url = url(file) {
                        Button { NSWorkspace.shared.open(url) } label: { Image(systemName: "arrow.up.forward.square") }
                            .named("Open with default app")
                    }
                } else {
                    Spacer()
                }
            }
            .panelHeader()

            ScrollView(wrapLines ? .vertical : [.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in
                        lineView(row)
                        ForEach(notes(at: row).filter { $0.id != editing?.note }) { noteBubble($0, row: row) }
                        if let id = store.selectedTabID, let selected, let number = row.line.newNumber,
                           let finding = changes.reviewFindings[id]?["\(selected):\(number)"] {
                            Label(finding, systemImage: "sparkles").font(.callout).textSelection(.enabled)
                                .frame(minWidth: 270, alignment: .leading)
                                .padding(8).background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                        }
                        if let editing, editing.row == row.id { editor(row.id, replacing: editing.note) }
                    }
                }
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let target = store.promptTarget, changes.tabID == target,
               let path = file?.path, !rows.isEmpty {
                AddContextButton(target: target, title: "Add diff to prompt", context: .diff(path: path, patch: Self.patch(rows.map(\.line))))
            }
        }
    }

    nonisolated static func patch(_ lines: [DiffLine]) -> String {
        lines.map { line in
            switch line.kind {
            case .added: return "+" + line.text
            case .removed: return "-" + line.text
            case .context: return " " + line.text
            case .hunk, .info: return line.text
            }
        }.joined(separator: "\n")
    }

    private var wholeFileNew: Bool { file?.status == .added || file?.status == .untracked }

    private func lineView(_ row: DiffRow) -> some View {
        DiffLineRow(line: row.line, new: wholeFileNew, wraps: wrapLines)
            .contentShape(Rectangle())
            .onTapGesture {
                guard row.line.kind != .hunk, row.line.kind != .info else { return }
                edit(notes(at: row).first, at: row)
            }
            .help("Click to leave a note for this session")
    }

    private func noteBubble(_ note: DiffNote, row: DiffRow) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "text.bubble").foregroundStyle(Palette.needs)
            Text(note.text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button { changes.removeNote(note) } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .named("Remove note")
        }
        .font(.system(size: 12))
        .padding(8)
        .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
        .padding(.leading, 54)
        .padding(.trailing, 10)
        .padding(.vertical, 3)
        .onTapGesture { edit(note, at: row) }
    }

    private func notes(at row: DiffRow) -> [DiffNote] {
        notes.filter { $0.path == selected && $0.lineIndex == row.line.index }
    }

    private func edit(_ note: DiffNote?, at row: DiffRow) {
        draft = note?.text ?? ""
        editing = (row.id, note?.id)
    }

    /// Given the row's id and not its line, which can move: a field that is typed in keeps the
    /// action it began with.
    private func editor(_ row: Int, replacing note: UUID?) -> some View {
        NoteEditor(draft: $draft) {
            if let selected { changes.setNote(draft, at: row, of: rows, path: selected, replacing: note) }
            stopEditing()
        } cancel: {
            stopEditing()
        }
        .padding(.leading, 54)
        .padding(.trailing, 10)
        .padding(.vertical, 4)
    }

    private func stopEditing() {
        editing = nil
        pickFile()
        reload()
    }

    // MARK: Files

    private var listHeader: some View {
        HStack(spacing: 8) {
            Text("\(changes.files.count) changed file\(changes.files.count == 1 ? "" : "s")")
                .font(.system(size: 11, weight: .semibold))
            Text("vs \(changes.baseName)").font(.caption2).foregroundStyle(.secondary)
            if let viewed = ViewedMarks.label(viewed: changes.files.filter(changes.isViewed).count, of: changes.files.count) {
                Text(viewed).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer()
            Button { changes.refresh() } label: { Image(systemName: "arrow.clockwise") }
                .named("Refresh")
            if let dir = changes.dir, !RemotePath.isRemote(dir) {
                Button { NSWorkspace.shared.open(URL(fileURLWithPath: dir)) } label: { Image(systemName: "arrow.up.forward.square") }
                    .named("Open folder in Finder")
            }
        }
        .panelHeader()
    }

    private var fileList: some View {
        ScrollViewReader { proxy in
        List {
            ForEach(changes.files) { file in
                let viewed = changes.isViewed(file)
                let toggle = viewed ? "Unmark as viewed" : "Mark as viewed"
                SoftRow(selected: selected == file.path) { selected = file.path; listFocused = true } content: {
                HStack(spacing: 6) {
                    Button { changes.toggleViewed(file) } label: {
                        // The whole box takes the click, not only the glyph's outline.
                        Image(systemName: viewed ? "checkmark.square.fill" : "square")
                            .font(.system(size: 11))
                            .frame(width: 14, height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .named(toggle)
                    Text(file.statusLetter)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(file.statusColor)
                        .frame(width: 12)
                    Text(file.name).lineLimit(1).foregroundStyle(viewed ? .secondary : .primary)
                        .rowName(selected: selected == file.path) { selected = file.path; listFocused = true }
                    Text(file.folder)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                    Spacer(minLength: 4)
                    if notes.contains(where: { $0.path == file.path }) {
                        Image(systemName: "text.bubble").foregroundStyle(Palette.needs).font(.caption)
                    }
                    Stat(added: file.added, removed: file.removed)
                    ChangeBar(added: file.added ?? 0, removed: file.removed ?? 0)
                }
                }
                .id(file.path)
                .contextMenu {
                    if let url = url(file) {
                        Button("Open") { NSWorkspace.shared.open(url) }
                        Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(theme.surface)
        // The arrow keys walk the files, as they did with the system's selection.
        .focusable()
        .focusEffectDisabled()
        .focused($listFocused)
        .onKeyPress(.upArrow) { step(-1, proxy) }
        .onKeyPress(.downArrow) { step(1, proxy) }
        }
    }

    private func step(_ by: Int, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        let paths = changes.files.map(\.path)
        guard !paths.isEmpty else { return .ignored }
        let at = selected.flatMap { paths.firstIndex(of: $0) } ?? (by > 0 ? -1 : paths.count)
        let next = paths[min(max(at + by, 0), paths.count - 1)]
        selected = next
        proxy.scrollTo(next)
        return .handled
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if !notes.isEmpty {
                Image(systemName: "text.bubble").foregroundStyle(Palette.needs)
                Text("\(notes.count) note\(notes.count == 1 ? "" : "s")")
                if let id = store.selectedTabID, changes.sendingNotes.contains(id) {
                    ProgressView().controlSize(.small)
                    Text("Sending…").foregroundStyle(.secondary)
                } else {
                    Button("Send to \(store.receiver(store.selectedTabID))") { changes.sendNotes() }
                        .help("Types the notes into the session and sends them, starting its agent first if it isn't running")
                }
            } else if !changes.files.isEmpty {
                if let tab = store.selectedTab, SessionReviews.available(tab, in: store) {
                    let review = reviews.reviews[tab.id]
                    let other = ReviewReport.reviewer(for: store.provider(of: tab))
                    Button(review == nil || review?.state == .running ? "Review with \(other.label)" : "Review again") { reviews.start(tab, in: store) }
                        .buttonStyle(PromptButtonStyle())
                        .disabled(review?.state == .running)
                        .help("\(other.label) reads these changes and lists what it would fix. It can't change anything.")
                } else {
                    Text("Click a line to leave a note").foregroundStyle(.secondary)
                }
            }
            Spacer()
            if changes.uncommitted, notes.isEmpty, let id = store.selectedTabID, CommitDesk.offers(id, in: store) {
                Button("Commit…") { CommitDesk.shared.open(id, in: store) }.buttonStyle(PromptButtonStyle())
            }
            if let id = store.selectedTabID, let activity = store.gitActivity[id] {
                ProgressView().controlSize(.small)
                Text(activity).foregroundStyle(.secondary)
            } else if let worktree, let id = store.selectedTabID {
                Menu {
                    Button("Merge into \(worktree.base)") { store.mergeWorktree(id) }
                } label: {
                    Text("Create PR")
                } primaryAction: {
                    store.createPullRequest(id)
                }
                .menuStyle(.borderedButton)
                .fixedSize()
                .help("Push \(worktree.branch) and open a pull request into \(worktree.base)")
            }
        }
        .font(.system(size: 12))
        .controlSize(.small)
        .padding(.horizontal, 10)
        .frame(height: 40)
        .background(theme.surface)
        .overlay(alignment: .top) { Hairline() }
    }

    /// The file on this Mac. A folder on another machine has nothing here to open or reveal.
    private func url(_ file: ChangedFile) -> URL? {
        guard let dir = changes.dir, !RemotePath.isRemote(dir) else { return nil }
        return URL(fileURLWithPath: dir).appendingPathComponent(file.path)
    }
}

/// One line of a diff, with its number and its sign.
struct DiffLineRow: View {
    let line: DiffLine
    /// The whole file is new.
    let new: Bool
    let wraps: Bool

    var body: some View {
        let (sign, signColor, background): (String, Color, Color) = {
            switch line.kind {
            // A file that is new from top to bottom needs no tint on every line: the gutter says it.
            case .added: return ("+", Palette.done, new ? .clear : Palette.done.opacity(0.09))
            case .removed: return ("−", Palette.error, Palette.error.opacity(0.09))
            case .hunk: return ("", .secondary, Color.primary.opacity(0.045))
            case .info, .context: return ("", .secondary, .clear)
            }
        }()
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(line.number.map(String.init) ?? "")
                .foregroundStyle(.tertiary)
                .frame(width: 36, alignment: .trailing)
                .padding(.trailing, 6)
            Text(sign)
                .foregroundStyle(signColor)
                .frame(width: 12, alignment: .leading)
            Text(line.text.isEmpty ? " " : line.text)
                .foregroundStyle(line.kind == .hunk || line.kind == .info ? .secondary : .primary)
                .fixedSize(horizontal: !wraps, vertical: true)
            Spacer(minLength: 8)
        }
        .font(.system(size: 11, design: .monospaced))
        .padding(.vertical, 1)
        .background(background)
        .overlay(alignment: .leading) {
            if line.kind == .added || line.kind == .removed { Rectangle().fill(signColor.opacity(0.8)).frame(width: 2) }
        }
    }
}

/// The note field under a diff line: Return adds, Escape cancels.
private struct NoteEditor: View {
    @Binding var draft: String
    let save: () -> Void
    let cancel: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            TextField("Review note", text: $draft)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(save)
                .onExitCommand(perform: cancel)
            Button("Add", action: save)
            Button("Cancel", action: cancel)
        }
        .controlSize(.small)
        .takesKeyboard($focused)
    }
}

/// "+12 −3" in green and red.
/// Five small squares split between added and removed, so a file's balance shows at a glance.
struct ChangeBar: View {
    let added: Int
    let removed: Int

    var body: some View {
        let total = added + removed
        // Whichever side has anything gets at least one square.
        let green = added == 0 ? 0 : removed == 0 ? 5 : min(4, max(1, Int((Double(added) / Double(total) * 5).rounded())))
        let red = removed == 0 ? 0 : 5 - green
        HStack(spacing: 1.5) {
            ForEach(0..<5, id: \.self) { index in
                RoundedRectangle(cornerRadius: 1)
                    .fill(index < green ? Palette.done : index < green + red ? Palette.error : Color.primary.opacity(0.12))
                    .frame(width: 4, height: 7)
            }
        }
        .help("\(added) added, \(removed) removed")
    }
}

struct Stat: View {
    let added: Int?
    let removed: Int?

    var body: some View {
        HStack(spacing: 4) {
            if let added, added > 0 { Text("+\(added)").foregroundStyle(Palette.done) }
            if let removed, removed > 0 { Text("−\(removed)").foregroundStyle(Palette.error) }
            if added == nil { Text("binary").foregroundStyle(.secondary) }
        }
        .font(.system(size: 10, design: .monospaced))
    }
}

extension ChangedFile {
    var statusLetter: String {
        switch status {
        case .modified: return "M"
        case .added: return "A"
        case .deleted: return "D"
        case .untracked: return "U"
        }
    }

    var statusColor: Color {
        switch status {
        case .modified: return Palette.needs
        case .added, .untracked: return Palette.done
        case .deleted: return Palette.error
        }
    }
}
