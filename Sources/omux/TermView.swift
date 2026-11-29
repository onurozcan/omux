import AppKit
import os
import SwiftTerm
import SwiftUI

enum TermEvent {
    case bell
    case title(String)
    case directory(String?)
    case exited
    /// OSC 7501: the root record's state, kind and message, plus every other record.
    case status(TabRuntime.StatusState?, kind: String?, message: String?, children: [TabRuntime.StatusChild])
    /// ⌘-click on a file path in the output.
    case openPath(String)
    /// ⌘-click on a web address in the output.
    case openLink(URL)
    /// A desktop notification the program asked for (OSC 9 or OSC 777).
    case notification(title: String?, body: String)
}

/// Receives process callbacks on behalf of a TermView. Kept separate because
/// LocalProcessTerminalView already declares methods with these signatures.
private final class ProcessEvents: LocalProcessTerminalViewDelegate {
    weak var owner: TermView?

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        owner?.emit(.title(title))
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        // OSC 7 sends a file:// URL
        let path = directory.flatMap { URL(string: $0)?.path ?? $0 }
        owner?.emit(.directory(path))
    }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        owner?.emit(.exited)
        owner?.releaseAfterExit()
    }

    func processFailedToStart(source: TerminalView, error: LocalProcessError) {
        owner?.emit(.exited)
    }

    func programStatusChanged(source: TerminalView, records: [TerminalProgramStatus]) {
        let children = records.filter { !$0.id.isEmpty }.map {
            TabRuntime.StatusChild(id: $0.id, state: TabRuntime.StatusState(rawValue: $0.state.rawValue),
                                   kind: $0.kind?.rawValue, message: $0.message, title: $0.title)
        }
        guard let root = records.first(where: { $0.id.isEmpty }) ?? records.last else {
            owner?.emit(.status(nil, kind: nil, message: nil, children: []))
            return
        }
        let state = TabRuntime.StatusState(rawValue: root.state.rawValue)
        owner?.emit(.status(state, kind: root.kind?.rawValue, message: root.message, children: children))
    }
}

/// Lets the parse thread ask the main thread for a new suggestion without holding the view.
private final class SuggestionSignal: @unchecked Sendable {
    weak var view: TermView?
    /// Whether a line is being typed at the prompt, and whether a refresh is already queued.
    private let state = OSAllocatedUnfairLock(initialState: (watching: false, queued: false))

    func watch(_ on: Bool) { state.withLock { $0.watching = on } }
    func dequeued() { state.withLock { $0.queued = false } }

    /// Called after output: queues one refresh on the main thread while a line is being typed.
    func outputArrived() {
        let queue = state.withLock { state -> Bool in
            guard state.watching, !state.queued else { return false }
            state.queued = true
            return true
        }
        guard queue else { return }
        DispatchQueue.main.async { MainActor.assumeIsolated { self.view?.refreshSuggestion() } }
    }
}

final class TermView: LocalProcessTerminalView {
    let tabID: UUID
    var onEvent: ((TermEvent) -> Void)?
    private let events = ProcessEvents()
    private var oscObservation: TerminalOscObservation?
    /// Bumped after every batch of output the terminal applies, on SwiftTerm's parse thread.
    private let outputCounter = OSAllocatedUnfairLock<UInt64>(initialState: 0)

    /// Suggests the rest of a command at the shell's prompt; Store turns it on for local sessions.
    var suggestsCommands = false {
        didSet {
            if suggestsCommands { history.reloadIfChanged() } else { showSuggestion(nil) }
        }
    }
    /// Whether the shell has the terminal; tests stand in for the process.
    var shellHasTerminal: () -> Bool = { false }
    /// Where suggestions come from; tests give their own.
    var history = CommandHistory.shared
    private var promptLine = PromptLine()
    private let suggestionSignal = SuggestionSignal()
    private let ghost = SuggestionGhostView()
    /// The suggestion on screen, and where.
    private var shown: (text: String, row: Int, column: Int)?
    /// The rest of the command that Tab would type now.
    var suggestion: String? { shown?.text }
    /// `outputGeneration` when input was last sent: until it moves, the shell hasn't answered.
    private var inputGeneration: UInt64?

    /// Changes whenever new output has reached the screen. Views that poll the screen keep the
    /// value they last read at and skip the read when it hasn't moved: an idle session, or one
    /// in a hidden tab, then costs them nothing.
    var outputGeneration: UInt64 { outputCounter.withLock { $0 } }

    init(tabID: UUID) {
        self.tabID = tabID
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 500),
                   font: Fonts.terminal(),
                   options: TerminalOptions(scrollback: 5000))
        events.owner = self
        processDelegate = events
        let counter = outputCounter
        let signal = suggestionSignal
        signal.view = self
        setProcessOutputHandler {
            counter.withLock { $0 &+= 1 }
            signal.outputArrived()
        }
        // At the prompt, the shell's process group has the terminal; a command it runs takes it.
        shellHasTerminal = { [unowned self] in
            let fd = process.childfd
            let pid = process.shellPid
            return fd >= 0 && pid > 0 && tcgetpgrp(fd) == pid
        }
        ghost.isHidden = true
        addSubview(ghost)
        // Option composes the layout's character (⌥Q is "@" on a Turkish layout) and
        // stays Meta only on keys with no character: arrows, ⌥⏎, ⌥⌫, Escape, Tab.
        optionAsMetaKey = false
        optionAsMetaKeyForFunctionalKeys = true
        apply(Theme.current)
        registerForDraggedTypes([.fileURL, .png, .tiff] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        // Observed, not handled, so SwiftTerm keeps drawing OSC 9;4 progress itself.
        oscObservation = observeOscEvents { [weak self] event in
            guard let note = Self.notification(code: event.code, payload: event.payload) else { return }
            Task { @MainActor in self?.emit(.notification(title: note.title, body: note.body)) }
        }
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    /// The last `count` lines on screen (and just above it), without trailing blank lines.
    /// For the `omux screen` command.
    func lastLines(_ count: Int) -> [String] {
        guard let snapshot = terminalContentSnapshot(region: .history(maximumScrollbackRows: count)) else { return [] }
        var lines = snapshot.rows.map { row in
            String(row.text.reversed().drop { $0 == " " }.reversed())
        }
        while let last = lines.last, last.isEmpty { lines.removeLast() }
        return Array(lines.suffix(count))
    }

    func apply(_ theme: Theme) {
        font = Fonts.terminal()
        nativeBackgroundColor = theme.background
        nativeForegroundColor = theme.foreground
        caretColor = theme.foreground
        installColors(theme.palette)
        ghost.font = font
        ghost.color = theme.foreground.withAlphaComponent(0.42)
        if shown != nil { refreshSuggestion() }
    }

    // MARK: Command suggestions

    /// Settings › Sessions › Suggest commands from history. On by default.
    static var suggestionsEnabled: Bool {
        UserDefaults.standard.object(forKey: Prefs.commandSuggestions) as? Bool ?? true
    }

    /// Types into the session for the user: a paste, a command omux starts, keys it answers with.
    /// Goes past the line at the prompt the way a key does, so the line keeps track of it.
    func input(_ text: String) {
        noteInput(Array(text.utf8))
        send(txt: text)
    }

    func input(_ bytes: [UInt8]) {
        noteInput(bytes)
        send(bytes)
    }

    /// A key on its way to the terminal, seen by the app's key monitor before SwiftTerm, which
    /// sends it straight to the process. Its bytes are approximated: only Return, the control
    /// keys and whether it prints matter to the line.
    func noteKey(_ event: NSEvent) {
        let characters = event.characters ?? ""
        if event.keyCode == 36 || event.keyCode == 76 {
            noteInput([0x0d])
        } else if characters.unicodeScalars.contains(where: { (0xF700...0xF8FF).contains($0.value) }) {
            // Arrows, Home, End, function keys: an escape sequence.
            noteInput([0x1b])
        } else if !characters.isEmpty {
            noteInput(Array(characters.utf8))
        }
    }

    private func noteInput(_ bytes: [UInt8]) {
        guard suggestsCommands else { return }
        inputGeneration = outputGeneration
        let ran = promptLine.willSend(bytes, generation: outputGeneration, screen: { self.terminalContentSnapshot(region: .viewport) },
                                      shellHasTerminal: shellHasTerminal)
        if let ran { history.record(ran) }
        watchLine()
        if promptLine.anchor == nil { showSuggestion(nil) }
        if promptLine.pending { settleWhenQuiet() }
    }

    /// Output matters while a line is typed, or while keys wait for the shell to show its prompt.
    private func watchLine() {
        suggestionSignal.watch(promptLine.anchor != nil || promptLine.pending)
    }

    /// Reads the line at the prompt and shows the rest of the newest command that begins with it.
    func refreshSuggestion() {
        suggestionSignal.dequeued()
        guard suggestsCommands, promptLine.anchor != nil else {
            if promptLine.pending { settleWhenQuiet() }
            showSuggestion(nil)
            return
        }
        // Scrolled back into the history, the prompt isn't where the view is.
        guard Self.suggestionsEnabled, !isHidden, shellHasTerminal(), let snapshot = terminalContentSnapshot(region: .viewport),
              snapshot.rows.first?.absoluteRow == snapshot.liveTopRow else {
            showSuggestion(nil)
            return
        }
        switch promptLine.read(snapshot) {
        case .stale:
            promptLine.lose()
            watchLine()
            showSuggestion(nil)
        case .elsewhere:
            showSuggestion(nil)
        case .line(let input):
            guard input.room > 0, let rest = history.completion(of: input.text) else {
                showSuggestion(nil)
                return
            }
            showSuggestion((rest, input.row - snapshot.liveTopRow, input.column), room: input.room)
        }
    }

    private var settling = false

    /// Finds where the line starts once the shell has the terminal and no output came for a
    /// moment: its prompt and the echo of what was typed are on the screen by then.
    private func settleWhenQuiet() {
        guard !settling else { return }
        settling = true
        let generation = outputGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            guard let self else { return }
            settling = false
            guard suggestsCommands, promptLine.anchor == nil, promptLine.pending, shellHasTerminal() else { return }
            guard outputGeneration == generation else { return settleWhenQuiet() }
            guard let snapshot = terminalContentSnapshot(region: .viewport) else { return }
            promptLine.settle(snapshot, generation: generation)
            watchLine()
            if promptLine.anchor != nil { refreshSuggestion() }
        }
    }

    private func showSuggestion(_ suggestion: (text: String, row: Int, column: Int)?, room: Int = 0) {
        guard let suggestion, let cell = cellSize() else {
            shown = nil
            ghost.isHidden = true
            return
        }
        shown = suggestion
        ghost.cell = cell
        ghost.text = suggestion.text
        ghost.frame = NSRect(x: CGFloat(suggestion.column) * cell.width,
                             y: bounds.height - CGFloat(suggestion.row + 1) * cell.height,
                             width: CGFloat(room) * cell.width, height: cell.height)
        ghost.isHidden = false
    }

    /// The size of a cell, the way SwiftTerm measures it: the advance of "W" on the pixel grid,
    /// and the rows' share of the height the terminal asks for.
    private func cellSize() -> NSSize? {
        guard let rows = terminalInputStateSnapshot()?.dimensions.rows, rows > 0 else { return nil }
        var characters: [UniChar] = [0x57]
        var glyphs: [CGGlyph] = [0]
        let advance = CTFontGetGlyphsForCharacters(font, &characters, &glyphs, 1)
            ? font.advancement(forGlyph: NSGlyph(glyphs[0])).width : font.maximumAdvancement.width
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let size = NSSize(width: max(1, (advance * scale).rounded() / scale), height: getOptimalFrameSize().height / CGFloat(rows))
        return size.height > 0 ? size : nil
    }

    /// Tab with a suggestion on screen types the rest of it. Read again first, so only what is
    /// shown goes in; while the shell hasn't answered the last key yet, Tab goes to the shell.
    func acceptSuggestion() -> Bool {
        guard let before = shown, inputGeneration != outputGeneration else { return false }
        refreshSuggestion()
        guard let now = shown, now.text == before.text else { return false }
        showSuggestion(nil)
        input(now.text)
        return true
    }

    override func scrolled(source: TerminalView, position: Double) {
        super.scrolled(source: source, position: position)
        if promptLine.anchor != nil { refreshSuggestion() }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard promptLine.anchor != nil else { return }
        showSuggestion(nil)
        // SwiftTerm applies the new size on its next frame.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.refreshSuggestion() }
    }

    /// SwiftTerm adds the caret again as the cursor shows; the suggestion stays above it.
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        if subview !== ghost, subview.frame == caretFrame, ghost.superview === self {
            addSubview(ghost, positioned: .above, relativeTo: subview)
        }
    }

    /// Closed sessions whose shell is still exiting. Released at once, the view stops reading
    /// the PTY but keeps it open until the shell is reaped, and a shell that prints on its way
    /// out (an agent's goodbye, a TUI restoring the screen) then waits forever for that output
    /// to drain: a stuck shell, PTY and thread per close.
    private static var exiting: Set<TermView> = []

    /// Keeps the view reading until its shell exits, or for 30 s at most.
    func keepUntilExit() {
        Self.exiting.insert(self)
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in self?.releaseAfterExit() }
    }

    fileprivate func releaseAfterExit() {
        if Thread.isMainThread { Self.exiting.remove(self) } else { DispatchQueue.main.async { Self.exiting.remove(self) } }
    }

    fileprivate func emit(_ event: TermEvent) {
        if Thread.isMainThread {
            onEvent?(event)
        } else {
            DispatchQueue.main.async { self.onEvent?(event) }
        }
    }

    /// ⌘-click: file paths go to the preview panel, folders (app bundles too) are shown in
    /// Finder rather than opened, web addresses go to the session's browser, and everything
    /// else (mail, other apps' links) goes to the system.
    override func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        if let path = Self.filePath(from: link) {
            emit(.openPath(path))
        } else if let folder = Self.filePath(from: link, folders: true) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder)])
        } else if let url = Self.webURL(from: link) {
            emit(.openLink(url))
        } else {
            super.requestOpenLink(source: source, link: link, params: params)
        }
    }

    /// The address when a link is one a browser shows: http or https, nothing else.
    nonisolated static func webURL(from link: String) -> URL? {
        guard let url = URL(string: link.trimmingCharacters(in: .whitespaces)), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.host?.isEmpty == false else { return nil }
        return url
    }

    nonisolated static func filePath(from link: String, folders: Bool = false) -> String? {
        var raw = link.trimmingCharacters(in: .whitespaces)
        if raw.hasPrefix("file://"), let url = URL(string: raw) { raw = url.path }
        guard raw.hasPrefix("/") || raw.hasPrefix("~") else { return nil }
        // Drop trailing punctuation Claude's prose leaves on paths.
        while let last = raw.last, ".,:;)]}'\"".contains(last) { raw.removeLast() }
        var path = (raw as NSString).expandingTildeInPath
        // "Foo.swift:12" and "Foo.swift:12:4", as compilers and agents print locations.
        if !FileManager.default.fileExists(atPath: path),
           let location = path.range(of: #":[0-9]+(:[0-9]+)?\z"#, options: .regularExpression) {
            path = String(path[..<location.lowerBound])
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue == folders else { return nil }
        return path
    }

    // MARK: Keys

    /// What a ⌘ key does in the focused terminal on top of SwiftTerm's own handling.
    enum CommandKey: Equatable {
        /// Raw bytes for the program, the shell's own line-editing control keys.
        case send([UInt8])
        case find(NSFindPanelAction)
    }

    /// ⌘⌫, ⌘← and ⌘→ edit the shell's line (^U, ^A, ^E); ⌘F, ⌘G and ⇧⌘G search the
    /// scrollback. Any other modifier added leaves the key alone.
    nonisolated static func commandKey(_ characters: String?, _ flags: NSEvent.ModifierFlags) -> CommandKey? {
        switch (flags.intersection([.command, .option, .control, .shift]), characters?.lowercased()) {
        case (.command, "\u{7f}"): .send([0x15])
        case (.command, String(UnicodeScalar(NSLeftArrowFunctionKey)!)): .send([0x01])
        case (.command, String(UnicodeScalar(NSRightArrowFunctionKey)!)): .send([0x05])
        case (.command, "f"): .find(.showFindPanel)
        case (.command, "g"): .find(.next)
        case ([.command, .shift], "g"): .find(.previous)
        default: nil
        }
    }

    /// Takes a ⌘ key for the focused terminal before the menu sees it, so the keys work in Kitty
    /// keyboard mode too. Called from the app's key monitor: SwiftTerm doesn't let a subclass
    /// override its key handling. The find keys also work while the find bar has focus, the
    /// editing keys only while the terminal itself does, so text fields keep ⌘⌫ and ⌘←.
    ///
    /// Also Tab, which types the suggestion at a shell's prompt when one shows, and every other
    /// key on its way to the terminal, noted for the line being typed. `firstResponder` is for
    /// tests, whose events have no window.
    static func handle(_ event: NSEvent, firstResponder: NSResponder? = nil) -> Bool {
        let firstResponder = firstResponder ?? event.window?.firstResponder
        let key = commandKey(event.charactersIgnoringModifiers, event.modifierFlags)
        if let view = firstResponder as? TermView, view.suggestsCommands {
            if event.charactersIgnoringModifiers == "\t", event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
               !view.hasMarkedText(), view.acceptSuggestion() {
                return true
            }
            // ⌘ keys go to the menu, not the terminal; the ones that edit the line are sent below.
            if key == nil, !event.modifierFlags.contains(.command) { view.noteKey(event) }
        }
        guard let key,
              let responder = firstResponder as? NSView,
              let view = sequence(first: responder, next: \.superview).first(where: { $0 is TermView }) as? TermView else {
            return false
        }
        switch key {
        case .send(let bytes):
            guard responder === view else { return false }
            view.input(bytes)
        case .find(let action):
            let item = NSMenuItem()
            item.tag = Int(action.rawValue)
            view.performFindPanelAction(item)
        }
        return true
    }

    /// Empties the screen and the scrollback, then sends ^L so the shell or agent redraws.
    /// The erase is fed to the terminal, not the program, which may not know ^L.
    func clearHistory() {
        // Noted before the screen goes, while the line at the prompt can still be read.
        noteInput([0x0c])
        feed(text: "\u{1b}[H\u{1b}[2J")
        clearScrollback()
        send([0x0c])
    }

    // MARK: Images and files

    /// ⌘V with files or an image on the clipboard pastes their paths, which Claude Code and
    /// Codex read as attachments. Text pastes as before; an image only wins when there is no text.
    override func paste(_ sender: Any) {
        let board = NSPasteboard.general
        do {
            if let text = try Self.attachmentText(from: board) {
                paste(text)
            } else {
                super.paste(sender)
            }
        } catch {
            NSSound.beep()
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let board = sender.draggingPasteboard
        let readable = board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            || board.canReadObject(forClasses: [NSImage.self, NSFilePromiseReceiver.self], options: nil)
        return readable && sender.draggingSourceOperationMask.contains(.copy) ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let board = sender.draggingPasteboard
        do {
            // Photos and browsers hand over a promise of the file, not the file itself.
            if !board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]),
               let promises = board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver], !promises.isEmpty {
                window?.makeFirstResponder(self)
                try receive(promises)
                return true
            }
            guard let text = try Self.attachmentText(from: board, preferText: false) else { return false }
            window?.makeFirstResponder(self)
            paste(text)
            return true
        } catch {
            NSSound.beep()
            return false
        }
    }

    /// Pastes each promised file's path as it arrives, in a folder of its own so names can't collide.
    private func receive(_ promises: [NSFilePromiseReceiver]) throws {
        let dir = Self.attachmentDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for promise in promises {
            promise.receivePromisedFiles(atDestination: dir, options: [:], operationQueue: .main) { [weak self] url, error in
                if error == nil {
                    self?.paste(Self.shellEscaped([url]) + " ")
                } else {
                    NSSound.beep()
                }
            }
        }
    }

    /// Preserve ordinary text pastes; file URLs and image-only clipboard contents become paths.
    static func attachmentText(from board: NSPasteboard, preferText: Bool = true,
                               directory: URL? = nil) throws -> String? {
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return shellEscaped(urls) + " "
        }
        if preferText, board.string(forType: .string) != nil { return nil }
        guard let image = NSImage(pasteboard: board) else { return nil }
        return shellEscaped([try save(image, directory: directory)]) + " "
    }

    /// Paths the way a shell, Claude Code and Codex read them: spaces and specials escaped.
    /// Control characters become $'\xNN', so a newline in a name can't end the command.
    nonisolated static func shellEscaped(_ urls: [URL]) -> String {
        urls.map { url in
            url.path.unicodeScalars.map { ch in
                if ch.value < 0x20 || ch.value == 0x7f { return String(format: "$'\\x%02x'", ch.value) }
                return " '\"()[]{}&;|<>$`\\*?#~!".unicodeScalars.contains(ch) ? "\\\(ch)" : String(ch)
            }.joined()
        }.joined(separator: " ")
    }

    private static var attachmentDirectory: URL {
        URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("omux-paste", isDirectory: true)
    }

    /// Saves a pasted image as PNG under the temporary folder, like the browser's picks.
    private static func save(_ image: NSImage, directory: URL?) throws -> URL {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let dir = directory ?? attachmentDirectory
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("image-\(UUID().uuidString).png")
        try png.write(to: url, options: .atomic)
        return url
    }

    /// Types text into the session as a paste, so newlines don't submit it early.
    func paste(_ text: String) {
        if terminalInputStateSnapshot()?.bracketedPasteMode == true {
            input(Self.bracketedPaste(text))
        } else {
            input(text)
        }
    }

    /// Without ESC, text from a file name or a log can't end the paste with its own
    /// ESC[201~ and have the lines after it typed and submitted.
    nonisolated static func bracketedPaste(_ text: String) -> String {
        "\u{1b}[200~" + text.replacingOccurrences(of: "\u{1b}", with: "") + "\u{1b}[201~"
    }

    /// The main buffer's text, scrollback included. Read it here on the main actor;
    /// the parsers below are safe to run on the copy from any thread.
    func scrollbackText() -> String {
        String(data: getBufferAsData(kind: .normal), encoding: .utf8) ?? ""
    }

    /// A desktop notification in an OSC payload: `OSC 9 ; body` (iTerm2) or
    /// `OSC 777 ; notify ; title ; body` (Ghostty, rxvt). Claude Code sends these when its
    /// notification channel is `iterm2` or `ghostty`, for itself and for its plugins.
    nonisolated static func notification(code: Int, payload: [UInt8]) -> (title: String?, body: String)? {
        guard let text = String(bytes: payload, encoding: .utf8) else { return nil }
        switch code {
        case 9:
            // A number first is a ConEmu command, like 9;4 progress, not a message.
            guard !text.isEmpty, text.range(of: #"^\d+(;|$)"#, options: .regularExpression) == nil else { return nil }
            return (nil, text)
        case 777:
            let parts = text.split(separator: ";", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, parts[0] == "notify", !parts[2].isEmpty else { return nil }
            return (parts[1].isEmpty ? nil : String(parts[1]), String(parts[2]))
        default:
            return nil
        }
    }

    /// Local server URLs (localhost, 127.0.0.1, …) in `text`, oldest first.
    nonisolated static func mentionedLocalURLs(in text: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: #"https?://(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1\])(?::\d+)?(?:/[^\s'"<>)\]]*)?"#)
        var result: [String] = []
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            var url = String(text[range])
            while let last = url.last, ".,:;".contains(last) { url.removeLast() }
            result.removeAll { $0 == url }
            result.append(url)
        }
        return result
    }

    /// File paths that appear in `text` and still exist, oldest first.
    nonisolated static func mentionedPaths(in text: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: #"(?<![\w])(?:~|/)[\w.+@%~/-]+"#)
        var seen = Set<String>()
        var result: [String] = []
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text), let path = Self.filePath(from: String(text[range])) else { continue }
            if seen.insert(path).inserted { result.append(path) } else if let i = result.firstIndex(of: path) {
                result.remove(at: i); result.append(path)
            }
        }
        return result
    }

    override nonisolated func bell(source: Terminal) {
        super.bell(source: source)
        DispatchQueue.main.async {
            NSSound.beep()
            self.onEvent?(.bell)
        }
    }
}

/// Hosts the long-lived TermView for the selected tab. Terminal views are owned by
/// the Store so switching tabs reparents a view instead of recreating the session.
struct TerminalHost: NSViewRepresentable {
    let termView: TermView
    let theme: Theme
    /// Called on a click anywhere in the terminal, before the terminal handles it.
    var onClick: (() -> Void)? = nil
    /// A session dragged over the terminal: the edge it would land on, or nil when it leaves.
    var onDragEdge: ((Edge?) -> Void)? = nil
    /// A session dropped on the terminal, with the edge it landed on.
    var onDropSession: ((UUID, Edge) -> Void)? = nil

    final class Coordinator { var currentID: UUID? }

    /// Notices clicks on the way to the terminal without taking them, and takes sessions
    /// dragged from the sidebar or another pane (AppKit drags, which SwiftUI's own drop
    /// targets don't receive from a List).
    final class Container: NSView {
        var onClick: (() -> Void)?
        var onDragEdge: ((Edge?) -> Void)?
        var onDropSession: ((UUID, Edge) -> Void)?

        override init(frame: NSRect) {
            super.init(frame: frame)
            registerForDraggedTypes([.string])
        }

        required init?(coder: NSCoder) { fatalError("not supported") }

        override func hitTest(_ point: NSPoint) -> NSView? {
            let view = super.hitTest(point)
            if view != nil, let event = NSApp.currentEvent, event.type == .leftMouseDown || event.type == .rightMouseDown,
               let onClick {
                DispatchQueue.main.async(execute: onClick)
            }
            return view
        }

        private func session(in info: NSDraggingInfo) -> UUID? {
            info.draggingPasteboard.string(forType: .string).flatMap(UUID.init(uuidString:))
        }

        /// The edge nearest to the point, as a share of each side; flipped so top is top.
        private func edge(for info: NSDraggingInfo) -> Edge {
            let p = convert(info.draggingLocation, from: nil)
            let size = bounds.size
            guard size.width > 0, size.height > 0 else { return .trailing }
            let y = isFlipped ? p.y : size.height - p.y
            let shares: [(Edge, CGFloat)] = [(.leading, p.x / size.width), (.trailing, 1 - p.x / size.width),
                                             (.top, y / size.height), (.bottom, 1 - y / size.height)]
            return shares.min(by: { $0.1 < $1.1 })?.0 ?? .trailing
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard session(in: sender) != nil else { return [] }
            onDragEdge?(edge(for: sender))
            return .move
        }

        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard session(in: sender) != nil else { return [] }
            onDragEdge?(edge(for: sender))
            return .move
        }

        override func draggingExited(_ sender: NSDraggingInfo?) { onDragEdge?(nil) }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            let landing = edge(for: sender)
            onDragEdge?(nil)
            guard let id = session(in: sender) else { return false }
            onDropSession?(id, landing)
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> Container {
        let container = Container()
        container.wantsLayer = true
        return container
    }

    func updateNSView(_ container: Container, context: Context) {
        container.onClick = onClick
        container.onDragEdge = onDragEdge
        container.onDropSession = onDropSession
        container.layer?.backgroundColor = theme.background.cgColor
        // Under a transcript the terminal keeps its size and screen but doesn't draw.
        let visible = context.environment.terminalVisible
        if termView.isHidden == visible { termView.isHidden = !visible }
        guard context.coordinator.currentID != termView.tabID || termView.superview !== container else { return }
        context.coordinator.currentID = termView.tabID
        container.subviews.forEach { $0.removeFromSuperview() }
        termView.frame = container.bounds
        termView.autoresizingMask = [.width, .height]
        container.addSubview(termView)
        if visible {
            DispatchQueue.main.async {
                termView.window?.makeFirstResponder(termView)
            }
        }
    }
}

/// What a view last read the screen at, in a box so that remembering it doesn't redraw the view.
final class ScreenReadMemo<Key: Equatable> {
    var key: Key?

    /// Remembers `key`; false when the last read was already at it, so there's nothing new to read.
    func changed(to key: Key) -> Bool {
        if self.key == key { return false }
        self.key = key
        return true
    }
}
