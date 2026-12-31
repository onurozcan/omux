import AppKit
import AVKit
import PDFKit
import Quartz
import SwiftUI

// MARK: - Model

/// A folder tree node as it was last read. Identity is the path so expansion survives refreshes.
final class FileNode: Identifiable {
    static let skipped: Set<String> = ["node_modules", ".git", ".build", "DerivedData", "__pycache__", ".venv", "venv"]
    /// The entries listed of one folder; the rest of a larger one is only counted.
    static let most = 500

    /// What a folder's entries don't tell: how many more there are, or why there are none.
    struct Note: Equatable, Sendable {
        let text: String
        var reason: String?
    }

    let url: URL
    let isDirectory: Bool
    /// A folder's entries: nil for a file, and for a folder that was not open when the tree was read.
    let children: [FileNode]?
    let note: Note?
    var id: String { url.path }
    var name: String { url.lastPathComponent }

    init(url: URL, isDirectory: Bool, children: [FileNode]? = nil, note: Note? = nil) {
        self.url = url
        self.isDirectory = isDirectory
        self.children = children
        self.note = note
    }

    /// Reads a folder and every folder shown open under it. It touches the disk, so it is called
    /// off the main thread: read while the panel was drawn, a folder waiting on a permission
    /// prompt, a slow volume or a very long listing held the whole window still.
    static func read(_ url: URL, expanded: Set<String>, byDate: Bool) -> FileNode {
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey]
        let items: [URL]
        do {
            items = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        } catch {
            return FileNode(url: url, isDirectory: true, children: [], note: Note(text: "This folder can't be read", reason: error.localizedDescription))
        }
        let listed = items.compactMap { item -> (url: URL, isDirectory: Bool, date: Date)? in
            guard !skipped.contains(item.lastPathComponent),
                  let values = try? item.resourceValues(forKeys: Set(keys)) else { return nil }
            return (item, values.isDirectory ?? false, values.contentModificationDate ?? .distantPast)
        }
        let sorted = listed.sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            return byDate ? a.date > b.date : a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending
        }
        let children = sorted.prefix(most).map { entry in
            entry.isDirectory && expanded.contains(entry.url.path) ? read(entry.url, expanded: expanded, byDate: byDate)
                : FileNode(url: entry.url, isDirectory: entry.isDirectory)
        }
        var note: Note?
        if sorted.count > most {
            note = Note(text: "\((sorted.count - most).formatted()) more not shown")
        } else if sorted.isEmpty, let all = try? FileManager.default.contentsOfDirectory(atPath: url.path), all.contains(where: { $0 != ".DS_Store" }) {
            note = Note(text: "Only hidden files here")
        }
        return FileNode(url: url, isDirectory: true, children: children, note: note)
    }
}

/// FSEvents on a folder tree, coalesced to one callback per second.
final class FolderWatcher {
    private var stream: FSEventStreamRef?
    private let onChange: ([String], Bool) -> Void

    convenience init(path: String, onChange: @escaping () -> Void) { self.init(path: path) { _, _ in onChange() } }

    /// Told which folders something changed in, or true when that can't be said and all of it may have.
    init(path: String, onChange: @escaping ([String], Bool) -> Void) {
        self.onChange = onChange
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let names = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            let lost = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged)
            Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
                .onChange((0..<count).map { String(cString: names[$0]) }, (0..<count).contains { flags[$0] & lost != 0 })
        }
        guard let stream = FSEventStreamCreate(nil, callback, &context, [path] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0,
                                               FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer)) else { return }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}

// MARK: - Panel

/// The Files tab: the project folder of the selected session, and the file picked in it.
struct FilePanel: View {
    let root: URL
    let theme: Theme
    /// Files is the panel's tab in view. Behind another tab it stays alive but stops scanning.
    var visible = true

    var body: some View { FolderPanel(folder: FolderFiles.at(root), theme: theme, visible: visible) }
}

private struct FolderPanel: View {
    @EnvironmentObject var store: Store
    @ObservedObject var folder: FolderFiles
    let theme: Theme
    let visible: Bool
    @AppStorage(Prefs.filesByDate) private var byDate = false
    @AppStorage(Prefs.filesBrowserCollapsed) private var folded = false
    @FocusState private var listFocused: Bool
    /// Text selected in the file on show.
    @State private var excerpt = ""
    /// How often ⌘F was pressed while the list has the keyboard.
    @State private var finding = 0

    /// What the folder is followed by: any change starts or stops the watching.
    private struct Following: Equatable { let list: ObjectIdentifier, visible: Bool, byDate: Bool }

    var body: some View {
        FilesSplit(open: folder.shown != nil, folded: folded) {
            VStack(spacing: 0) {
                header
                if folder.rows.isEmpty, folder.waiting {
                    EmptyState(title: "Reading the folder…")
                } else if folder.isEmpty {
                    let note = folder.rows.first?.note
                    EmptyState(title: note?.text ?? "Nothing here yet", detail: note == nil ? "Files in this folder show up here." : note?.reason)
                } else {
                    FolderList(folder: folder, focused: $listFocused, pick: pick).id(ObjectIdentifier(folder))
                        .onKeyPress(characters: ["f"], phases: .down) { press in
                            guard press.modifiers == .command, folder.shown != nil else { return .ignored }
                            finding += 1
                            return .handled
                        }
                }
            }
        } file: {
            if let url = folder.shown {
                VStack(spacing: 0) {
                    FilePreview(url: url, root: folder.root, theme: theme, excerpt: $excerpt, finding: finding) { folder.shown = nil; folder.cursor = nil }
                    if let target = store.promptTarget {
                        AddContextButton(target: target, title: excerpt.isEmpty ? "Add file to prompt" : "Add selection to prompt",
                                         context: .file(url, excerpt: excerpt))
                    }
                }
            }
        }
        .background(theme.surface)
        .onAppear { showRequested() }
        .onChange(of: Following(list: ObjectIdentifier(folder), visible: visible, byDate: byDate), initial: true) { _, _ in
            folder.follow(visible, byDate: byDate)
        }
        .onDisappear { folder.follow(false, byDate: byDate) }
        .onChange(of: visible) { _, visible in
            guard !visible else { return }
            // It stays alive behind another tab, where nothing typed is meant for it.
            listFocused = false
            for window in NSApp.windows {
                if let page = window.firstResponder as? PageWebView, !(page is TranscriptPageView) { window.makeFirstResponder(nil) }
            }
        }
        .onChange(of: store.previewRequest) { _, _ in showRequested() }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            _ = providers.first?.loadDataRepresentation(forTypeIdentifier: "public.file-url") { data, _ in
                guard let data, let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                DispatchQueue.main.async { show(url) }
            }
            return true
        }
    }

    private var header: some View {
        FolderHeader(name: folder.root.lastPathComponent, path: folder.root.path,
                     folded: folder.shown == nil ? nil : $folded) {
            Menu {
                Picker("Sort by", selection: $byDate) {
                    Text("Name").tag(false)
                    Text("Date changed").tag(true)
                }.pickerStyle(.inline)
            } label: { Image(systemName: "arrow.up.arrow.down").font(.system(size: 11, weight: .medium)) }
                .menuStyle(.button).menuIndicator(.hidden).fixedSize()
                .help(byDate ? "Sorted by date changed" : "Sorted by name")
                .accessibilityLabel("Sort files")
            Button { NSWorkspace.shared.open(folder.root) } label: { Image(systemName: "arrow.up.forward.square") }
                .named("Open folder in Finder")
        }
    }

    /// A click or the arrow keys landing on a row: a file is shown, a clicked folder opens or closes.
    private func pick(_ row: FolderFiles.Row, byKey: Bool) {
        folder.cursor = row.id
        listFocused = true
        if !row.isDirectory { show(row.url) } else if !byKey { folder.toggle(row.id) }
    }

    /// A page goes to the Browser tab, rendered; everything else previews here.
    private func show(_ url: URL) {
        if Store.opensInBrowser(url) { store.showInBrowser(url) } else { folder.shown = url }
    }

    private func showRequested() {
        guard let path = store.previewRequest else { return }
        store.previewRequest = nil
        let url = URL(fileURLWithPath: path)
        let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        // Not opened there: an app is a folder too.
        if isFolder, !folder.has(path) { return NSWorkspace.shared.activateFileViewerSelecting([url]) }
        folder.cursor = path
        guard isFolder else { return folder.shown = url }
        // A folder is opened in the list, with those it is in.
        folded = false
        var at = path
        while at.hasPrefix(folder.root.path + "/") {
            folder.setOpen(at, true)
            at = (at as NSString).deletingLastPathComponent
        }
    }
}

/// The rows. A view of its own for each list, so one's scroll position isn't another's.
private struct FolderList: View {
    @ObservedObject var folder: FolderFiles
    let focused: FocusState<Bool>.Binding
    /// The row picked, and whether by an arrow key.
    let pick: (FolderFiles.Row, Bool) -> Void
    /// Back where the list was left; until then its position isn't worth keeping.
    @State private var placed = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(folder.rows) { row in
                        if let note = row.note {
                            FolderNote(note: note, depth: row.depth)
                        } else {
                            FileRow(name: row.name, isDirectory: row.isDirectory, open: folder.open.contains(row.id), depth: row.depth,
                                    selected: folder.cursor == row.id) { pick(row, false) }
                                .contextMenu {
                                    Button("Open") { NSWorkspace.shared.open(row.url) }
                                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([row.url]) }
                                    Button("Copy Path") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(row.url.path, forType: .string)
                                    }
                                }
                                .transition(.opacity)
                        }
                    }
                }
                .padding(.vertical, 6)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .scrollView).minY } action: { y in
                    if placed { folder.top = Int(max(-y, 0) / FileRow.height) }
                }
            }
            .onAppear {
                if folder.rows.indices.contains(folder.top), folder.top > 0 { proxy.scrollTo(folder.rows[folder.top].id, anchor: .top) }
                DispatchQueue.main.async { placed = true }
            }
            // Up and down walk the rows, right and left open and close a folder.
            .focusable()
            .focusEffectDisabled()
            .focused(focused)
            .onKeyPress(.upArrow) { step(-1, proxy) }
            .onKeyPress(.downArrow) { step(1, proxy) }
            .onKeyPress(.rightArrow) { fold(open: true) }
            .onKeyPress(.leftArrow) { fold(open: false) }
            // A row that the file opening below would cover comes up into view.
            .onChange(of: folder.shown == nil) { _, closed in
                guard !closed, let cursor = folder.cursor else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                    withAnimation(FolderFiles.motion) { proxy.scrollTo(cursor) }
                }
            }
        }
    }

    private func step(_ by: Int, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        let rows = folder.rows.filter { $0.note == nil }
        guard !rows.isEmpty else { return .ignored }
        let at = rows.firstIndex { $0.id == folder.cursor } ?? (by > 0 ? -1 : rows.count)
        let next = rows[min(max(at + by, 0), rows.count - 1)]
        pick(next, true)
        proxy.scrollTo(next.id)
        return .handled
    }

    private func fold(open: Bool) -> KeyPress.Result {
        guard let row = folder.rows.first(where: { $0.id == folder.cursor }), row.isDirectory else { return .ignored }
        folder.setOpen(row.id, open)
        return .handled
    }
}

// MARK: - Preview

struct FilePreview: View {
    let url: URL
    /// The folder it is listed in: a Markdown file shows pictures from there.
    var root: URL?
    var theme: Theme = .current
    /// Told what is selected in it.
    var excerpt: Binding<String> = .constant("")
    /// Counted up to look for words in it.
    var finding = 0
    /// Closes the preview, where the panel can show something else in its place.
    var onClose: (() -> Void)?
    @AppStorage(Prefs.previewWrapLines) private var wrapLines = true
    /// Markdown shows rendered until the pencil switches it to the editor.
    @State private var editingMarkdown = false
    @StateObject private var reader = MarkdownReader()
    /// The files whose links led to this one, the last one last.
    @State private var trail: [URL] = []
    /// Where a link or the way back leads, and the trail from there: any other file on show was
    /// picked, and ends it.
    @State private var leading: (to: URL, trail: [URL])?
    /// Goes up when the file was written again while it is on show.
    @State private var version = 0

    private static let images: Set<String> = ["png", "jpg", "jpeg", "heic", "bmp", "tiff", "tif", "webp", "svg"]
    private static let media: Set<String> = ["mp4", "mov", "m4v", "mp3", "m4a", "wav", "aac", "aiff"]
    private static let text: Set<String> = ["txt", "json", "swift", "py", "js", "ts", "tsx", "jsx", "html", "css", "yaml", "yml", "toml", "sh", "zsh", "log", "csv", "xml", "rs", "go", "c", "h", "cpp", "java", "kt", "rb", "sql", "env", "gitignore", "lock"]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                if let back = trail.last {
                    Button {
                        leading = (back, trail.dropLast())
                        Store.shared.preview(back.path)
                    } label: { Image(systemName: "chevron.left") }
                        .named("Back to \(back.lastPathComponent)")
                } else {
                    Image(systemName: FileRow.icon(url.lastPathComponent)).font(.system(size: 11)).frame(width: 16).padding(.trailing, 4)
                }
                // The size gives way to the name in a narrow panel.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        title
                        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                            Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    title
                }
                Spacer(minLength: 4)
                if rendersMarkdown, reader.headings.count > 1 { outline }
                if isMarkdown, isSmall {
                    let unsaved = !editingMarkdown && FileDocument.draft(of: url) != nil
                    Button { editingMarkdown.toggle() } label: {
                        Image(systemName: editingMarkdown ? "doc.richtext" : "pencil")
                            .foregroundStyle(editingMarkdown ? Color.accent : unsaved ? Palette.needs : Color.secondary)
                    }
                    .named(editingMarkdown ? "Show rendered" : unsaved ? "Edit the Markdown · not saved yet" : "Edit the Markdown")
                }
                more
                if let onClose {
                    Button(action: onClose) { Image(systemName: "xmark") }
                        .named("Close the file")
                }
            }
            .panelHeader()

            content(editingMarkdown: editingMarkdown).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // Typing left in it from before is in the editor.
        .onChange(of: url, initial: true) { _, url in
            editingMarkdown = FileDocument.draft(of: url) != nil
            // Made in the file before. This one can take a moment to be drawn.
            if !reader.selection.isEmpty { reader.selection = "" }
            trail = leading.map { $0.to.path == url.path ? $0.trail : [] } ?? []
            leading = nil
        }
        // Without the view, which holds the reader: neither would ever go.
        .onAppear { [trail = $trail, leading = $leading] in
            reader.open = { from, to in
                leading.wrappedValue = (to, trail.wrappedValue + [from])
                Store.shared.preview(to.path)
            }
        }
        .onChange(of: rendersMarkdown ? reader.selection : "", initial: true) { _, text in excerpt.wrappedValue = text }
        .onChange(of: finding) { _, _ in if rendersMarkdown { reader.find() } }
        .task(id: url) {
            // Text and Markdown follow the file themselves.
            guard !(isText && isSmall) else { return }
            var shown = await written(), last = shown
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(last == shown ? 2 : 0.3))
                // A file that is gone stays on show as it was.
                let now = await written() ?? shown
                // Once it is at rest: half a picture can't be shown.
                if now == last, now != shown { shown = now; version += 1 }
                last = now
            }
        }
    }

    private func written() async -> Date? {
        let file = url
        return await Task.detached { try? file.resolvingSymlinksInPath().resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }.value
    }

    private var title: some View {
        Text(url.lastPathComponent)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(url.path)
    }

    /// The headings, to go to one.
    private var outline: some View {
        Menu {
            let top = reader.headings.map(\.level).min() ?? 1
            ForEach(Array(reader.headings.enumerated()), id: \.offset) { index, heading in
                Button(String(repeating: "    ", count: heading.level - top) + heading.text.prefix(80)) { reader.go(to: index) }
            }
        } label: { Image(systemName: "list.bullet.indent") }
            .menuStyle(.button).menuIndicator(.hidden).fixedSize()
            .named("Contents")
    }

    private var more: some View {
        Menu {
            if rendersMarkdown { Button("Find…") { reader.find() } }
            if isText {
                Toggle("Wrap Lines", isOn: $wrapLines)
                Divider()
            }
            // Not for a copy of a file on another machine: changes to it wouldn't get there.
            if RemoteFiles.origin(of: url) == nil {
                Button("Open with Default App") { NSWorkspace.shared.open(url) }
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(RemoteFiles.origin(of: url)?.path ?? url.path, forType: .string)
            }
        } label: { Image(systemName: "ellipsis") }
            .menuStyle(.button).menuIndicator(.hidden).fixedSize()
            .named("More")
    }

    private var isMarkdown: Bool { ["md", "markdown", "mdc"].contains(url.pathExtension.lowercased()) }
    private var rendersMarkdown: Bool { isMarkdown && isSmall && !editingMarkdown }

    /// Under 1 MB, so it can be read and laid out whole on the main thread. Sized through
    /// symlinks, since String(contentsOf:) follows them.
    private var isSmall: Bool {
        let size = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]).fileSize
        return (size ?? .max) < 1_000_000
    }

    private var isText: Bool {
        isMarkdown || Self.text.contains(url.pathExtension.lowercased()) || url.lastPathComponent.hasPrefix(".")
    }

    /// Whether a file opens as text in the editor: a text type, under the size limit, sized
    /// through symlinks. Tests check this where the view tree no longer carries the text.
    static func previewsAsText(_ url: URL) -> Bool {
        let preview = FilePreview(url: url)
        return preview.isText && preview.isSmall && !images.contains(url.pathExtension.lowercased())
    }

    /// Whether a file opens as rendered Markdown, under the same limit.
    static func previewsAsMarkdown(_ url: URL) -> Bool {
        let preview = FilePreview(url: url)
        return preview.isMarkdown && preview.isSmall
    }

    @ViewBuilder
    func content(editingMarkdown: Bool) -> some View {
        let ext = url.pathExtension.lowercased()
        if isMarkdown, isSmall, !editingMarkdown {
            MarkdownPage(reader: reader, url: url, root: root ?? url.deletingLastPathComponent(), wrapCode: wrapLines, theme: theme)
                .padding(.leading, RightPanel.gutter)
        } else if isText, isSmall || FileDocument.draft(of: url) != nil, !Self.images.contains(ext) {
            // Editable in place: small changes and ⌘S, with the agent's edits showing up live. A
            // file with typing in it stays so when it is deleted or grows too large.
            FileEditorPane(url: url, wrap: wrapLines, theme: theme).id(url)
        } else if Self.images.contains(ext), let image = NSImage(contentsOf: url) {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .padding(12)
                .id(version)
        } else if Self.media.contains(ext) {
            PlayerView(url: url).id(version)
        } else if ext == "pdf" {
            PDFKitView(url: url, version: version)
        } else {
            QuickLookView(url: url, version: version)
        }
    }
}

/// The version of its file that a view has on show.
final class ShownVersion { var number = 0 }

struct PDFKitView: NSViewRepresentable {
    let url: URL
    let version: Int
    func makeCoordinator() -> ShownVersion { ShownVersion() }
    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        return view
    }
    func updateNSView(_ view: PDFView, context: Context) {
        let shown = context.coordinator
        defer { shown.number = version }
        guard let old = view.document, old.documentURL == url else { view.document = PDFDocument(url: url); return }
        // Written again it stays open at its place, and if it can't be read now, as it was.
        guard shown.number != version, let new = PDFDocument(url: url) else { return }
        let place = view.currentDestination
        view.document = new
        if let place, let page = place.page, let same = new.page(at: min(old.index(for: page), new.pageCount - 1)) {
            view.go(to: PDFDestination(page: same, at: place.point))
        }
    }
}

/// AppKit's player. SwiftUI's VideoPlayer aborts in a SwiftPM build: AVKit isn't linked
/// for it, so its AVPlayerView superclass is missing at runtime.
struct PlayerView: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) {
        guard (view.player?.currentItem?.asset as? AVURLAsset)?.url != url else { return }
        view.player?.pause()
        view.player = AVPlayer(url: url)
    }
    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
    }
}

/// System Quick Look for everything else (gif animation, Office files, fonts, …).
struct QuickLookView: NSViewRepresentable {
    let url: URL
    let version: Int
    func makeCoordinator() -> ShownVersion { ShownVersion() }
    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        view.shouldCloseWithWindow = false
        return view
    }
    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? URL) != url {
            view.previewItem = url as QLPreviewItem
        } else if context.coordinator.number != version {
            view.refreshPreviewItem()
        }
        context.coordinator.number = version
    }
}
