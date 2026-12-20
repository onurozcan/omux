import AppKit
import CryptoKit
import SwiftUI

// A page of notes for each project, in the side panel. The notes are a file in the project's
// own folder, notes-omux.md: they travel with the folder, another editor can open them, and an
// agent can be pointed at them. The page saves as it is typed and follows the file when
// someone else writes it.

// MARK: - Where

/// Where a project's notes are kept.
struct NotesPlace: Equatable {
    let url: URL
    /// In the project's own folder. Otherwise in omux's, for a project with no folder on this Mac.
    let inProject: Bool
}

enum ProjectNotes {
    /// The notes' name in a project's folder, the same in every project.
    static let fileName = "notes-omux.md"

    static func place(for group: TabGroup) -> NotesPlace {
        place(directory: group.directory, host: group.isRemote ? group.host : nil, id: group.id,
              elsewhere: Persistence.directory.appendingPathComponent("Notes", isDirectory: true))
    }

    /// A project with a folder on this Mac keeps its notes in it. One on another machine, or
    /// with no folder at all, keeps them in `elsewhere`, omux's own folder.
    static func place(directory: String?, host: String?, id: UUID, elsewhere: URL) -> NotesPlace {
        let remote = host.flatMap { $0.isEmpty ? nil : $0 }
        if remote == nil, let folder = directory, !folder.isEmpty {
            let path = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
            return NotesPlace(url: path.appendingPathComponent(fileName), inProject: true)
        }
        return NotesPlace(url: elsewhere.appendingPathComponent(ownName(directory: directory, host: remote, id: id)), inProject: false)
    }

    /// The name of a note kept in omux's folder: after the project's folder, so it can be found
    /// by hand, with a digest of the whole location, so two folders of one name each keep theirs.
    static func ownName(directory: String?, host: String?, id: UUID) -> String {
        let folder = directory.flatMap { $0.isEmpty ? nil : $0 }
        let location: String
        var label = ""
        if let host {
            location = host + ":" + (folder ?? "~")
            label = clean(((folder ?? "") as NSString).lastPathComponent)
            if label.isEmpty { label = clean(host) }
        } else {
            // No folder to go by: the notes stay with this entry in the sidebar.
            location = "project:" + id.uuidString
        }
        let digest = SHA256.hash(data: Data(location.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
        return (label.isEmpty ? "project" : label) + "-" + digest + ".md"
    }

    /// A name safe as part of a file's: letters, digits, dots, dashes and underscores, not
    /// starting with a dot, which would hide the file.
    private static func clean(_ name: String) -> String {
        let kept = String(name.map { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) ? $0 : "-" }.prefix(40))
        return kept.trimmingCharacters(in: CharacterSet(charactersIn: "-."))
    }
}

// MARK: - The file

/// A project's notes open in the panel: what the page shows, what the file holds, and which of
/// the two is ahead. Used on the main thread; only the reading is done off it.
final class NotesDocument: ObservableObject {
    /// The panel and the composer must see the same draft, including the last
    /// keystroke before the autosave delay expires. Closed pages may deallocate.
    @MainActor private static let pages = NSMapTable<NSURL, NotesDocument>.strongToWeakObjects()

    @MainActor static func page(_ place: NotesPlace) -> NotesDocument {
        if let open = pages.object(forKey: place.url as NSURL) { return open }
        let page = NotesDocument(place: place)
        pages.setObject(page, forKey: place.url as NSURL)
        return page
    }

    @MainActor static func readyPage(for group: TabGroup) async -> NotesDocument? {
        let document = page(ProjectNotes.place(for: group))
        while document.state == .reading {
            do { try await Task.sleep(for: .milliseconds(30)) } catch { return nil }
        }
        return document.state == .ready ? document : nil
    }

    func appendReply(_ reply: String) {
        guard state == .ready, !reply.isEmpty else { return }
        if text != reply && !text.hasSuffix("\n\n" + reply) { edit(text.isEmpty ? reply : text + "\n\n" + reply) }
        save()
    }

    var savedOnDisk: Bool { state == .ready && saved == text && problem == nil && !changedOnDisk }

    enum State: Equatable {
        /// Not answered yet. A folder can wait on a permission prompt before it lets itself be read.
        case reading
        case ready
        /// There is a file and it isn't text the page can take. It is left alone, with why.
        case unreadable(String)
    }

    /// What reading the file gave: the page it holds and when it was last changed (no date, no
    /// file), or why it can't be shown.
    enum Reading: Equatable {
        case page(String, Date?)
        case unreadable(String, Date?)
    }

    /// Beyond this the file isn't notes any more, and isn't loaded into the page.
    static let most = 1_000_000

    let place: NotesPlace
    var url: URL { place.url }
    /// What the page shows. Typing lands here first.
    @Published private(set) var text = ""
    @Published private(set) var state = State.reading
    /// Why the last save didn't happen. The typing is kept, and tried again with the next.
    @Published private(set) var problem: String?
    /// Someone else wrote the file while there was typing here that wasn't saved yet.
    @Published private(set) var changedOnDisk = false

    /// The file as last read or written: its page, and when it was changed.
    private var saved = ""
    private var stamp: Date?
    /// What the other writer left, until it is taken or written over.
    private var theirs: (page: String, stamp: Date?)?
    private var saving: DispatchWorkItem?
    private var checking = false
    private var recheck = false
    /// Counts the saves, so a reading begun before one is not taken for the file's news.
    private var writes = 0
    private var watcher: FolderWatcher?
    private var quitting: NSObjectProtocol?

    /// Keep the starting text with the draft. An empty draft can be an unsaved deletion,
    /// and a file deleted while the panel was closed can be a conflicting change.
    private static var unsaved: [URL: (text: String, saved: String)] = [:]

    /// `following` off leaves the reading to the caller, for the tests.
    init(place: NotesPlace, following: Bool = true) {
        self.place = place
        if let draft = NotesDocument.unsaved.removeValue(forKey: place.url) {
            text = draft.text
            saved = draft.saved
        }
        // The last words typed before quitting are still waiting for their moment to be saved.
        quitting = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            self?.save()
        }
        guard following else { return }
        if place.inProject {
            watcher = FolderWatcher(path: place.url.deletingLastPathComponent().path) { [weak self] in self?.check() }
        }
        check()
    }

    deinit {
        if let quitting { NotificationCenter.default.removeObserver(quitting) }
        saving?.cancel()
        guard text != saved else { return }
        // The page is going with typing the file doesn't have: written now if it can be.
        if state == .ready, !changedOnDisk, NotesDocument.modified(url) == stamp,
           (try? NotesDocument.write(text, to: url, makingFolder: !place.inProject)) != nil { return }
        NotesDocument.unsaved[url] = (text, saved)
    }

    // MARK: Reading

    /// Looks whether the file has changed, and takes what it holds if it has. The looking is
    /// off the main thread: the first touch of a folder can wait on a permission prompt.
    func check() {
        guard !checking else { recheck = true; return }
        checking = true
        let url = url, known = stamp, first = state == .reading, written = writes
        // Held weakly here too: the page is let go on the main thread, never on this one.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let reading: Reading? = !first && NotesDocument.modified(url) == known ? nil : NotesDocument.read(url)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.checking = false
                if written != self.writes {
                    // Saved meanwhile: what was read is older than what the page wrote.
                    self.recheck = true
                } else if let reading {
                    self.take(reading)
                }
                if self.recheck {
                    self.recheck = false
                    self.check()
                }
            }
        }
    }

    /// The file's news, set against the page.
    func take(_ reading: Reading) {
        switch reading {
        case .unreadable(let why, let date):
            stamp = date
            if state != .unreadable(why) { state = .unreadable(why) }
        case .page(let page, let date):
            if state != .ready { state = .ready }
            if text == saved {
                // Nothing typed that the file doesn't have: the page follows the file.
                saved = page
                stamp = date
                if text != page { text = page }
                settle()
            } else if page == saved || page == text {
                // Touched and not changed, or already what was typed.
                saved = page
                stamp = date
                settle()
                if text == saved { saving?.cancel() } else { schedule() }
            } else {
                theirs = (page, date)
                if !changedOnDisk { changedOnDisk = true }
            }
        }
    }

    private func settle() {
        theirs = nil
        if changedOnDisk { changedOnDisk = false }
    }

    /// When the file was last changed; nil when there is none.
    static func modified(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: file(url).path))?[.modificationDate] as? Date
    }

    /// Reads the file. The page is the file less its last line's ending, which a save puts back.
    static func read(_ url: URL) -> Reading {
        let date = modified(url)
        let file = file(url)
        do {
            let size = (try FileManager.default.attributesOfItem(atPath: file.path))[.size] as? Int ?? 0
            guard size <= most else { return .unreadable("It is too large to be edited as notes.", date) }
            guard let text = String(data: try Data(contentsOf: file), encoding: .utf8) else {
                return .unreadable("It is not UTF-8 text.", date)
            }
            return .page(text.last == "\n" ? String(text.dropLast()) : text, date)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && [NSFileReadNoSuchFileError, NSFileNoSuchFileError].contains(error.code) {
            return .page("", nil)
        } catch {
            return .unreadable(error.localizedDescription, date)
        }
    }

    /// The file the notes are in: itself, or the one it links to, so that a link someone made
    /// to notes kept elsewhere stays a link.
    private static func file(_ url: URL) -> URL {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) == nil ? url : url.resolvingSymlinksInPath()
    }

    // MARK: Writing

    /// The page was typed into.
    func edit(_ typed: String) {
        guard state == .ready, typed != text else { return }
        text = typed
        schedule()
    }

    /// Saves a moment after the typing stops.
    private func schedule() {
        saving?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.save() }
        saving = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    /// Writes the page if it holds typing the file doesn't. Never over a change it hasn't seen.
    func save() {
        saving?.cancel()
        saving = nil
        guard state == .ready, text != saved, !changedOnDisk else { return }
        // Someone else has written since this was read: look before writing over theirs.
        guard NotesDocument.modified(url) == stamp else { check(); return }
        do {
            try NotesDocument.write(text, to: url, makingFolder: !place.inProject)
            writes += 1
            saved = text
            stamp = NotesDocument.modified(url)
            if problem != nil { problem = nil }
        } catch {
            let why = error.localizedDescription
            if problem != why { problem = why }
        }
    }

    /// Takes the file as the other writer left it, dropping what was typed since.
    func reload() {
        guard let theirs else { return }
        saving?.cancel()
        saved = theirs.page
        stamp = theirs.stamp
        problem = nil
        if text != theirs.page { text = theirs.page }
        settle()
    }

    /// Writes what was typed over the other writer's change.
    func keepMine() {
        guard let theirs else { return }
        saved = theirs.page
        stamp = theirs.stamp
        settle()
        save()
    }

    /// Puts a page on disk, whole or not at all. An emptied page takes its file with it: a
    /// project is not left with an empty file for notes nobody keeps.
    static func write(_ page: String, to url: URL, makingFolder: Bool) throws {
        let files = FileManager.default
        let file = file(url)
        if page.isEmpty, file == url {
            if files.fileExists(atPath: url.path) { try files.removeItem(at: url) }
            return
        }
        if makingFolder { try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true) }
        try Data((page.isEmpty ? "" : page + "\n").utf8).write(to: file, options: .atomic)
    }
}

// MARK: - Panel

struct ProjectNotesTab: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var rail = RailState.shared
    @AppStorage(Prefs.sidebarLayout) private var layout = "rail"
    let theme: Theme

    var body: some View {
        let project = layout == "rail"
            ? rail.shownGroup(in: store.groups, selected: store.selectedGroup)
            : store.selectedGroup
        if let project {
            let place = ProjectNotes.place(for: project)
            NotesPanel(name: project.name, place: place, theme: theme,
                       target: project.id == store.selectedGroup?.id ? store.promptTarget : nil, project: project).id(place.url)
        } else {
            EmptyState(icon: "note.text", title: "No project", detail: "Open a project to keep notes.")
        }
    }
}

/// The Notes tab: a page of plain text for the project, beside its sessions. Saved as it is
/// typed; there is nothing to press.
struct NotesPanel: View {
    @EnvironmentObject private var store: Store
    let project: TabGroup
    let name: String
    let theme: Theme
    @StateObject private var document: NotesDocument
    @State private var selection = ""
    let target: UUID?

    init(name: String, place: NotesPlace, theme: Theme, target: UUID?, project: TabGroup) {
        self.project = project
        self.name = name
        self.theme = theme
        self.target = target
        _document = StateObject(wrappedValue: NotesDocument.page(place))
    }

    private var fileName: String { document.url.lastPathComponent }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(name)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .layoutPriority(1)
                Text(document.place.inProject ? fileName : "kept on this Mac")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if let problem = document.problem {
                    Text("Not saved")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Palette.error)
                        .fixedSize()
                        .help("These notes couldn't be saved: \(problem) They are tried again as you type.")
                }
                Button { reveal() } label: { Image(systemName: "arrow.up.forward.square") }
                    .help(document.place.inProject ? "Show \(fileName) in Finder" : "Show the notes file in Finder")
            }
            .panelHeader()
            if document.changedOnDisk { conflict }
            switch document.state {
            case .reading:
                Color.clear
            case .unreadable(let why):
                EmptyState(icon: "exclamationmark.triangle", title: "\(fileName) can't be shown here", detail: why)
            case .ready:
                NotesEditor(text: Binding(get: { document.text }, set: { document.edit($0) }), theme: theme, selection: $selection)
                    .overlay(alignment: .topLeading) {
                        if document.text.isEmpty {
                            // Where the first line will be: the text view's own inset and padding.
                            Text(document.place.inProject
                                 ? "Notes for \(name). Saved as you type, to \(fileName) in the project's folder."
                                 : "Notes for \(name). Saved as you type, on this Mac: the project has no folder here.")
                                .font(.system(size: 13))
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 14)
                                .padding(.top, 10)
                                .allowsHitTesting(false)
                        }
                    }
                if project.workflowRoot != nil && !document.text.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 9) {
                            Text(selection.isEmpty ? "Use note" : "Use selection").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            taskActions
                        }.fixedSize(horizontal: false, vertical: true)
                        VStack(spacing: 5) { taskActions }
                    }.padding(10)
                        .disabled(document.changedOnDisk || (selection.isEmpty ? document.text : selection).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if let target, !document.text.isEmpty {
                    AddContextButton(target: target, title: selection.isEmpty ? "Add note to prompt" : "Add selection to prompt",
                                     context: .notes(selection.isEmpty ? document.text : selection, selection: !selection.isEmpty))
                }
            }
        }
        .onDisappear { document.save() }
    }

    @ViewBuilder private var taskActions: some View {
        Button("Add to board", systemImage: "rectangle.split.3x1") { makePlan(team: false) }
            .buttonStyle(PromptButtonStyle()).fixedSize()
        Button("Plan with 3 agents", systemImage: "sparkles") { makePlan(team: true) }
            .buttonStyle(WorkspaceButton(primary: true)).fixedSize()
    }

    private func makePlan(team: Bool) {
        let brief = selection.isEmpty ? document.text : selection
        guard let flow = WorkspacePlan.make(brief, in: project, agents: team ? WorkspacePlan.defaultTeam : [.codex]) else { return }
        document.save()
        store.presentPlan(flow, page: team ? .canvas : .board)
    }

    /// The file was written by someone else under unsaved typing: which of the two stays is asked.
    private var conflict: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(Palette.needs).frame(width: 7, height: 7)
                Text("Changed on disk while you were typing.").font(.system(size: 11)).lineLimit(2)
            }
            HStack(spacing: 6) {
                Button("Reload") { document.reload() }
                    .buttonStyle(.bordered)
                    .help("Take the file as it is now, and drop what you typed since")
                Button("Keep mine") { document.keepMine() }
                    .buttonStyle(.borderedProminent)
                    .help("Write what you typed over the change")
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.needs.opacity(0.1))
    }

    private func reveal() {
        document.save()
        if FileManager.default.fileExists(atPath: document.url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([document.url])
        } else {
            // Nothing written yet: the folder the file will be in, if there is one.
            let folder = document.url.deletingLastPathComponent()
            if FileManager.default.fileExists(atPath: folder.path) { NSWorkspace.shared.open(folder) }
        }
    }
}

// MARK: - Editor

/// The page itself: the system's text view, for its undo, find bar and input methods, with the
/// substitutions off. A command noted down has to come back as it was typed.
struct NotesEditor: NSViewRepresentable {
    @Binding var text: String
    let theme: Theme
    @Binding var selection: String

    func makeCoordinator() -> Coordinator { Coordinator(text: $text, selection: $selection) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        // As wide as the scroll view is now, which is nothing yet: the text view then grows by
        // what the scroll view grows, and is as wide as the panel. Started any wider, it stays
        // that much wider, and long lines run off the edge.
        let view = NotesTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        view.textContainerInset = NSSize(width: 9, height: 10)
        view.drawsBackground = false
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = true
        // No curly quotes, no dash made of two hyphens, no word swapped for another.
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.delegate = context.coordinator
        scroll.documentView = view
        context.coordinator.show(text, theme: theme, in: view)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.text = $text
        guard let view = scroll.documentView as? NSTextView else { return }
        context.coordinator.show(text, theme: theme, in: view)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        private var theme: Theme?
        /// The page's own steps back, apart from the window's: they are dropped when the file
        /// brings another text, and the message box keeps its own.
        private let undo = UndoManager()

        var selection: Binding<String>
        init(text: Binding<String>, selection: Binding<String>) {
            self.text = text
            self.selection = selection
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            let range = view.selectedRange()
            let value = range.length > 0 ? (view.string as NSString).substring(with: range) : ""
            DispatchQueue.main.async { [weak self] in self?.selection.wrappedValue = value }
        }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        /// Puts the notes in the view when they are not what it holds, and dresses the text in
        /// the theme's colour when either changed. Typing goes the other way and is left alone.
        func show(_ string: String, theme: Theme, in view: NSTextView) {
            var restyle = theme != self.theme
            if view.string != string {
                // The file's news, not typing: the caret keeps its place as far as there is one,
                // and the steps back to the old text go, since they would no longer fit.
                let caret = min(view.selectedRange().location, (string as NSString).length)
                view.string = string
                view.setSelectedRange(NSRange(location: caret, length: 0))
                undo.removeAllActions()
                restyle = true
            }
            guard restyle else { return }
            self.theme = theme
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 3
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13),
                .foregroundColor: theme.foreground,
                .paragraphStyle: paragraph,
            ]
            view.defaultParagraphStyle = paragraph
            view.typingAttributes = attributes
            view.insertionPointColor = theme.foreground
            if let storage = view.textStorage {
                storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
            }
        }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            text.wrappedValue = view.string
        }
    }
}

/// The notes' text view, with ⌘F, ⌘G and ⇧⌘G for its find bar: omux has no Find menu to carry them.
final class NotesTextView: NSTextView {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased()
        if flags == .command, key == "f" { return find(.showFindInterface) }
        if flags == .command, key == "g" { return find(.nextMatch) }
        if flags == [.command, .shift], key == "g" { return find(.previousMatch) }
        return super.performKeyEquivalent(with: event)
    }

    private func find(_ action: NSTextFinder.Action) -> Bool {
        let item = NSMenuItem()
        item.tag = action.rawValue
        performTextFinderAction(item)
        return true
    }
}
