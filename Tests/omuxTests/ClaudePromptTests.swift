import SwiftTerm
import XCTest
@testable import omux
@testable import OmuxCore

/// How a message gets into Claude Code's own prompt box, and what stands there already.
@MainActor
final class ClaudePromptTests: XCTestCase {
    // MARK: The box on the screen

    /// The rows as a terminal shows them.
    private func screen(_ rows: String...) -> [TerminalContentRowSnapshot] {
        let window = HeadlessTerminal(queue: .main, options: TerminalOptions(cols: 60, rows: 12)) { _ in }
        window.terminal.feed(text: rows.joined(separator: "\r\n"))
        return window.terminalContentSnapshot(region: .viewport).rows
    }
    private func dim(_ text: String) -> String { "\u{1b}[2m\(text)\u{1b}[22m" }
    private func cursor(_ text: String) -> String { "\u{1b}[7m\(text)\u{1b}[27m" }
    private let edge = String(repeating: "─", count: 60), foot = "  ⏸ manual mode on · esc to interrupt"

    func testThePromptBoxIsReadWithoutWhatClaudeCodeWritesThere() throws {
        XCTAssertEqual(ClaudePromptBox(screen("❯ earlier", edge, "❯\u{a0}", edge, foot)), .init(rows: [""]))
        // Its suggestion, with the cursor on the first letter, and the word about the queue.
        XCTAssertTrue(try XCTUnwrap(ClaudePromptBox(screen(edge, "❯ " + cursor("t") + dim("ry \"fix the tests\""), edge, foot))).isEmpty)
        XCTAssertTrue(try XCTUnwrap(ClaudePromptBox(screen(edge, "❯ Press up to edit queued messages", edge, foot))).isEmpty)
        // One word or letter is written, and only the hint behind it isn't.
        XCTAssertEqual(ClaudePromptBox(screen(edge, "❯ /effort " + dim("[low|high]"), edge))?.rows, ["/effort"])
        XCTAssertEqual(ClaudePromptBox(screen(edge, "❯ t" + cursor(" "), edge))?.rows, ["t"])
        XCTAssertEqual(ClaudePromptBox(screen(edge, "❯ item A", "  item B 👍 日本", edge, foot))?.rows, ["item A", "item B 👍 日本"])
        // A session with a name, a text longer than the box, a shell command, and vim.
        XCTAssertEqual(ClaudePromptBox(screen("──────────────────────── my work ─", "❯ hello", edge, foot))?.rows, ["hello"])
        XCTAssertEqual(ClaudePromptBox(screen("─── ↑ 23 more ──────────────────", "  line 24", "  line 25", edge)), .init(rows: ["line 24", "line 25"], isCut: true))
        XCTAssertEqual(ClaudePromptBox(screen(edge, "! ls -la", edge, "  ! for shell mode")), .init(rows: ["ls -la"], isShell: true))
        XCTAssertEqual(ClaudePromptBox(screen(edge, "❯ ", edge, "  -- INSERT -- ⏸ manual mode on")), .init(rows: [""], isInserting: true))
        // Something is asked in its place.
        XCTAssertNil(ClaudePromptBox(screen(edge, "  Bash command", "  npm test", "  ❯ 1. Yes", "  Esc to cancel")))
        XCTAssertNil(ClaudePromptBox([]))
    }

    func testANamedSessionsPromptIsNoQuestion() {
        let named = ["● Done", "", "──────────────────── my work ─", "❯\u{a0}", String(repeating: "─", count: 30), "  ⏸ manual mode on · esc to interrupt"]
        XCTAssertTrue(ClaudeScreen.showsPrompt(named))
        XCTAssertNil(ClaudeScreen.dialog(named))
        XCTAssertFalse(Store.showsDialog(named))
        XCTAssertFalse(ClaudeScreen.takesEscape(named))
    }

    // MARK: The message as keys

    private func picture() throws -> String {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("omux test \(UUID().uuidString).png")
        try Data([0x89, 0x50]).write(to: file)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        return file.path
    }

    func testWhatWasTypedAndWhatWasPastedGoInApart() throws {
        let typed = ClaudeMessage("one\n\ntwo", isPasted: { _ in false })
        XCTAssertEqual(typed.parts, [.text("one"), .lineBreak, .lineBreak, .text("two")])
        XCTAssertEqual(typed.keys, "\u{1b}[200~one\u{1b}[201~\n\n\u{1b}[200~two\u{1b}[201~")
        // Typed at any length, a line stays the user's own.
        XCTAssertEqual(ClaudeMessage(String(repeating: "a", count: 1500), isPasted: { _ in false }).parts.count, 3)
        let log = "Error: x\n  at a\n\n  at b\n  at c"
        XCTAssertEqual(ClaudeMessage("Why?\n\n" + log + "\n\nThanks", isPasted: { $0.contains("at ") || $0.hasPrefix("Error") }).parts,
                       [.text("Why?"), .lineBreak, .lineBreak, .pasted(log), .lineBreak, .lineBreak, .text("Thanks")])
        // A line or two from elsewhere aren't kept apart; Claude Code doesn't either.
        XCTAssertEqual(ClaudeMessage("Error: x\n  at a", isPasted: { _ in true }).parts, [.text("Error: x"), .lineBreak, .text("  at a")])
        // Return would take the emoji Claude Code suggests there.
        XCTAssertEqual(ClaudeMessage("nice :smil", isPasted: { _ in false }).parts, [.text("nice :smil"), .text(" ")])
        // Longer than anyone types.
        XCTAssertEqual(ClaudeMessage(String(repeating: "x\n", count: 400), isPasted: { _ in false }).parts.count, 1)
    }

    func testAPictureGoesInOnItsOwn() throws {
        let path = try picture()
        XCTAssertEqual(ClaudeMessage("Look: \"\(path)\"", isPasted: { _ in false }).parts, [.text("Look: "), .picture(path)])
        XCTAssertEqual(ClaudeMessage("\"\(path)\"", isPasted: { _ in false }).parts, [.picture(path)])
        XCTAssertEqual(ClaudeMessage(asOnePaste: "a\nb\n\n\"\(path)\" \"\(path)\"").parts, [.pasted("a\nb"), .text(" "), .picture(path), .text(" "), .picture(path)])
        XCTAssertEqual(ClaudeMessage(asOnePaste: "\"\(path)\"").parts, [.picture(path)])
        // A file that isn't there is words; on another machine it can't be looked at.
        XCTAssertEqual(ClaudeMessage("see /nowhere/a.png", isPasted: { _ in false }).parts, [.text("see /nowhere/a.png")])
        XCTAssertEqual(ClaudeMessage("see /nowhere/a.png", local: false, isPasted: { _ in false }).parts, [.text("see "), .picture("/nowhere/a.png")])
    }

    func testAMessageIsRecognisedInTheBox() throws {
        func holds(_ text: String, _ rows: [String], cut: Bool = false, shell: Bool = false, named: Bool = false) -> Bool {
            ClaudeMessage(text, isPasted: { $0.hasPrefix("log") }).isIn(.init(rows: rows, isShell: shell, isCut: cut), named: named)
        }
        XCTAssertTrue(holds("fix the login page, please", ["fix the login", "page, please"]))
        XCTAssertFalse(holds("fix the login page, please", ["fix the login"]))
        XCTAssertFalse(holds("fix the login page", ["and fix the login page"]))
        XCTAssertTrue(holds("one\n\ntwo", ["one", "", "two"]))
        XCTAssertFalse(holds("one\ntwo", ["onetwo"]), "glued together it is another message")
        XCTAssertFalse(holds("one\ntwo", []))
        // Only its end is on the screen.
        XCTAssertTrue(holds("one\ntwo\nthree", ["two", "three"], cut: true))
        XCTAssertFalse(holds("one\ntwo\nthree", ["two", "three"]))
        XCTAssertFalse(holds("one\ntwo\nthree", ["zwo", "three"], cut: true))
        // Pictures and long pastes are numbers there, also over the end of a row.
        let path = try picture()
        XCTAssertTrue(holds("look \"\(path)\"", ["look [Image #3]"]))
        XCTAssertTrue(holds("look \"\(path)\"", ["look [Image", "#3]"]))
        XCTAssertFalse(holds("look \"\(path)\"", ["look", path]))
        XCTAssertTrue(holds("look \"\(path)\"", ["look", path], named: true))
        XCTAssertTrue(holds("why\nlog 1\nlog 2\nlog 3\nlog 4", ["why", "[Pasted text #1 +3 lines]"]))
        XCTAssertTrue(holds("why\nlog 1\nlog 2\nlog 3\nlog 4", ["why", "log 1", "log 2", "log 3", "log 4"]))
        // Symbols, accents and other scripts.
        XCTAssertTrue(holds("“über” – 👍 naïve", ["\"u\u{308}ber\" - naïve"]))
        XCTAssertTrue(holds("ログインを直して", ["ログイン", "を直して"]))
        XCTAssertTrue(holds("👍", ["👍"]))
        XCTAssertFalse(holds("👍", ["?"]))
        XCTAssertTrue(holds("!ls -la", ["ls -la"], shell: true))
        XCTAssertFalse(holds("ls -la", ["ls -la"], shell: true), "it would run")
    }

    func testPastedLinesAreKnownAgain() {
        let mark = UUID().uuidString
        PastedText.remember("one \(mark)")
        XCTAssertFalse(PastedText.contains("one \(mark)"), "a short paste counts as typed")
        let board = NSPasteboard(name: .init("omux-test-" + mark))
        defer { board.releaseGlobally() }
        board.setString((1...5).map { "  \($0) \(mark)" }.joined(separator: "\n"), forType: .string)
        let field = PromptTextView(frame: .init(x: 0, y: 0, width: 300, height: 100))
        XCTAssertTrue(field.readSelection(from: board, type: .string))
        XCTAssertTrue(PastedText.contains("3 \(mark)"))
        XCTAssertFalse(PastedText.contains("6 \(mark)"))
        XCTAssertFalse(PastedText.contains(""))
        // A long line behind some words.
        let line = String(repeating: mark, count: 30)
        PastedText.remember(line)
        XCTAssertTrue(PastedText.contains("explain " + line))
    }

    // MARK: Typing

    /// Claude Code's prompt box as far as typing meets it.
    private final class Box: PromptTerminal {
        var text = "", shell = false, usesVim = false
        /// Vim's insert mode; nil without vim.
        var inserting: Bool?
        var stash: String?, stashes = true, shows = true
        var sent: [String] = [], pasted: [String] = [], returnsLost = 0, breaksLost = false
        /// Reads of the screen until it shows what was typed.
        var late = 0
        /// Its prompt box is away while a server connects, and what is typed then is lost.
        var isReconnecting = false
        private var pictures = 0, drawn: ClaudePromptBox?, reads = 0

        var promptBox: ClaudePromptBox? {
            guard shows, !isReconnecting else { return nil }
            reads += 1
            if drawn == nil || reads > late {
                reads = 0
                drawn = .init(rows: text.isEmpty ? [""] : text.components(separatedBy: "\n").flatMap(wrap), isShell: shell, isInserting: inserting == true)
            }
            return drawn
        }
        private func wrap(_ line: String) -> [String] {
            guard line.count > 30 else { return [line] }
            return [String(line.prefix(30))] + wrap(String(line.dropFirst(30)))
        }

        func press(_ keys: String) {
            guard !isReconnecting else { return }
            var rest = keys[...]
            while !rest.isEmpty {
                if rest.hasPrefix("\u{1b}[200~"), let end = rest.range(of: "\u{1b}[201~") {
                    paste(String(rest[rest.index(rest.startIndex, offsetBy: 6)..<end.lowerBound]))
                    rest = rest[end.upperBound...]
                    continue
                }
                let key = rest.removeFirst()
                switch key {
                case "\n": if !breaksLost, inserting != false { text += "\n" }
                case "\r":
                    if returnsLost > 0 { returnsLost -= 1; continue }
                    sent.append((shell ? "!" : "") + text)
                    text = stash ?? ""; stash = nil; shell = false
                case "\u{15}": if text.hasSuffix("\n") { text.removeLast() } else { text = text.lastIndex(of: "\n").map { String(text[...$0]) } ?? "" }
                case "\u{13}": if stashes, !text.isEmpty { stash = text; text = "" }
                case "\u{7f}": if text.isEmpty { shell = false } else { text.removeLast() }
                case "i" where inserting == false: inserting = true
                default: text.append(key)
                }
            }
        }
        private func paste(_ piece: String) {
            var piece = piece
            if text.isEmpty, piece.hasPrefix("!") { shell = true; piece.removeFirst() }
            if piece.hasSuffix(".png"), piece.hasPrefix("/") { pictures += 1; text += "[Image #\(pictures)]" }
            else if piece.filter({ $0 == "\n" }).count > 2 || piece.count > 800 { pasted.append(piece); text += "[Pasted text #\(pasted.count)]" }
            else { text += piece }
        }
    }

    private func send(_ text: String, to box: Box, left: String? = nil, blindly: Bool = true, goesOn: () -> Bool = { true }, taken: () -> Bool = { false }) async -> ClaudeTyping.Outcome {
        await ClaudeTyping.send(text, to: box, left: left.map { ClaudeMessage($0, isPasted: { _ in false }) }, blindly: blindly, isPasted: { $0.hasPrefix("log") }, goesOn: goesOn, submitting: { _ in }, taken: taken)
    }

    /// Nobody sees the terminal from a phone: nothing is typed where no prompt box is, and no
    /// Return is pressed under something that doesn't stand there.
    func testWithoutAPromptBoxNothingIsTypedForAPhone() async {
        let hidden = Box()
        hidden.shows = false
        var outcome = await send("rm -rf build\nls", to: hidden, blindly: false)
        XCTAssertEqual(outcome, .interrupted)
        XCTAssertEqual(hidden.text, "")
        XCTAssertEqual(hidden.sent, [])
        // What was typed never shows: what is there isn't known.
        let odd = Box()
        odd.late = .max
        outcome = await send("one", to: odd, blindly: false)
        XCTAssertEqual(outcome, .interrupted)
        XCTAssertEqual(odd.sent, [])
        // All else goes as from the Mac, be it in the second way.
        let box = Box()
        box.text = "half a thought"
        outcome = await send("Please fix the login page of the shop\n\n- one\n- two\n- three", to: box, blindly: false)
        XCTAssertEqual(outcome, .sent)
        XCTAssertEqual(box.sent, ["Please fix the login page of the shop\n\n- one\n- two\n- three"])
        XCTAssertEqual(box.text, "half a thought")
        let other = Box()
        other.breaksLost = true
        outcome = await send("one\ntwo", to: other, blindly: false)
        XCTAssertEqual(outcome, .sent)
        XCTAssertEqual(other.sent, ["one\ntwo"])
    }

    func testAMessageArrivesAsItWasWritten() async throws {
        let box = Box()
        box.late = 2
        let text = "Please fix the login page of the shop, it is broken\n\n- one\n- two\n- three\n- four"
        var outcome = await send(text, to: box)
        XCTAssertEqual(outcome, .sent)
        XCTAssertEqual(box.sent, [text])
        XCTAssertEqual(box.pasted, [], "all of it is the user's own")
        let path = try picture()
        outcome = await send("why\nlog 1\nlog 2\nlog 3\nlog 4\n\"\(path)\"", to: box)
        XCTAssertEqual(box.sent.last, "why\n[Pasted text #1]\n[Image #1]")
        XCTAssertEqual(box.pasted, ["log 1\nlog 2\nlog 3\nlog 4"])
        outcome = await send("!ls", to: box)
        XCTAssertEqual(box.sent.last, "!ls")
        // A Return that was read together with the text is pressed again; a second one after it is not.
        box.returnsLost = 1
        outcome = await send("again", to: box)
        XCTAssertEqual(outcome, .sent)
        XCTAssertEqual(box.sent.last, "again")
        XCTAssertEqual(box.sent.count, 4)
    }

    /// "Reconnecting to …" stands where the prompt box was, and what is typed meanwhile is gone.
    func testAMessageWaitsWhileAServerConnects() async {
        let box = Box()
        box.isReconnecting = true
        let connects = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(900))
            XCTAssertEqual(box.sent, [])
            box.isReconnecting = false
        }
        var outcome = await send("and now the tests", to: box)
        await connects.value
        XCTAssertEqual(outcome, .sent)
        XCTAssertEqual(box.sent, ["and now the tests"])
        // Taken back meanwhile, it isn't typed at all.
        box.isReconnecting = true
        let asked = Date()
        outcome = await send("never mind", to: box, goesOn: { Date().timeIntervalSince(asked) < 0.3 })
        box.isReconnecting = false
        XCTAssertEqual(outcome, .interrupted)
        XCTAssertEqual(box.sent.count, 1)
    }

    func testWhatStandsInTheBoxIsNeitherSentNorLost() async {
        let box = Box()
        box.text = "half a thought"
        var outcome = await send("hello", to: box)
        XCTAssertEqual(outcome, .sent)
        XCTAssertEqual(box.sent, ["hello"])
        XCTAssertEqual(box.text, "half a thought", "Claude Code puts it back")
        // It couldn't be put aside.
        box.stashes = false
        outcome = await send("hello again", to: box)
        XCTAssertEqual(outcome, .occupied)
        XCTAssertEqual(box.sent, ["hello"])
        XCTAssertEqual(box.text, "half a thought")
        // What omux itself left there goes, and the same message isn't written twice.
        outcome = await send("hello again", to: box, left: "half a thought")
        XCTAssertEqual(box.sent, ["hello", "hello again"])
        box.text = "third"
        outcome = await send("third", to: box)
        XCTAssertEqual(box.sent, ["hello", "hello again", "third"])
        // Emptied in shell mode, it is still in it.
        box.shell = true
        outcome = await send("rm the old file", to: box)
        XCTAssertEqual(box.sent.last, "rm the old file")
        XCTAssertEqual(outcome, .sent)
    }

    func testOtherKeysMeanTheWholeMessageAtOnce() async {
        let vim = Box()
        vim.inserting = true
        _ = await send("one\ntwo", to: vim)
        XCTAssertTrue(vim.usesVim)
        vim.inserting = false
        _ = await send("three\nfour", to: vim)
        XCTAssertEqual(vim.sent, ["one\ntwo", "three\nfour"])
        let other = Box()
        other.breaksLost = true
        let outcome = await send("one\ntwo", to: other)
        XCTAssertEqual(outcome, .sent)
        XCTAssertEqual(other.sent, ["one\ntwo"])
        let unread = Box()
        unread.shows = false
        _ = await send("one\ntwo", to: unread)
        XCTAssertEqual(unread.sent, ["one\ntwo"])
    }

    func testAQuestionInBetweenGetsNoReturn() async {
        let box = Box()
        var looks = 0
        let outcome = await send("hello", to: box, goesOn: { looks += 1; return looks < 3 })
        XCTAssertEqual(outcome, .interrupted)
        XCTAssertEqual(box.sent, [])
        // Once it is answered, the message that stands there only wants its Return.
        _ = await send("hello", to: box)
        XCTAssertEqual(box.sent, ["hello"])
    }

    // MARK: What comes back

    private func model(_ records: [[String: Any]] = []) -> SessionTranscript {
        let model = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { nil }, codexThread: { nil })
        model.ingest(records)
        return model
    }
    private func record(_ json: String) -> [String: Any] { try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any] }

    func testOnlyWhatTheAgentNeverTookComesBack() throws {
        let path = try picture()
        let model = model()
        model.echo("first", queued: true)
        model.echo("look \"\(path)\"", queued: true)
        model.echo("held", queued: true)
        XCTAssertTrue(model.hasUnsent)
        XCTAssertEqual(model.takeUnsent(besides: ["held"]), ["first", "look \"\(path)\""], "with the picture")
        XCTAssertEqual(model.takeUnsent(["other", "held"]), ["held"])
        XCTAssertFalse(model.hasUnsent)
        XCTAssertTrue(model.blocks.allSatisfy { $0.pending == .removed })
    }

    func testAPromptStoppedBeforeItsAnswerIsTakenOut() {
        let prompt = record(#"{"type":"user","timestamp":"2026-01-02T10:00:00.000Z","message":{"role":"user","content":"stop this"}}"#)
        func shown(_ model: SessionTranscript) -> [String] { model.blocks.filter { $0.kind == .user && $0.pending != .removed }.map(\.text) }
        let read = model([prompt])
        read.takeBack("stop this")
        XCTAssertEqual(shown(read), [])
        // Its record is only read afterwards.
        let late = model()
        late.echo("stop this", queued: false)
        late.takeBack("stop this")
        late.ingest([prompt])
        XCTAssertEqual(shown(late), [])
        late.ingest([record(#"{"type":"user","message":{"role":"user","content":"stop this"}}"#)])
        XCTAssertEqual(shown(late), ["stop this"], "sent once more it is there")
        // Answered already.
        let answered = model([prompt, record(#"{"type":"assistant","message":{"id":"m","role":"assistant","model":"claude","content":[{"type":"text","text":"ok"}]}}"#)])
        answered.takeBack("stop this")
        XCTAssertEqual(shown(answered), ["stop this"])
    }

    func testAPictureIsNoPartOfTheWords() {
        let model = model()
        model.echo("look at this", queued: true)
        model.ingest([record(#"{"type":"queue-operation","operation":"enqueue","timestamp":"2026-01-02T10:00:00.000Z","content":"look at this [Image #2]"}"#)])
        XCTAssertEqual(model.blocks.filter(\.inQueue).map(\.text), ["look at this"], "the same message")
        model.ingest([record(#"{"type":"queue-operation","operation":"dequeue"}"#),
                      record(#"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"look at this [Image #2]"},{"type":"image","source":{"type":"base64","media_type":"image/png","data":"aGk="}}]}}"#)])
        let last = model.blocks.last { $0.kind == .user && $0.pending != .removed }
        XCTAssertEqual(last?.text, "look at this")
        XCTAssertEqual(last?.images.count, 1)
    }

    func testAPathIsNoCommand() {
        for command in ["/compact", "/plugin:review now", "/apps/web:deploy", "/model opus", "/"] { XCTAssertTrue(TranscriptParser.isCommand(command), command) }
        for text in ["/Users/me/a.png", "/Users/me/a.swift:42 crashes", "/var/log/x what is this", "compact", "\"/Users/me/a b.png\"", ""] { XCTAssertFalse(TranscriptParser.isCommand(text), text) }
    }

    func testTheNextAgentReadsItsOwnHandOffWithoutAsking() throws {
        let id = UUID()
        let file = try XCTUnwrap(Handoffs.write("# So far", for: id))
        defer { try? FileManager.default.removeItem(atPath: file) }
        func asks(_ tool: String, _ path: String, _ session: UUID) -> Bool { Handoffs.isRead(["tool_name": tool, "tool_input": ["file_path": path]], in: session) }
        XCTAssertTrue(asks("Read", file, id))
        XCTAssertTrue(asks("Read", "/private" + file, id))
        XCTAssertFalse(asks("Read", file, UUID()), "another session's")
        XCTAssertFalse(asks("Edit", file, id))
        XCTAssertFalse(asks("Read", (file as NSString).deletingLastPathComponent + "/../secret.md", id))
        XCTAssertFalse(Handoffs.isRead(["tool_name": "Read"], in: id))
    }
}
