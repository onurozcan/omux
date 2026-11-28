import AppKit
import Foundation
import SwiftTerm

// Suggestions at a shell's prompt, as in fish or Warp: the rest of a command from the history
// shows in grey after what has been typed, and Tab types it. The shell is not asked for
// anything; what has been typed is read off the screen.

/// The commands to suggest from: those run in omux since it started, then the shell's history file.
@MainActor
final class CommandHistory {
    static let shared: CommandHistory = {
        let env = ProcessInfo.processInfo.environment
        return CommandHistory(file: historyFile(shell: env["SHELL"] ?? "/bin/zsh", environment: env, home: NSHomeDirectory()))
    }()

    enum Format: Equatable { case zsh, bash, fish }

    /// The shell's history file; nil reads none.
    private let file: (url: URL, format: Format)?

    /// Run at a prompt in omux since launch, newest first. Kept in memory only.
    private var entered: [String] = []
    /// The history file's commands, newest first.
    private var saved: [String] = []
    private var stamp: Stamp?
    private var checked = Date.distantPast
    private var loading = false

    private struct Stamp: Equatable {
        let modified: Date
        let size: Int
    }

    /// The most a history file gives; the newest are kept.
    nonisolated static let limit = 50_000

    init(file: (url: URL, format: Format)?) {
        self.file = file
    }

    /// The rest of the newest command that begins with `text`, or nil.
    func completion(of text: String) -> String? {
        reloadIfChanged()
        return Self.completion(of: text, in: entered) ?? Self.completion(of: text, in: saved)
    }

    /// A command just run at a prompt, suggested from now on even before the shell writes its
    /// history file, which zsh by default only does when it exits. A command that starts with a
    /// space is left out, as shells leave it out of their history.
    func record(_ command: String) {
        guard !command.hasPrefix(" "), let command = Self.cleaned(command) else { return }
        entered.removeAll { $0 == command }
        entered.insert(command, at: 0)
        if entered.count > 1_000 { entered.removeLast() }
    }

    /// Reads the history file when it changed since it was last read; at most every two seconds.
    func reloadIfChanged() {
        guard let file, !loading, Date().timeIntervalSince(checked) > 2 else { return }
        checked = Date()
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.url.path)
        let current = (attributes?[.modificationDate] as? Date).map { Stamp(modified: $0, size: (attributes?[.size] as? Int) ?? 0) }
        guard current != stamp else { return }
        stamp = current
        loading = true
        DispatchQueue.global(qos: .utility).async {
            let commands = (try? Data(contentsOf: file.url)).map { Self.commands(in: $0, format: file.format) } ?? []
            DispatchQueue.main.async {
                self.saved = commands
                self.loading = false
            }
        }
    }

    /// Where the shell keeps its history when its startup files don't move it.
    nonisolated static func historyFile(shell: String, environment: [String: String], home: String) -> (url: URL, format: Format)? {
        let custom = environment["HISTFILE"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        switch (shell as NSString).lastPathComponent {
        case "zsh":
            return (custom ?? URL(fileURLWithPath: environment["ZDOTDIR"] ?? home).appendingPathComponent(".zsh_history"), .zsh)
        case "bash":
            return (custom ?? URL(fileURLWithPath: home).appendingPathComponent(".bash_history"), .bash)
        case "fish":
            let data = environment["XDG_DATA_HOME"] ?? (home as NSString).appendingPathComponent(".local/share")
            return (URL(fileURLWithPath: data).appendingPathComponent("fish/fish_history"), .fish)
        default:
            return nil
        }
    }

    /// The rest of the first command in `commands` that begins with `text` and is longer.
    nonisolated static func completion(of text: String, in commands: [String]) -> String? {
        guard text.contains(where: { !$0.isWhitespace }) else { return nil }
        for command in commands where command.hasPrefix(text) && command != text {
            return String(command.dropFirst(text.count))
        }
        return nil
    }

    /// A history file's commands, newest first, each once. Commands of more than one line and
    /// commands with control characters are left out: typed in, they would do more than show.
    nonisolated static func commands(in data: Data, format: Format) -> [String] {
        let lines: [String]
        switch format {
        case .zsh: lines = zshCommands(String(decoding: unmetafied(data), as: UTF8.self))
        case .bash: lines = bashCommands(String(decoding: data, as: UTF8.self))
        case .fish: lines = fishCommands(String(decoding: data, as: UTF8.self))
        }
        var seen = Set<String>()
        var result: [String] = []
        for line in lines.reversed() {
            guard let command = cleaned(line), seen.insert(command).inserted else { continue }
            result.append(command)
            if result.count == limit { break }
        }
        return result
    }

    /// zsh writes bytes 0x83–0xA2 (and NUL) as 0x83 followed by the byte XOR 0x20, so "ş"
    /// (C5 9F) is saved as C5 83 BF. Undone before the file is read as UTF-8.
    nonisolated static func unmetafied(_ data: Data) -> Data {
        guard data.contains(0x83) else { return data }
        var out = Data(capacity: data.count)
        var meta = false
        for byte in data {
            if meta {
                out.append(byte ^ 0x20)
                meta = false
            } else if byte == 0x83 {
                meta = true
            } else {
                out.append(byte)
            }
        }
        return out
    }

    /// `cmd` or, with EXTENDED_HISTORY, `: <start>:<elapsed>;cmd`. A line ending in a backslash
    /// goes on in the next one: a command of several lines.
    private nonisolated static func zshCommands(_ text: String) -> [String] {
        var result: [String] = []
        var pending: String?
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = raw
            if pending == nil, let command = extendedCommand(line) { line = command }
            if line.hasSuffix("\\") {
                pending = (pending ?? "") + line.dropLast() + "\n"
                continue
            }
            result.append((pending ?? "") + line)
            pending = nil
        }
        return result
    }

    /// The command of an extended history line, `: 1700000000:0;git status`.
    private nonisolated static func extendedCommand(_ line: Substring) -> Substring? {
        guard line.hasPrefix(": ") else { return nil }
        let rest = line.dropFirst(2)
        guard let colon = rest.firstIndex(of: ":"), let semicolon = rest[colon...].firstIndex(of: ";"),
              !rest[..<colon].isEmpty, rest[..<colon].allSatisfy(\.isNumber),
              rest[rest.index(after: colon)..<semicolon].allSatisfy(\.isNumber) else { return nil }
        return rest[rest.index(after: semicolon)...]
    }

    /// One command a line; with HISTTIMEFORMAT set, each comes after a `#<time>` line.
    private nonisolated static func bashCommands(_ text: String) -> [String] {
        text.split(separator: "\n").compactMap { line in
            if line.hasPrefix("#"), line.count > 1, line.dropFirst().allSatisfy(\.isNumber) { return nil }
            return String(line)
        }
    }

    /// `- cmd: git status`, with backslashes and newlines escaped.
    private nonisolated static func fishCommands(_ text: String) -> [String] {
        text.split(separator: "\n").compactMap { line in
            guard line.hasPrefix("- cmd: ") else { return nil }
            var result = ""
            var escaped = false
            for character in line.dropFirst(7) {
                if escaped {
                    result += character == "n" ? "\n" : character == "\\" ? "\\" : "\\\(character)"
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else {
                    result.append(character)
                }
            }
            return result
        }
    }

    /// The command without surrounding spaces, or nil when it is empty or holds a control character.
    nonisolated static func cleaned(_ command: String) -> String? {
        let trimmed = command.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.unicodeScalars.contains(where: { $0.value < 0x20 || (0x7f...0x9f).contains($0.value) }) else { return nil }
        return trimmed
    }
}

/// Where the line being typed at the shell's prompt starts. The shell doesn't say, so it is
/// learned from the keys sent to it. The keys typed after Return or ⌃C are kept as they go; once
/// the shell has the terminal and the screen has settled, the line starts where the screen shows
/// them, after the prompt, and from then on it is what lies between there and the cursor.
struct PromptLine: Equatable {
    struct Anchor: Equatable {
        /// Scroll-invariant row and column of the line's first cell.
        var row: Int
        var column: Int
        /// The row's text before it: the prompt. A different one means the screen moved on.
        var prompt: String
    }

    /// What has been typed, read off the screen.
    struct Input: Equatable {
        var text: String
        /// The cursor, scroll-invariant.
        var row: Int
        var column: Int
        /// Blank cells from the cursor on, to the end of the row or to a cell before whatever is
        /// further along it (a right prompt). 0 when the cursor isn't at the end of the line.
        var room: Int
    }

    enum Reading: Equatable {
        case line(Input)
        /// The cursor isn't on the line: a search, a menu, or the view is somewhere else.
        case elsewhere
        /// The prompt is no longer where it was: the screen was cleared, resized or redrawn.
        case stale
    }

    private(set) var anchor: Anchor?
    /// The line's start can't be known again until the next Return or ⌃C.
    private(set) var lost = false
    /// Keys were sent since the last line ended and the line's start isn't known yet.
    private(set) var pending = false
    /// What those keys typed. The shell shows it after its prompt, unless a program took it.
    private(set) var typeahead = ""
    /// The output generation when the last line ended; the prompt comes after it.
    private var endedAt: UInt64?

    private static let pasteStart: [UInt8] = [0x1b, 0x5b, 0x32, 0x30, 0x30, 0x7e]
    private static let pasteEnd: [UInt8] = [0x1b, 0x5b, 0x32, 0x30, 0x31, 0x7e]

    /// Takes note of input about to go to the terminal. `screen` is the screen before it arrives,
    /// `generation` counts the output so far. Returns the line when the input runs it: a lone
    /// Return with the cursor at the line's end.
    mutating func willSend(_ bytes: [UInt8], generation: UInt64, screen: () -> TerminalContentSnapshot?,
                           shellHasTerminal: () -> Bool) -> String? {
        // A bracketed paste with newlines in it is typed into the line, not run.
        let pasted = bytes.starts(with: Self.pasteStart)
        // ⌃D to a program is the end of its input, which ends most of them.
        let ends = !pasted && bytes.contains { $0 == 0x0d || $0 == 0x0a || $0 == 0x03 }
            || (anchor == nil && bytes == [0x04] && !shellHasTerminal())
        if ends {
            var ran: String?
            if bytes == [0x0d], anchor != nil, let snapshot = screen(), case .line(let input) = read(snapshot), input.room > 0 {
                ran = input.text
            }
            self = PromptLine()
            endedAt = generation
            return ran
        }
        if lost { return nil }
        if !pasted, bytes.contains(0x0c) {
            // ⌃L draws the prompt again at the top, with the line after it.
            if anchor != nil {
                if isEmpty(screen()) {
                    anchor = nil
                    endedAt = generation
                } else {
                    lose()
                }
            }
            return nil
        }
        guard anchor == nil else { return nil }
        pending = true
        if pasted {
            let text = Array(bytes.dropFirst(Self.pasteStart.count))
            type(text.suffix(Self.pasteEnd.count) == Self.pasteEnd[...] ? Array(text.dropLast(Self.pasteEnd.count)) : text)
        } else if bytes.first != 0x1b {
            // Not an arrow or another key's escape sequence: those a program takes.
            type(bytes)
        }
        return nil
    }

    /// Keeps the typeahead the way a line editor would: erasing keys take back what they erase.
    private mutating func type(_ bytes: [UInt8]) {
        for character in String(decoding: bytes, as: UTF8.self) {
            switch character {
            case "\u{7f}", "\u{8}":
                if !typeahead.isEmpty { typeahead.removeLast() }
            case "\u{15}":
                typeahead = ""
            case "\u{17}":
                while typeahead.last?.isWhitespace == true { typeahead.removeLast() }
                while let last = typeahead.last, !last.isWhitespace { typeahead.removeLast() }
            default:
                // Any other control key does something to the line that isn't followed here.
                if character.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) {
                    lose()
                    return
                }
                typeahead.append(character)
            }
        }
        if typeahead.count > 512 { lose() }
    }

    /// Finds the line's start, once output has come since the last line ended and the screen has
    /// settled with the shell in charge: before the typeahead where the screen shows it at the
    /// cursor, else at the cursor (a program took the keys).
    mutating func settle(_ snapshot: TerminalContentSnapshot, generation: UInt64) {
        guard anchor == nil, !lost, generation != endedAt, !snapshot.inputState.isAlternateBuffer,
              let cells = Self.row(snapshot.cursorRow, in: snapshot)?.cells else { return }
        let cursor = min(snapshot.cursorColumn, cells.count)
        var column = cursor
        // Shown in order, so the screen ends with a beginning of it if the echo is still coming.
        for count in stride(from: min(typeahead.count, cursor), through: 1, by: -1)
            where Self.text(cells[(cursor - count)..<cursor]) == String(typeahead.prefix(count)) {
            column = cursor - count
            break
        }
        anchor = Anchor(row: snapshot.cursorRow, column: column, prompt: Self.text(cells[..<column]))
        pending = false
        typeahead = ""
    }

    private func isEmpty(_ snapshot: TerminalContentSnapshot?) -> Bool {
        guard let snapshot, case .line(let input) = read(snapshot) else { return false }
        return input.text.isEmpty
    }

    /// Forgets the line's start until the next Return or ⌃C.
    mutating func lose() {
        anchor = nil
        lost = true
        pending = false
        typeahead = ""
    }

    /// What has been typed on the line, read from `snapshot`.
    func read(_ snapshot: TerminalContentSnapshot) -> Reading {
        guard let anchor, !snapshot.inputState.isAlternateBuffer,
              let first = Self.row(anchor.row, in: snapshot) else { return .elsewhere }
        guard first.cells.count >= anchor.column, Self.text(first.cells[..<anchor.column]) == anchor.prompt else { return .stale }
        let cursorRow = snapshot.cursorRow
        let cursorColumn = snapshot.cursorColumn
        guard cursorRow > anchor.row || (cursorRow == anchor.row && cursorColumn >= anchor.column) else { return .elsewhere }
        var typed = ""
        for number in anchor.row...cursorRow {
            guard let row = Self.row(number, in: snapshot) else { return .elsewhere }
            if number > anchor.row, !row.isWrapped { return .elsewhere }
            let start = number == anchor.row ? anchor.column : 0
            let end = number == cursorRow ? min(cursorColumn, row.cells.count) : row.cells.count
            guard start <= end else { return .elsewhere }
            typed += Self.text(row.cells[start..<end])
        }
        guard let cells = Self.row(cursorRow, in: snapshot)?.cells else { return .elsewhere }
        return .line(Input(text: typed, row: cursorRow, column: cursorColumn, room: Self.room(in: cells, from: cursorColumn)))
    }

    /// Blank cells from `column` on, leaving one blank before anything further along the row.
    /// None unless the cell at `column` and the one after it are blank.
    static func room(in cells: [TerminalCellSnapshot], from column: Int) -> Int {
        guard column >= 0, column < cells.count else { return 0 }
        var end = column
        while end < cells.count, isBlank(cells[end]) { end += 1 }
        if end == cells.count { return end - column }
        return end - column >= 2 ? end - column - 1 : 0
    }

    private static func row(_ number: Int, in snapshot: TerminalContentSnapshot) -> TerminalContentRowSnapshot? {
        guard let top = snapshot.rows.first?.absoluteRow else { return nil }
        let index = number - top
        return snapshot.rows.indices.contains(index) ? snapshot.rows[index] : nil
    }

    private static func isBlank(_ cell: TerminalCellSnapshot) -> Bool {
        cell.text.isEmpty || cell.text == " " || cell.text == "\u{0}"
    }

    /// The cells' text: unwritten cells as spaces, the second half of a wide character skipped.
    static func text(_ cells: ArraySlice<TerminalCellSnapshot>) -> String {
        var result = ""
        for cell in cells where cell.width != 0 {
            result += cell.text.isEmpty || cell.text == "\u{0}" ? " " : cell.text
        }
        return result
    }
}

/// The rest of a suggested command, drawn in grey from the cursor on, then a "tab" key cap
/// when there is room for it. Draws on the terminal's cell grid and takes no clicks.
final class SuggestionGhostView: NSView {
    var text = "" { didSet { needsDisplay = true } }
    var cell = NSSize(width: 1, height: 1) { didSet { needsDisplay = true } }
    var font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular) { didSet { needsDisplay = true } }
    var color = NSColor.secondaryLabelColor { didSet { needsDisplay = true } }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, cell.width > 0 else { return }
        context.textMatrix = .identity
        // The terminal's own baseline: see SwiftTerm's CellGeometry.baselineOffset.
        let descent = CTFontGetDescent(font)
        let leading = CTFontGetLeading(font)
        let natural = ceil(CTFontGetAscent(font) + descent + leading)
        let baseline = ceil(descent + leading) + floor(max(0, cell.height - natural) / 2)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let fits = Int(bounds.width / cell.width)
        var column = 0
        for character in text {
            guard column < fits else { break }
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(character), attributes: attributes))
            context.textPosition = CGPoint(x: CGFloat(column) * cell.width, y: baseline)
            CTLineDraw(line, context)
            column += 1
        }
        drawKeyCap(after: column, fits: column == text.count)
    }

    /// "tab" in a rounded box, a cell after the text, when the whole suggestion is on screen.
    private func drawKeyCap(after column: Int, fits: Bool) {
        guard fits else { return }
        let label = NSAttributedString(string: "tab", attributes: [
            .font: NSFont.systemFont(ofSize: max(8, font.pointSize - 3), weight: .medium),
            .foregroundColor: color,
        ])
        let size = label.size()
        let box = NSRect(x: CGFloat(column + 1) * cell.width, y: 0, width: ceil(size.width) + 8, height: min(cell.height - 2, ceil(size.height) + 2))
        guard box.maxX <= bounds.width else { return }
        let framed = box.offsetBy(dx: 0, dy: (cell.height - box.height) / 2)
        color.withAlphaComponent(color.alphaComponent * 0.8).setStroke()
        let path = NSBezierPath(roundedRect: framed.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
        path.lineWidth = 1
        path.stroke()
        label.draw(at: NSPoint(x: framed.minX + 4, y: framed.minY + (framed.height - size.height) / 2))
    }
}
