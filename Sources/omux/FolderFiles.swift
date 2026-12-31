import Combine
import SwiftUI

/// What the Files tab lists: a session's project folder, with the entries of every open folder
/// under it, and the file on show. Kept while omux runs, so coming back finds it as it was left.
@MainActor
final class FolderFiles: ObservableObject {
    struct Row: Identifiable, Equatable, Sendable {
        let url: URL
        let isDirectory: Bool
        let depth: Int
        /// Set for the line under a folder's entries that says what they don't.
        var note: FileNode.Note?
        var id: String { note == nil ? url.path : url.path + "/" }
        var name: String { url.lastPathComponent }
    }

    let root: URL
    @Published private(set) var rows: [Row] = []
    /// The folders shown open.
    @Published private(set) var open: Set<String> = []
    /// The row the highlight is on.
    @Published var cursor: String?
    @Published var shown: URL?
    /// The list has not come for a moment: said in its place, instead of nothing.
    @Published private(set) var waiting = false
    /// It has been read and holds nothing to list.
    var isEmpty: Bool { tree != nil && rows.allSatisfy { $0.note != nil } }
    /// The row the list was scrolled to. Not published: it changes as the list moves.
    var top = 0

    private static weak var followed: FolderFiles?

    static var motion: Animation? {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .snappy(duration: 0.2, extraBounce: 0)
    }

    private var tree: FileNode?
    private var watcher: FolderWatcher?
    private var byDate = false
    /// One read at a time; a change that comes meanwhile is read after it.
    private var busy = false
    private var stale = false
    /// The folders that were open when the last read began: one opened since has yet to be read.
    private var read: Set<String> = []

    init(root: URL) { self.root = root }

    // MARK: Kept folders

    private static var kept: [FolderFiles] = []
    static let most = 12

    static func at(_ root: URL) -> FolderFiles {
        if let index = kept.firstIndex(where: { $0.root.path == root.path }) {
            if index != kept.count - 1 { kept.append(kept.remove(at: index)) }
            return kept[kept.count - 1]
        }
        let folder = FolderFiles(root: root)
        kept.append(folder)
        if kept.count > most { kept.removeFirst() }
        return folder
    }

    // MARK: Reading

    /// Follows the folder while it is in view. Out of view nothing is watched or read, except the
    /// first listing, so the tree is there when Files is turned to.
    func follow(_ inView: Bool, byDate: Bool) {
        let sorted = self.byDate != byDate
        self.byDate = byDate
        guard inView else {
            watcher = nil
            if tree == nil { refresh() }
            return
        }
        // One list is in view at a time: the one left behind is no longer followed.
        if Self.followed !== self { Self.followed?.watcher = nil; Self.followed = self }
        if watcher == nil {
            let real = Self.real(root.path)
            watcher = FolderWatcher(path: root.path) { [weak self] (paths: [String], all: Bool) in
                guard let self, all || Self.listed(paths, root: [real, self.root.path], open: self.open, byDate: self.byDate) else { return }
                self.refresh()
            }
            refresh()
        } else if sorted {
            refresh()
        }
    }

    func toggle(_ id: String) { setOpen(id, !open.contains(id)) }

    func setOpen(_ id: String, _ on: Bool) {
        guard on != open.contains(id) else { return }
        withAnimation(Self.motion) {
            if on { open.insert(id) } else { open.remove(id) }
            flatten()
        }
        // A folder opened is read. One closed only stops being shown, and drops out of the next read.
        if on, !read.contains(id) { refresh() }
    }

    private func refresh() {
        guard !busy else { stale = true; return }
        busy = true
        stale = false
        read = open
        let root = root, open = open, byDate = byDate
        if tree == nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                if let self, self.tree == nil { self.waiting = true }
            }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let node = FileNode.read(root, expanded: open, byDate: byDate)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let first = self.tree == nil
                self.busy = false
                self.tree = node
                if self.waiting { self.waiting = false }
                withAnimation(first ? nil : Self.motion) { self.flatten() }
                if self.stale { self.refresh() }
            }
        }
    }

    /// The tree as rows. Published only when they differ: a folder is read again on every change
    /// in it, and an agent's edits mostly leave the names as they are.
    private func flatten() {
        var next: [Row] = []
        func walk(_ folder: FileNode, _ depth: Int) {
            for node in folder.children ?? [] {
                next.append(Row(url: node.url, isDirectory: node.isDirectory, depth: depth))
                if node.isDirectory, open.contains(node.id) { walk(node, depth + 1) }
            }
            if let note = folder.note { next.append(Row(url: folder.url, isDirectory: false, depth: depth, note: note)) }
        }
        if let tree { walk(tree, 0) }
        // A deleted file with typing that isn't saved stays in the list, the only way back to it.
        for path in FileDocument.unsaved where path.hasPrefix(root.path + "/") && !next.contains(where: { $0.id == path })
            && !FileManager.default.fileExists(atPath: path) {
            next.append(Row(url: URL(fileURLWithPath: path), isDirectory: false, depth: 0))
        }
        if next != rows { rows = next }
    }

    /// Whether the list can have this folder: no hidden one, nor one outside the project.
    func has(_ path: String) -> Bool {
        let inside = path.hasPrefix(root.path + "/") ? path.dropFirst(root.path.count).split(separator: "/") : []
        return !inside.isEmpty && !inside.contains { $0.hasPrefix(".") || FileNode.skipped.contains(String($0)) }
    }

    nonisolated static func real(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Whether a change in one of `paths` can show in the list: it is in the folder itself or in
    /// one that is open. A build writing by the thousand into a folder that isn't costs nothing.
    nonisolated static func listed(_ paths: [String], root roots: [String], open: Set<String>, byDate: Bool) -> Bool {
        func relative(_ path: String) -> String? {
            let path = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
            for root in roots {
                if path == root { return "" }
                if path.hasPrefix(root == "/" ? root : root + "/") { return String(path.dropFirst(root == "/" ? 1 : root.count + 1)) }
            }
            return nil
        }
        let shown = Set(open.compactMap(relative)).union([""])
        return paths.contains { path in
            // Spelled some other way: read, rather than miss a change.
            guard let changed = relative(path) else { return true }
            if shown.contains(changed) { return true }
            // Sorted by date, a folder moves in its parent's list when something in it changes.
            return byDate && shown.contains((changed as NSString).deletingLastPathComponent)
        }
    }
}

// MARK: - Views shared by Files here and on another machine

/// One row of a folder: a chevron for a folder, a glyph for its kind, and the name, in the
/// sidebar's own type and highlight.
struct FileRow: View {
    let name: String
    let isDirectory: Bool
    let open: Bool
    let depth: Int
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    static let height: CGFloat = 28
    static let indent: CGFloat = 14

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .bold))
                .rotationEffect(.degrees(open ? 90 : 0))
                .foregroundStyle(.tertiary)
                .opacity(isDirectory ? 1 : 0)
                .frame(width: 12)
            Image(systemName: isDirectory ? "folder" : Self.icon(name))
                .font(.system(size: 12))
                .foregroundStyle(isDirectory ? .secondary : .tertiary)
                .frame(width: 20)
                .padding(.trailing, 4)
            Text(name)
                .font(.system(size: 13))
                .foregroundStyle(selected ? WorkspaceStyle.ink : WorkspaceStyle.text)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.leading, 12 + CGFloat(depth) * Self.indent)
        .padding(.trailing, 14)
        .frame(height: Self.height)
        .overlay(alignment: .leading) { Self.lines(depth) }
        .background(RowHighlight(selected: selected, hovering: hovering))
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .onHover { hovering = $0 }
        .help(name)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(isDirectory ? (open ? "Folder, open" : "Folder, closed") : "")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, action)
    }

    /// A line down from each open folder, as the sidebar draws under its stacks.
    static func lines(_ depth: Int) -> some View {
        ForEach(0..<depth, id: \.self) { level in
            Rectangle().fill(.primary.opacity(0.09)).frame(width: 1)
                .padding(.leading, 17.5 + CGFloat(level) * indent)
        }
    }

    /// By the name alone: asking the system for a file's icon reads the disk for every row drawn.
    static func icon(_ name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "swift": return "swift"
        case "png", "jpg", "jpeg", "heic", "gif", "webp", "svg", "tiff", "bmp", "ico", "icns": return "photo"
        case "mp4", "mov", "m4v", "webm": return "film"
        case "mp3", "m4a", "wav", "aac", "aiff", "flac": return "waveform"
        case "md", "markdown", "mdc", "txt", "rtf", "log", "pdf", "doc", "docx": return "doc.text"
        case "json", "yaml", "yml", "toml", "plist", "xml", "lock": return "curlybraces"
        case "sh", "zsh", "bash", "command": return "terminal"
        case "zip", "gz", "tgz", "tar", "dmg", "xip": return "doc.zipper"
        case "js", "ts", "jsx", "tsx", "mjs", "py", "rb", "go", "rs", "c", "h", "m", "mm", "cpp", "java", "kt", "php", "html", "css", "scss", "vue", "svelte", "sql":
            return "chevron.left.forwardslash.chevron.right"
        default: return "doc"
        }
    }
}

/// The line under a folder's entries that says what they don't, beside their names.
struct FolderNote: View {
    let note: FileNode.Note
    let depth: Int

    var body: some View {
        Text(note.text)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.leading, 48 + CGFloat(depth) * FileRow.indent)
            .padding(.trailing, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: FileRow.height)
            .overlay(alignment: .leading) { FileRow.lines(depth) }
            .help(note.reason ?? note.text)
    }
}

/// A folder's list with the file picked in it below. The list stays where it is when a file
/// opens, so the row clicked is still under the pointer; the file slides in under it.
struct FilesSplit<Listing: View, File: View>: View {
    /// A file is on show.
    let open: Bool
    /// Only the list's header is left, for a file that needs the room.
    let folded: Bool
    @ViewBuilder let listing: () -> Listing
    @ViewBuilder let file: () -> File
    @AppStorage("filesListShare") private var share = 0.38
    @State private var dragged: CGFloat?
    @State private var resizing = false

    static var header: CGFloat { 30 }

    /// The list's height: all of it with nothing open, else its share, leaving both sides usable.
    static func height(of total: CGFloat, share: Double, open: Bool, folded: Bool) -> CGFloat {
        guard open else { return total }
        if folded { return min(header, total) }
        let least = min(header + FileRow.height * 3, total / 2)
        return min(max(total * share, least), max(total - 180, least)).rounded()
    }

    var body: some View {
        GeometryReader { space in
            let list = Self.height(of: space.size.height, share: share, open: open, folded: folded)
            ZStack(alignment: .top) {
                listing()
                    .frame(height: list, alignment: .top)
                    .clipped()
                if open {
                    file()
                        // Laid out once at its own size and slid in: resized on the way, a long
                        // file would be laid out again on every frame.
                        .frame(height: max(space.size.height - list, 0))
                        .overlay(alignment: .top) { Hairline() }
                        .overlay(alignment: .top) { if !folded { handle(total: space.size.height, list: list) } }
                        .offset(y: list)
                        .transition(.offset(y: 24).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .animation(FolderFiles.motion, value: open)
            .animation(FolderFiles.motion, value: folded)
        }
        .clipped()
    }

    private func handle(total: CGFloat, list: CGFloat) -> some View {
        Color.clear
            .frame(height: 9)
            .contentShape(Rectangle())
            .onHover { inside in
                guard inside != resizing else { return }
                resizing = inside
                if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
            }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    let start = dragged ?? list
                    dragged = start
                    share = min(max((start + value.translation.height) / max(total, 1), 0.1), 0.9)
                }
                .onEnded { _ in dragged = nil })
            .onDisappear { if resizing { NSCursor.pop(); resizing = false } }
            .offset(y: -4)
            .accessibilityHidden(true)
    }
}

/// The line over the list: the folder's name, and what can be done with it. With a file open the
/// name folds the list away.
struct FolderHeader<Actions: View>: View {
    let name: String
    let path: String
    /// Set while a file is open.
    var folded: Binding<Bool>?
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 4) {
            Button { folded?.wrappedValue.toggle() } label: {
                HStack(spacing: 6) {
                    Text(name).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                    if let folded {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(folded.wrappedValue ? -90 : 0))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .allowsHitTesting(folded != nil)
            .help(folded.map { $0.wrappedValue ? "Show the list" : "Hide the list" } ?? path)
            Spacer(minLength: 6)
            actions()
        }
        .panelHeader(height: FilesSplit<EmptyView, EmptyView>.header)
    }
}
