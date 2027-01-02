import Foundation
import OmuxCore
import SwiftTerm

/// Claude Code's prompt box as it stands on the screen: what is written between its two edges.
struct ClaudePromptBox: Equatable {
    /// What is typed, one row of the screen each.
    var rows: [String] = []
    /// It says `!`: what is sent runs in the shell.
    var isShell = false
    /// A long text shows only its end.
    var isCut = false
    /// Vim mode, ready to write. Out of it nothing on the screen says that this is vim mode.
    var isInserting = false

    var isEmpty: Bool { rows.allSatisfy(\.isEmpty) }

    init(rows: [String] = [], isShell: Bool = false, isCut: Bool = false, isInserting: Bool = false) {
        self.rows = rows; self.isShell = isShell; self.isCut = isCut; self.isInserting = isInserting
    }

    /// nil while something else is in its place. What Claude Code writes there itself is grey and
    /// not part of it: an example, "Press up to edit queued messages", a reply it suggests.
    init?(_ screen: [TerminalContentRowSnapshot]) {
        let lines = screen.map(\.text)
        guard let edges = Self.edges(lines) else { return nil }
        isCut = lines[edges.top].contains("↑")
        isShell = lines[edges.top + 1].hasPrefix("!")
        isInserting = lines[(edges.bottom + 1)...].contains { $0.contains("-- INSERT --") }
        // Behind the mark and a space, or as far in as that.
        let cells = screen[(edges.top + 1)..<edges.bottom].map { $0.cells.dropFirst(2) }
        let drawn = cells.joined().filter { !$0.text.allSatisfy { " \u{a0}\u{0}".contains($0) } }
        let typed = drawn.filter { !$0.attribute.style.contains(.dim) }
        // The cursor stands on a hint's first letter.
        if typed.count == 1, drawn.count > 1, typed[0].attribute.style.contains(.inverse) { return }
        rows = cells.map { row in
            let text = row.map { cell -> String in
                // The second half of a wide letter.
                if cell.width == 0 { return "" }
                return cell.attribute.style.contains(.dim) || cell.text.isEmpty || cell.text == "\u{0}" ? " " : cell.text
            }
            return text.joined().replacingOccurrences(of: "\u{a0}", with: " ").trimmingCharacters(in: .whitespaces)
        }
        // Where grey is a colour of its own.
        if rows.first?.hasPrefix("Press up to edit") == true { rows = [] }
    }

    /// The rows of its edges, the last two on the screen. The upper one can carry the session's
    /// name, or how much of a long text is above.
    static func edges(_ lines: [String]) -> (top: Int, bottom: Int)? {
        guard let bottom = lines.lastIndex(where: isEdge), let top = lines[..<bottom].lastIndex(where: isEdge), bottom - top > 1 else { return nil }
        let first = lines[top + 1].drop { $0 == " " }.first
        guard first.map({ "❯>!".contains($0) }) == true || lines[top].contains("↑") else { return nil }
        return (top, bottom)
    }

    static func isEdge(_ line: String) -> Bool {
        let line = line.trimmingCharacters(in: .whitespaces)
        return line.count > 10 && line.hasPrefix("───") && line.hasSuffix("─")
    }
}

/// Lines that came into a message from somewhere else: pasted into the box, out of a log or a
/// diff, or written by another agent. Claude Code tells Claude which part of a message was pasted,
/// and Claude takes that part less as the user's word, so omux keeps it apart from what was typed.
@MainActor
enum PastedText {
    private static var recent: Set<String> = [], older: Set<String> = []
    /// Lines nobody types, which can stand behind some words of the user's own.
    private static var long: [String] = []

    /// Claude Code takes a paste as typed up to here.
    nonisolated static func isLong(_ lines: some Collection<String>) -> Bool {
        lines.count > 3 || lines.reduce(0) { $0 + $1.count } > 800
    }

    static func remember(_ text: String) {
        let lines = ClaudeMessage.lines(of: text)
        guard isLong(lines) else { return }
        if recent.count > 10_000 { older = recent; recent = [] }
        for line in lines.map({ $0.trimmingCharacters(in: .whitespaces) }) where !line.isEmpty {
            if recent.insert(line).inserted, line.count > 200 { long = long.suffix(99) + [line] }
        }
    }

    static func contains(_ line: String) -> Bool {
        let line = line.trimmingCharacters(in: .whitespaces)
        return recent.contains(line) || older.contains(line) || line.count > 200 && long.contains { line.contains($0) }
    }
}

/// A message as it is typed into Claude Code's prompt box. In one paste all of it would count as
/// pasted, and a picture's path would stay a path.
struct ClaudeMessage: Equatable {
    enum Part: Equatable {
        case text(String)
        /// A picture's path on its own: Claude Code takes the picture.
        case picture(String)
        case pasted(String)
        case lineBreak
    }
    private(set) var parts: [Part] = []
    let isShell: Bool

    /// Longer than what someone types, and slow to type.
    private static let mostLines = 300, mostCharacters = 20_000
    /// Claude Code takes a longer piece as pasted.
    private static let piece = 700

    /// `local` is false for a session on another machine, whose files can't be looked at here.
    init(_ text: String, local: Bool = true, isPasted: (String) -> Bool) {
        isShell = text.hasPrefix("!")
        let lines = Self.lines(of: text)
        guard lines.count <= Self.mostLines, text.count <= Self.mostCharacters else { parts = Self.onePaste(text, local: local); return }
        var index = 0
        while index < lines.count {
            if index > 0 { parts.append(.lineBreak) }
            // Pasted lines that belong together, with the empty ones between them.
            var end = index, next = index
            while next < lines.count, isPasted(lines[next]) || end > index && lines[next].allSatisfy(\.isWhitespace) {
                if !lines[next].allSatisfy(\.isWhitespace) { end = next + 1 }
                next += 1
            }
            if end > index, PastedText.isLong(lines[index..<end]) {
                parts.append(.pasted(lines[index..<end].joined(separator: "\n")))
                index = end
            } else {
                parts += Self.typed(lines[index], local: local)
                index += 1
            }
        }
        // Behind an unfinished ":smile" or "@name" Return would take what Claude Code suggests for it.
        if let word = lines.last?.split(separator: " ").last, word.hasPrefix(":") || word.hasPrefix("@") { parts.append(.text(" ")) }
    }

    /// The whole message in one go, as it is sent when typing it didn't come out right. The
    /// pictures at its end still go as pictures.
    init(asOnePaste text: String, local: Bool = true) {
        isShell = text.hasPrefix("!")
        parts = Self.onePaste(text, local: local)
    }

    private static func onePaste(_ text: String, local: Bool) -> [Part] {
        var rest = lines(of: text).joined(separator: "\n"), pictures: [Part] = []
        while let last = TranscriptParser.imagePaths(in: rest, checked: local).last, let range = Range(last.range, in: rest), range.upperBound == rest.endIndex {
            pictures.insert(contentsOf: [.text(" "), .picture(last.path)], at: 0)
            rest = String(rest[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return rest.isEmpty ? Array(pictures.dropFirst()) : [.pasted(rest)] + pictures
    }

    static func lines(of text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
    }

    private static func typed(_ line: String, local: Bool) -> [Part] {
        var parts: [Part] = [], at = line.startIndex
        func write(_ text: Substring) {
            var text = text
            while !text.isEmpty { parts.append(.text(String(text.prefix(piece)))); text = text.dropFirst(piece) }
        }
        for (path, range) in TranscriptParser.imagePaths(in: line, checked: local) {
            guard let range = Range(range, in: line) else { continue }
            write(line[at..<range.lowerBound])
            parts.append(.picture(path))
            at = range.upperBound
        }
        write(line[at...])
        return parts
    }

    var hasPictures: Bool { parts.contains { if case .picture = $0 { true } else { false } } }

    /// Line by line, each in a paste of its own: what is in it can't act as keys.
    var keys: String {
        parts.map { part in
            switch part {
            case .text(let text), .picture(let text), .pasted(let text): TermView.bracketedPaste(text)
            case .lineBreak: "\n"
            }
        }.joined()
    }

    // MARK: On the screen

    /// Whether the box holds this message and nothing else, each of its lines on a row of its own.
    /// With `named` a picture may still stand there as its path.
    func isIn(_ box: ClaudePromptBox, named: Bool = false) -> Bool {
        guard box.isShell == isShell, !box.isEmpty else { return false }
        // Claude Code shows a long paste as a number.
        let numbered = Self.marked(box.rows.map(Self.bare).joined()).contains(Self.pasteMark)
        var expected = [""], paths: [String] = []
        for part in parts {
            switch part {
            case .text(let text): expected[expected.count - 1] += Self.bare(text)
            case .picture(let path): expected[expected.count - 1] += Self.pictureMark; paths.append(Self.bare(path))
            case .pasted where numbered: expected[expected.count - 1] += Self.pasteMark
            case .pasted(let text):
                let lines = Self.lines(of: text).map(Self.bare)
                expected[expected.count - 1] += lines[0]
                expected += lines.dropFirst()
            case .lineBreak: expected.append("")
            }
        }
        func plain(_ rows: String) -> String {
            var text = Self.marked(rows)
            if named { for path in paths { text = text.replacingOccurrences(of: path, with: Self.pictureMark) } }
            return Self.letters(text)
        }
        let whole = expected.map(Self.letters)
        // Without a letter to go by, as in "?" or "👍".
        guard whole.contains(where: { !$0.isEmpty }) else { return expected.joined() == Self.bare(box.rows.joined()) }
        var rows = box.rows.map(Self.bare).filter { !plain($0).isEmpty }[...]
        for line in whole.reversed() where !line.isEmpty {
            var text = ""
            while plain(text) != line {
                guard let row = rows.popLast() else { return box.isCut && (text.isEmpty || line.hasSuffix(plain(text))) }
                text = row + text
                // A mark broken over two rows is longer than it is as one.
                guard plain(text).count <= line.count + 24 else { return false }
            }
        }
        return rows.isEmpty
    }

    private static let pictureMark = "\u{e001}", pasteMark = "\u{e002}"

    /// Without spaces: where a row breaks isn't part of the text.
    private static func bare(_ text: String) -> String { String(text.filter { !$0.isWhitespace }) }

    /// "[Image #2]" and "[Pasted text #1 +4 lines]", as they are without spaces, each as one mark.
    private static func marked(_ text: String) -> String {
        guard text.contains("[") else { return text }
        return text.replacingOccurrences(of: #"\[Image#\d+\]"#, with: pictureMark, options: .regularExpression)
            .replacingOccurrences(of: #"\[Pastedtext#\d+[^\]]*\]"#, with: pasteMark, options: .regularExpression)
    }

    /// Punctuation, symbols and accents can be drawn in another way than they were written.
    private static func letters(_ text: String) -> String {
        var letters = String.UnicodeScalarView()
        for scalar in text.decomposedStringWithCanonicalMapping.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber, .letterNumber, .otherNumber, .privateUse:
                letters.append(scalar)
            default: continue
            }
        }
        return String(letters)
    }
}

/// The terminal as far as typing needs it.
@MainActor
protocol PromptTerminal: AnyObject {
    var promptBox: ClaudePromptBox? { get }
    /// Seen in vim mode, which it starts in ready to write.
    var usesVim: Bool { get set }
    /// "/mcp reconnect" is at work and stands where the prompt box was.
    var isReconnecting: Bool { get }
    func press(_ keys: String)
}

extension TermView: PromptTerminal {
    var promptBox: ClaudePromptBox? {
        let now = outputGeneration
        if let promptRead, promptRead.at == now { return promptRead.box }
        let box = terminalContentSnapshot(region: .history(maximumScrollbackRows: 0)).flatMap { ClaudePromptBox($0.rows) }
        promptRead = (now, box)
        return box
    }

    var isReconnecting: Bool {
        promptBox == nil && lastLines(12).contains { $0.contains("Reconnecting ") && $0.trimmingCharacters(in: .whitespaces).hasSuffix("…") }
    }

    func press(_ keys: String) { send(txt: keys) }
}

/// Types a message into Claude Code and sends it, with a look at the prompt box before and after
/// each step: nothing is glued to what stands there, and Return only goes to what was meant.
@MainActor
enum ClaudeTyping {
    enum Outcome: Equatable {
        case sent
        /// Something else is written in the box and stays there. The message wasn't sent.
        case occupied
        /// A question came up, or the terminal is gone. The message can stand in the box.
        case interrupted
        /// The turn was stopped meanwhile, and the message with it.
        case stopped
    }

    /// `left` is what omux typed there before; it can go, while what the user wrote there is put
    /// aside with ⌃S, and Claude Code brings it back after this message. `goesOn` turns false when
    /// it is called off, `submitting` comes right before Return, and `taken` says that Claude Code
    /// has confirmed the message. With `blindly` off nothing is typed where no prompt box can be
    /// seen, and nothing is sent that doesn't stand in it.
    static func send(_ text: String, local: Bool = true, to terminal: any PromptTerminal, left: ClaudeMessage? = nil, blindly: Bool = true,
                     isPasted: (String) -> Bool = PastedText.contains, goesOn: () -> Bool,
                     submitting: (ClaudeMessage) -> Void, taken: () -> Bool = { false }) async -> Outcome {
        var message = ClaudeMessage(text, local: local, isPasted: isPasted)
        func stands(named: Bool = true) -> Bool { terminal.promptBox.map { message.isIn($0, named: named) } == true }
        // What is typed while a server connects is lost: Claude Code has no prompt box then.
        if terminal.isReconnecting { _ = await wait(60, until: { !terminal.isReconnecting || !goesOn() }) }
        if await !wait(0.5, until: { terminal.promptBox != nil || !goesOn() }) {
            guard blindly else { return .interrupted }
            // A prompt that can't be read: all of it at once, and Return a beat later.
            message = ClaudeMessage(asOnePaste: text, local: local)
            terminal.press(message.keys)
            try? await Task.sleep(for: .milliseconds(150))
        } else if goesOn(), !stands() {
            guard await makeRoom(in: terminal, left: left) else { return goesOn() ? .occupied : .interrupted }
            guard goesOn(), blindly || terminal.promptBox != nil else { return .interrupted }
            terminal.press(message.keys)
            // A picture takes a moment to be read.
            var there = await wait(message.hasPictures ? 3 : 1.5, until: { stands(named: false) || !goesOn() }) || stands()
            if !there, goesOn(), terminal.promptBox?.isEmpty == false {
                // It came out differently, as with keys set another way: all of it at once then.
                message = ClaudeMessage(asOnePaste: text, local: local)
                terminal.usesVim = false
                guard await clear(terminal) else { return .occupied }
                terminal.press(message.keys)
                there = await wait(1.5, until: { stands() || !goesOn() })
            }
            if !blindly, !there || !goesOn() {
                if goesOn() { _ = await clear(terminal) }
                return .interrupted
            }
        }
        guard goesOn() else { return .interrupted }
        submitting(message)
        terminal.press("\r")
        // One that was busy and read the text and the Return together takes the Return as a line
        // break, and the next message would be typed onto this one.
        if await !wait(1, until: { taken() || !goesOn() || terminal.promptBox?.isEmpty == true }), goesOn(), stands() { terminal.press("\r") }
        return .sent
    }

    /// An empty box that takes a message as one.
    private static func makeRoom(in terminal: any PromptTerminal, left: ClaudeMessage?) async -> Bool {
        guard let box = terminal.promptBox else { return true }
        if !box.isEmpty {
            if left?.isIn(box, named: true) == true {
                guard await clear(terminal) else { return false }
            } else {
                terminal.press("\u{13}")
                guard await wait(0.6, until: { terminal.promptBox?.isEmpty == true }) else { return false }
            }
        }
        // Emptied, it stays in shell mode, and the message would run as a command.
        for _ in 0..<3 where terminal.promptBox?.isShell == true {
            terminal.press("\u{7f}")
            _ = await wait(0.3, until: { terminal.promptBox?.isShell != true })
        }
        await startInserting(in: terminal)
        return terminal.promptBox?.isShell != true
    }

    /// Out of vim's insert mode a line break only moves the cursor.
    private static func startInserting(in terminal: any PromptTerminal) async {
        guard let box = terminal.promptBox else { return }
        if box.isInserting { terminal.usesVim = true }
        guard terminal.usesVim, !box.isInserting else { return }
        terminal.press("i")
        _ = await wait(0.4, until: { terminal.promptBox?.isInserting == true })
    }

    /// ⌃U takes a line, and at its start the break before it. Pressed faster than Claude Code
    /// draws, only the first one counts. False when something is left.
    static func clear(_ terminal: any PromptTerminal) async -> Bool {
        await startInserting(in: terminal)
        var before: ClaudePromptBox?, since = Date()
        while let box = terminal.promptBox, !box.isEmpty {
            if box != before { before = box; since = Date() } else if Date().timeIntervalSince(since) > 0.6 { return false }
            terminal.press("\u{15}")
            try? await Task.sleep(for: .milliseconds(8))
        }
        return true
    }

    /// Whether it became true in time.
    static func wait(_ seconds: Double, until condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < end else { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}
