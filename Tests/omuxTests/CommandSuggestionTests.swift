import AppKit
import SwiftTerm
import XCTest
@testable import omux

final class CommandHistoryTests: XCTestCase {
    func testZshHistoryPlainAndExtended() {
        let file = """
        ls
        : 1795877047:0;git status
        : 1795877050:3;claude --dangerously-skip-permissions
        git status

        """
        XCTAssertEqual(CommandHistory.commands(in: Data(file.utf8), format: .zsh),
                       ["git status", "claude --dangerously-skip-permissions", "ls"])
    }

    /// Bytes as zsh 5.9 saved them: "ş" (C5 9F) and "ğ" (C4 9F) metafied, "ü", "İ", "ı" not.
    func testZshHistoryIsUnmetafied() {
        var bytes = Array(": 1795877047:0;echo ".utf8)
        bytes += [0xC5, 0x83, 0xBF, 0xC4, 0x83, 0xBF, 0xC3, 0xBC, 0xC4, 0xB0, 0xC4, 0xB1, 0x0A]
        bytes += Array("cd ~/Masaüstü\n".utf8)
        XCTAssertEqual(CommandHistory.commands(in: Data(bytes), format: .zsh), ["cd ~/Masaüstü", "echo şğüİı"])
    }

    func testZshMultiLineCommandsAreLeftOut() {
        let file = ": 1:0;for f in *; do\\\necho $f\\\ndone\n: 2:0;make test\n"
        XCTAssertEqual(CommandHistory.commands(in: Data(file.utf8), format: .zsh), ["make test"])
    }

    func testBashHistorySkipsTimestamps() {
        let file = "#1700000000\nnpm test\n#1700000001\nnpm run build\n"
        XCTAssertEqual(CommandHistory.commands(in: Data(file.utf8), format: .bash), ["npm run build", "npm test"])
    }

    func testFishHistory() {
        let file = """
        - cmd: git push
          when: 1700000000
        - cmd: echo a\\\\b
          when: 1700000001
        - cmd: echo one\\ntwo
          when: 1700000002

        """
        XCTAssertEqual(CommandHistory.commands(in: Data(file.utf8), format: .fish), ["echo a\\b", "git push"])
    }

    func testControlCharactersAreLeftOut() {
        XCTAssertNil(CommandHistory.cleaned("echo \u{1b}[31mred"))
        XCTAssertNil(CommandHistory.cleaned("   "))
        XCTAssertEqual(CommandHistory.cleaned("  ls -la  "), "ls -la")
    }

    func testCompletionIsNewestLongerCommandWithThePrefix() {
        let commands = ["claude --resume", "claude --dangerously-skip-permissions", "cat README.md"]
        XCTAssertEqual(CommandHistory.completion(of: "cla", in: commands), "ude --resume")
        XCTAssertEqual(CommandHistory.completion(of: "claude --d", in: commands), "angerously-skip-permissions")
        XCTAssertEqual(CommandHistory.completion(of: "c", in: commands), "laude --resume")
        XCTAssertNil(CommandHistory.completion(of: "claude --resume", in: commands))
        XCTAssertNil(CommandHistory.completion(of: "git", in: commands))
        XCTAssertNil(CommandHistory.completion(of: "", in: commands))
        XCTAssertNil(CommandHistory.completion(of: "  ", in: commands))
    }

    @MainActor
    func testCommandsRunInOmuxComeFirstAndSpacedOnesAreNotKept() {
        let history = CommandHistory(file: nil)
        history.record("git status")
        history.record("git stash")
        history.record(" git secret-thing")
        XCTAssertEqual(history.completion(of: "git s"), "tash")
        history.record("git status")
        XCTAssertEqual(history.completion(of: "git s"), "tatus")
    }

    func testHistoryFileFollowsTheShell() {
        let home = "/Users/me"
        XCTAssertEqual(CommandHistory.historyFile(shell: "/bin/zsh", environment: [:], home: home)?.url.path, "/Users/me/.zsh_history")
        XCTAssertEqual(CommandHistory.historyFile(shell: "/bin/zsh", environment: ["ZDOTDIR": "/Users/me/.config/zsh"], home: home)?.url.path,
                       "/Users/me/.config/zsh/.zsh_history")
        XCTAssertEqual(CommandHistory.historyFile(shell: "/opt/homebrew/bin/bash", environment: [:], home: home)?.format, .bash)
        XCTAssertEqual(CommandHistory.historyFile(shell: "/opt/homebrew/bin/fish", environment: [:], home: home)?.url.path,
                       "/Users/me/.local/share/fish/fish_history")
        XCTAssertNil(CommandHistory.historyFile(shell: "/bin/tcsh", environment: [:], home: home))
    }
}

/// The line at the prompt, found from the keys sent and read off a real terminal screen.
@MainActor
final class PromptLineTests: XCTestCase {
    private var view: TermView!
    private var line = PromptLine()
    /// Counts output, as the terminal does for what a process writes.
    private var generation: UInt64 = 0

    override func setUp() {
        super.setUp()
        view = TermView(tabID: UUID())
        line = PromptLine()
        generation = 0
    }

    private func screen() -> TerminalContentSnapshot? { view.terminalContentSnapshot(region: .viewport) }

    /// Output from the shell or a program.
    private func feed(_ text: String) {
        view.feed(text: text)
        generation += 1
    }

    /// Sends `text` the way a key would go, with the shell (or not) in charge of the terminal.
    @discardableResult
    private func send(_ text: String, shell: Bool = true) -> String? {
        line.willSend(Array(text.utf8), generation: generation, screen: screen, shellHasTerminal: { shell })
    }

    /// Keys the shell echoes as they come.
    private func type(_ text: String) {
        for character in text {
            send(String(character))
            feed(String(character))
        }
    }

    /// The screen has been quiet for a moment.
    private func settle() {
        line.settle(screen()!, generation: generation)
    }

    private func typed() -> PromptLine.Input? {
        guard let snapshot = screen(), case .line(let input) = line.read(snapshot) else { return nil }
        return input
    }

    func testTheLineStartsAfterThePrompt() {
        feed("~/proj ❯ ")
        type("g")
        XCTAssertNil(line.anchor)
        settle()
        XCTAssertEqual(line.anchor?.column, 9)
        XCTAssertEqual(line.anchor?.prompt, "~/proj ❯ ")
        type("it st")
        XCTAssertEqual(typed()?.text, "git st")
        XCTAssertGreaterThan(typed()?.room ?? 0, 10)
    }

    func testFastTypingSettlesOnAllOfIt() {
        feed("% ")
        type("git st")
        settle()
        XCTAssertEqual(line.anchor?.column, 2)
        XCTAssertEqual(typed()?.text, "git st")
    }

    func testEchoStillComingSettlesOnWhatIsShown() {
        feed("% ")
        send("git")
        feed("gi")
        settle()
        XCTAssertEqual(line.anchor?.column, 2)
        feed("t")
        XCTAssertEqual(typed()?.text, "git")
    }

    func testErasingKeysAreFollowed() {
        feed("% ")
        type("gti")
        for _ in 0..<2 {
            send("\u{7f}")
            feed("\u{1b}[D\u{1b}[K")
        }
        type("it")
        settle()
        XCTAssertEqual(line.anchor?.column, 2)
        XCTAssertEqual(typed()?.text, "git")
    }

    func testReturnRunsTheLineAndStartsAnew() {
        feed("% ")
        type("l")
        settle()
        type("s -la")
        XCTAssertEqual(send("\r"), "ls -la")
        XCTAssertNil(line.anchor)
        // Typed before the shell answered Return, there is no prompt for it yet.
        send("e")
        settle()
        XCTAssertNil(line.anchor)
        feed("\r\nfile\r\n% e")
        settle()
        XCTAssertEqual(line.anchor?.column, 2)
    }

    func testKeysAProgramTookAreNotOnTheLine() {
        feed("% ")
        send("\r")
        // `less` took the q; the prompt that follows doesn't show it.
        send("q", shell: false)
        feed("\r\n% ")
        settle()
        XCTAssertEqual(line.anchor?.column, 2)
    }

    func testTypeaheadTheShellShowsBelongsToTheLine() {
        feed("% ")
        send("sleep 1\r")
        // Typed while the command ran; the shell shows it after its next prompt.
        send("ec", shell: false)
        feed("\r\n% ec")
        settle()
        XCTAssertEqual(line.anchor?.column, 2)
        type("h")
        XCTAssertEqual(typed()?.text, "ech")
    }

    func testAnUnfollowedControlKeyLosesTheLineUntilReturn() {
        feed("% ")
        type("git")
        send("\t")
        XCTAssertTrue(line.lost)
        settle()
        XCTAssertNil(line.anchor)
        send("\r")
        XCTAssertFalse(line.lost)
    }

    func testControlDToAProgramEndsIt() {
        feed("% ")
        send("python3\r")
        send("1+1", shell: false)
        send("\u{4}", shell: false)
        XCTAssertFalse(line.pending)
        XCTAssertEqual(line.typeahead, "")
    }

    func testRightPromptLeavesRoomBeforeIt() throws {
        let cols = try XCTUnwrap(screen()?.inputState.dimensions.cols)
        feed("% \u{1b}[\(cols - 4)G10:42\u{1b}[3G")
        type("git")
        settle()
        XCTAssertEqual(typed()?.text, "git")
        // From after "git" to a cell before "10:42".
        XCTAssertEqual(typed()?.room, (cols - 5) - 5 - 1)
    }

    func testNothingWhenTheCursorIsInsideTheLine() {
        feed("% ")
        type("g")
        settle()
        feed("it status\u{1b}[4D")
        XCTAssertEqual(typed()?.text, "git st")
        XCTAssertEqual(typed()?.room, 0)
    }

    func testLongLinesWrap() throws {
        let cols = try XCTUnwrap(screen()?.inputState.dimensions.cols)
        let long = String(repeating: "a", count: cols)
        feed("% ")
        type("e")
        settle()
        feed("cho \(long)")
        XCTAssertEqual(typed()?.text, "echo \(long)")
    }

    func testAClearedScreenMakesTheLineStale() throws {
        feed("~/proj ❯ ")
        type("g")
        settle()
        feed("\u{1b}[H\u{1b}[2J")
        let snapshot = try XCTUnwrap(screen())
        XCTAssertEqual(line.read(snapshot), .stale)
    }

    func testControlLOnAnEmptyLineFindsItAgain() {
        feed("% ")
        send("\u{1b}[A")
        settle()
        XCTAssertNotNil(line.anchor)
        send("\u{0c}")
        XCTAssertNil(line.anchor)
        XCTAssertFalse(line.lost)
        feed("\u{1b}[H\u{1b}[2J% ")
        type("l")
        settle()
        XCTAssertEqual(line.anchor?.row, typed()?.row)
    }

    func testControlLWithTextLosesTheLineUntilReturn() {
        feed("% ")
        type("g")
        settle()
        type("it")
        send("\u{0c}")
        XCTAssertTrue(line.lost)
        send("x")
        XCTAssertNil(line.anchor)
        send("\u{03}")
        XCTAssertFalse(line.lost)
    }

    func testAPasteWithNewlinesDoesNotEndTheLine() {
        feed("% ")
        type("e")
        settle()
        send("\u{1b}[200~a\nb\u{1b}[201~")
        XCTAssertNotNil(line.anchor)
    }

    func testFullScreenProgramsAreElsewhere() throws {
        feed("% ")
        type("v")
        settle()
        feed("im\u{1b}[?1049h")
        let snapshot = try XCTUnwrap(screen())
        XCTAssertEqual(line.read(snapshot), .elsewhere)
    }
}

/// The whole path against a real zsh: key events through the app's monitor and SwiftTerm, the
/// echo read back, the suggestion shown, and Tab typing it.
@MainActor
final class CommandSuggestionShellTests: XCTestCase {
    private func wait(_ what: String, timeout: TimeInterval = 5, until done: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertTrue(done(), "timed out waiting for \(what)")
    }

    /// A key the way the app gets it: the monitor first, then the terminal unless the monitor took it.
    private func press(_ characters: String, keyCode: UInt16 = 0, in view: TermView) -> Bool {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                     windowNumber: 0, context: nil, characters: characters,
                                     charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)!
        if TermView.handle(event, firstResponder: view.window?.firstResponder) { return true }
        view.keyDown(with: event)
        return false
    }

    private func type(_ text: String, in view: TermView) {
        for character in text { _ = press(String(character), in: view) }
    }

    func testSuggestAndAcceptInZsh() throws {
        guard FileManager.default.isExecutableFile(atPath: "/bin/zsh") else { throw XCTSkip("no zsh") }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.titled], backing: .buffered, defer: true)
        let view = TermView(tabID: UUID())
        window.contentView = view
        window.makeFirstResponder(view)
        let history = CommandHistory(file: nil)
        history.record("echo omux-suggests-this")
        view.history = history
        view.suggestsCommands = true
        view.startProcess(executable: "/bin/zsh", args: ["-f", "-i"],
                          environment: ["HOME=\(home.path)", "TERM=xterm-256color", "PATH=/usr/bin:/bin", "PS1=%% "],
                          execName: "zsh", currentDirectory: home.path)
        defer { view.terminate() }
        wait("the prompt") { view.lastLines(1).last?.hasPrefix("%") == true }

        type("echo omux-sug", in: view)
        wait("the suggestion") { view.suggestion == "gests-this" }

        XCTAssertTrue(press("\t", keyCode: 48, in: view))
        wait("the accepted line") { view.lastLines(1).last == "% echo omux-suggests-this" }
        wait("the suggestion to go") { view.suggestion == nil }

        // Without a suggestion Tab is the shell's: zsh completes the file name.
        try Data().write(to: home.appendingPathComponent("unique-file.txt"))
        _ = press("\r", keyCode: 36, in: view)
        wait("the command's output") { view.lastLines(2).first == "omux-suggests-this" }
        type("cat uniq", in: view)
        wait("the typed line") { view.lastLines(1).last == "% cat uniq" }
        XCTAssertNil(view.suggestion)
        XCTAssertFalse(press("\t", keyCode: 48, in: view))
        wait("zsh's completion") { view.lastLines(1).last == "% cat unique-file.txt" }

        // The command just run is suggested at once, before zsh writes its history file.
        _ = press("\u{3}", in: view)
        type("echo omux-s", in: view)
        wait("the recorded command") { view.suggestion == "uggests-this" }

        // A command the shell runs has the terminal: what is typed goes to it, unsuggested.
        _ = press("\u{3}", in: view)
        type("cat", in: view)
        _ = press("\r", keyCode: 36, in: view)
        wait("cat to start") { !view.shellHasTerminal() }
        type("echo omux", in: view)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertNil(view.suggestion)
    }
}
