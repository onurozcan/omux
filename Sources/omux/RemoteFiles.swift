import AppKit
import OmuxCore
import SwiftUI

/// Files of a project on another machine. A folder is listed there when it is opened; a file
/// looked at is copied here first, into the caches, and shown from the copy by the same
/// preview and editor as a local file. Saving it writes it there first, and then the copy.
enum RemoteFiles {
    struct Entry: Identifiable, Hashable {
        let path: String
        let isDirectory: Bool
        /// Set for the last line of a long folder, which says how many aren't listed.
        var note: String?
        var id: String { path }
        var name: String { (path as NSString).lastPathComponent }
    }

    /// Bigger files than this aren't copied over to be looked at.
    static let maxBytes = 5_000_000

    private static let lock = NSLock()
    /// Where each local copy came from, and how the original was when it was copied.
    nonisolated(unsafe) private static var origins: [String: (host: String, path: String, stamp: String)] = [:]

    /// `path` with its "." and ".." worked out, as the shell there would: ".." at "/" stays at
    /// "/". Nil when a path in the home folder, or a relative one, climbs above where it starts,
    /// since that file can't be named from here without knowing the folder.
    static func normalized(_ path: String) -> String? {
        let home = path == "~" || path.hasPrefix("~/")
        let absolute = path.hasPrefix("/")
        var parts: [Substring] = []
        for part in path.dropFirst(home ? 1 : 0).split(separator: "/") {
            switch part {
            case ".": continue
            case "..":
                guard parts.popLast() != nil || absolute else { return nil }
            default: parts.append(part)
            }
        }
        if home && parts.isEmpty { return "~" }
        return (home ? "~/" : absolute ? "/" : "") + parts.joined(separator: "/")
    }

    /// Where the copy of `path` is kept here; nil for anything that would land outside the host's folder.
    static func localURL(host: String, path: String) -> URL? {
        let safe = String(host.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" ? $0 : "_" })
        let root = RemoteHost.mirrorRoot.standardizedFileURL
        let files = root.appendingPathComponent(safe, isDirectory: true).appendingPathComponent("files", isDirectory: true).standardizedFileURL
        guard let path = normalized(path) else { return nil }
        let local = files.appendingPathComponent(path.hasPrefix("/") ? String(path.dropFirst()) : path).standardizedFileURL
        guard files.path.hasPrefix(root.path + "/"), local.path.hasPrefix(files.path + "/") else { return nil }
        return local
    }

    static func origin(of local: URL) -> (host: String, path: String, stamp: String)? {
        lock.lock(); defer { lock.unlock() }
        return origins[local.standardizedFileURL.path]
    }

    static func remember(_ local: URL, host: String, path: String, stamp: String) {
        lock.lock(); origins[local.standardizedFileURL.path] = (host, path, stamp); lock.unlock()
    }

    /// Script lines that set `$F` to the file there, with `~` meaning that machine's home.
    private static func named(_ path: String) -> String {
        "D=" + Git.quote(path) + "\n" + RemotePath.resolve + "\nF=\"$D\"\n"
    }

    /// The folder's real path there and what is in it: folders first, hidden names and the
    /// usual heaps left out, as in the local tree.
    static func list(host: String, folder: String) async -> Result<(path: String, entries: [Entry]), MachineProblem> {
        let answer = await RemoteMachines.run(RemotePath.entering(folder) + listing, on: host)
        if answer.status == 127 { return .failure(MachineProblem(text: "No folder \(folder) on \(host).")) }
        guard answer.status == 0 else { return .failure(MachineProblem(text: RemoteMachines.explain(answer.error, host: host))) }
        guard let found = listed(answer.output) else { return .failure(MachineProblem(text: "\(host) said nothing.")) }
        return .success(found)
    }

    /// The first 600, then how many more after a slash, which no name begins with.
    static let listing = #"pwd; ls -1p 2>/dev/null | awk 'NR <= 600; END { if (NR > 600) print "/" (NR - 600) }'"#

    static func listed(_ output: String) -> (path: String, entries: [Entry])? {
        var lines = output.split(whereSeparator: \.isNewline).map(String.init)
        guard !lines.isEmpty else { return nil }
        let here = lines.removeFirst()
        let more = lines.last.flatMap { $0.hasPrefix("/") ? Int($0.dropFirst()) : nil }
        if more != nil { lines.removeLast() }
        let entries = lines.compactMap { line -> Entry? in
            let isDirectory = line.hasSuffix("/")
            let name = isDirectory ? String(line.dropLast()) : line
            guard !name.isEmpty, !FileNode.skipped.contains(name) else { return nil }
            return Entry(path: here == "/" ? "/" + name : here + "/" + name, isDirectory: isDirectory)
        }
        let sorted = entries.sorted { a, b in
            a.isDirectory != b.isDirectory ? a.isDirectory : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        return (here, sorted + (more.map { [Entry(path: here + "/", isDirectory: false, note: "\($0.formatted()) more not shown")] } ?? []))
    }

    /// Size and time of the file there, as one word that changes when the file does.
    static func stamp(host: String, path: String) async -> String? {
        let script = named(path) + #"stat -c '%s-%Y' -- "$F" 2>/dev/null || stat -f '%z-%m' -- "$F" 2>/dev/null"#
        let answer = await RemoteMachines.run(script, on: host)
        let stamp = answer.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return answer.status == 0 && !stamp.isEmpty ? stamp : nil
    }

    /// Brings a copy up to date when the file there has changed since. False when it has, and
    /// can't be copied.
    @discardableResult
    static func update(_ local: URL) async -> Bool {
        guard let origin = origin(of: local), let now = await stamp(host: origin.host, path: origin.path), now != origin.stamp else { return true }
        if case .failure = await fetch(host: origin.host, path: origin.path) { return false }
        return true
    }

    /// Copies the file here to be looked at. `path` is its full path there.
    static func fetch(host: String, path: String) async -> Result<URL, MachineProblem> {
        // The copy here and the file read there are the same path, with no ".." left to climb out.
        guard let clean = normalized(path), let local = localURL(host: host, path: clean) else {
            return .failure(MachineProblem(text: "\(path) climbs out of the folder it starts in: not fetched from \(host)."))
        }
        let path = clean
        let script = named(path) + #"""
        [ -f "$F" ] || exit 5
        [ "$(wc -c < "$F")" -le \#(maxBytes) ] || exit 4
        (stat -c '%s-%Y' -- "$F" 2>/dev/null || stat -f '%z-%m' -- "$F") >&2
        cat -- "$F"
        """#
        // Bounded as RemoteMachines.run bounds a transfer.
        let answer = await Task.detached { RemotePath.run(script, on: host, timeout: 20, deadline: 60) }.value
        switch answer.status {
        case 0: break
        case 4: return .failure(MachineProblem(text: "\((path as NSString).lastPathComponent) is over \(maxBytes / 1_000_000) MB: too large to look at from here."))
        case 5: return .failure(MachineProblem(text: "No file \(path) on \(host)."))
        default: return .failure(MachineProblem(text: RemoteMachines.explain(answer.error, host: host)))
        }
        do {
            try FileManager.default.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Unchanged, the copy is left alone: an editor open on it isn't disturbed.
            if (try? Data(contentsOf: local)) != answer.output { try answer.output.write(to: local, options: .atomic) }
        } catch { return .failure(MachineProblem(text: "Couldn't keep a copy of the file: \(error.localizedDescription)")) }
        remember(local, host: host, path: path, stamp: answer.error.split(whereSeparator: \.isNewline).last.map(String.init) ?? "")
        return .success(local)
    }

    /// Writes `contents` to where the copy came from, in place so the file keeps its permissions,
    /// and then to the copy. When that fails a notice says why, and the copy stays as it was.
    @MainActor
    static func send(_ contents: String, to local: URL) async -> Bool {
        guard let origin = origin(of: local) else { return false }
        let script = named(origin.path) + #"cat > "$F" && (stat -c '%s-%Y' -- "$F" 2>/dev/null || stat -f '%z-%m' -- "$F")"#
        let outgoing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: outgoing) }
        let problem: String
        do {
            try Data(contents.utf8).write(to: outgoing)
            let answer = await RemoteMachines.run(script, on: origin.host, timeout: 20, input: outgoing)
            if answer.status == 0 {
                try? Data(contents.utf8).write(to: local)
                remember(local, host: origin.host, path: origin.path, stamp: answer.output.trimmingCharacters(in: .whitespacesAndNewlines))
                return true
            }
            problem = RemoteMachines.explain(answer.error, host: origin.host)
        } catch { problem = error.localizedDescription }
        Notices.shared.post("Couldn't save \(local.lastPathComponent) on \(origin.host)",
                            detail: "Your changes are kept, so you can save them again. " + problem, isError: true)
        return false
    }
}

/// The folders opened and what each holds, for the tree.
@MainActor
final class RemoteTree: ObservableObject {
    let host: String
    @Published private(set) var root: String?
    @Published private(set) var children: [String: [RemoteFiles.Entry]] = [:]
    @Published private(set) var expanded: Set<String> = []
    @Published private(set) var problem: String?
    @Published private(set) var loading = false

    init(host: String) { self.host = host }

    func open(_ folder: String) {
        loading = true
        Task {
            switch await RemoteFiles.list(host: host, folder: folder) {
            case .success(let listing):
                root = listing.path; children = [listing.path: listing.entries]; expanded = [listing.path]; problem = nil
            case .failure(let failure):
                problem = failure.text
            }
            loading = false
        }
    }

    func toggle(_ folder: String) {
        if expanded.contains(folder) { expanded.remove(folder); return }
        expanded.insert(folder)
        if children[folder] == nil { load(folder) }
    }

    private func load(_ folder: String) {
        Task {
            if case .success(let listing) = await RemoteFiles.list(host: host, folder: folder) { children[folder] = listing.entries }
        }
    }

    /// Lists again what is open: a file made or removed there shows.
    func refresh() {
        for folder in expanded { load(folder) }
    }

    /// The tree as rows, each with how deep it sits.
    var rows: [(entry: RemoteFiles.Entry, depth: Int)] {
        guard let root else { return [] }
        var out: [(RemoteFiles.Entry, Int)] = []
        func walk(_ folder: String, _ depth: Int) {
            for entry in children[folder] ?? [] {
                out.append((entry, depth))
                if entry.isDirectory, expanded.contains(entry.path) { walk(entry.path, depth + 1) }
            }
        }
        walk(root, 0)
        return out
    }
}

/// The Files tab for a project on another machine.
struct RemoteFilePanel: View {
    @EnvironmentObject var store: Store
    let host: String
    let folder: String
    let theme: Theme
    @StateObject private var tree: RemoteTree
    @State private var selected: String?
    @State private var preview: URL?
    @State private var problem: String?
    @State private var fetching = false
    /// The file picked last: one that takes longer to come must not take its place.
    @State private var wanted: String?
    @AppStorage(Prefs.filesBrowserCollapsed) private var folded = false

    init(host: String, folder: String, theme: Theme) {
        self.host = host; self.folder = folder; self.theme = theme
        _tree = StateObject(wrappedValue: RemoteTree(host: host))
    }

    var body: some View {
        FilesSplit(open: preview != nil || fetching || problem != nil, folded: folded) {
            VStack(spacing: 0) {
                FolderHeader(name: tree.root.map { ($0 as NSString).lastPathComponent } ?? folder, path: "\(tree.root ?? folder) on \(host)",
                             folded: preview != nil ? $folded : nil) {
                    if tree.loading { ProgressView().controlSize(.mini) }
                    Text(host).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).layoutPriority(-1)
                    Button { tree.refresh() } label: { Image(systemName: "arrow.clockwise") }
                        .named("List the folders again")
                }
                if let problem = tree.problem, tree.root == nil {
                    EmptyState(icon: "exclamationmark.triangle", title: "Couldn't list the folder", detail: problem)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(tree.rows, id: \.entry.id) { row in
                                if let note = row.entry.note {
                                    FolderNote(note: FileNode.Note(text: note), depth: row.depth)
                                } else {
                                    FileRow(name: row.entry.name, isDirectory: row.entry.isDirectory, open: tree.expanded.contains(row.entry.path),
                                            depth: row.depth, selected: selected == row.entry.path) {
                                        selected = row.entry.path
                                        if row.entry.isDirectory { withAnimation(FolderFiles.motion) { tree.toggle(row.entry.path) } } else { show(row.entry.path) }
                                    }
                                    .contextMenu {
                                        Button("Copy Path") {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(row.entry.path, forType: .string)
                                        }
                                    }
                                    .transition(.opacity)
                                }
                            }
                        }
                        .padding(.vertical, 6)
                    }
                }
            }
        } file: {
            Group {
                if let preview {
                    FilePreview(url: preview, theme: theme) { self.preview = nil; selected = nil }.id(preview)
                } else {
                    EmptyState(icon: problem != nil ? "exclamationmark.triangle" : nil,
                               title: problem != nil ? "Couldn't get the file" : "Getting the file from \(host)…", detail: problem) {
                        if fetching {
                            ProgressView().controlSize(.small).padding(.top, 4)
                        } else {
                            Button("Close") { problem = nil }.buttonStyle(PromptButtonStyle()).fixedSize().padding(.top, 4)
                        }
                    }
                }
            }
        }
        .background(theme.surface)
        .onAppear { tree.open(folder); showRequested() }
        .onChange(of: store.previewRequest) { _, _ in showRequested() }
        // The file may change there while it is open here, an agent editing it: keep the copy fresh.
        .task(id: preview) {
            guard let preview else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                await RemoteFiles.update(preview)
            }
        }
    }

    /// A path clicked in the transcript, on that machine.
    private func showRequested() {
        guard let path = store.previewRequest else { return }
        store.previewRequest = nil
        show(path)
    }

    private func show(_ path: String) {
        wanted = path
        fetching = true
        problem = nil
        Task {
            let answer = await RemoteFiles.fetch(host: host, path: path)
            guard wanted == path else { return }
            switch answer {
            case .success(let local): preview = local
            case .failure(let failure):
                // The file can't be had, but what was typed into it before can.
                let typed = RemoteFiles.localURL(host: host, path: path).flatMap { FileDocument.draft(of: $0) == nil ? nil : $0 }
                if typed != nil || preview == nil {
                    preview = typed
                    problem = typed == nil ? failure.text : nil
                } else {
                    // The file on show stays: it may be a link in it that leads nowhere.
                    Notices.shared.post("Couldn't get \((path as NSString).lastPathComponent)", detail: failure.text, isError: true)
                }
            }
            fetching = false
        }
    }
}
