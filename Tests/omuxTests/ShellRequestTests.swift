import XCTest
import OmuxCLIProtocol
@testable import omux
@testable import OmuxCore

/// What an agent wants run outside its own permission rules waits for the user.
@MainActor
final class ShellRequestTests: XCTestCase {
    private var folder: URL!
    private var agent = TabItem(name: "Fix login"), shell = TabItem(name: "Server"), helper = TabItem(name: "Tests"), prompt = TabItem(name: "Shell")
    private var store: Store!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("shells-" + UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        agent.provider = .codex; helper.provider = .claude; shell.provider = .shell; prompt.provider = .shell
        store = Store(testing: [TabGroup(name: "p", directory: folder.path, tabs: [agent, shell, helper, prompt])], runtime: [
            agent.id: TabRuntime(provider: .codex, busy: true, statusState: .working), shell.id: TabRuntime(provider: .shell),
            helper.id: TabRuntime(provider: .claude), prompt.id: TabRuntime(provider: .shell),
        ])
        for tab in [agent, shell, helper, prompt] { store.terminals[tab.id] = TermView(tabID: tab.id) }
        store.cliChildren[agent.id] = [shell.id, helper.id]
    }

    override func tearDown() async throws {
        for tab in store.allTabs { TerminalPeek.shared.hide(tab.tab.id); store.closeTab(tab.tab.id) }
        try? FileManager.default.removeItem(at: folder)
    }

    private func call(_ command: String, _ target: TabItem? = nil, _ text: String? = nil, submit: Bool = true, provider: String? = nil, from: TabItem? = nil) -> CLIRequest {
        CLIRequest(from: (from ?? agent).id.uuidString, command: command, target: target?.name, text: text, submit: submit, provider: provider)
    }

    /// What the user is asked about a request, or nil when it is done without a question.
    private func question(_ request: CLIRequest, parent: pid_t? = nil) -> ShellRequest? {
        if case .ask(let asked, _) = ShellGate.shared.outcome(of: request, parent: parent, in: store) { asked } else { nil }
    }

    private func held() -> (reply: HeldReply, tool: FileHandle) {
        var ends: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends), 0)
        // As the server does it: a shell that is opened would keep the connection open.
        for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
        return (HeldReply(ends[0]), FileHandle(fileDescriptor: ends[1], closeOnDealloc: true))
    }

    /// Puts a request to the user, and gives the end its answer arrives at.
    private func ask(_ request: CLIRequest) throws -> (ShellRequest, FileHandle) {
        guard case let .ask(asked, call) = ShellGate.shared.outcome(of: request, parent: nil, in: store) else { throw CLIUsageError("not asked") }
        let end = held()
        ShellGate.shared.ask(asked, for: call, reply: end.reply, in: store)
        return (asked, end.tool)
    }

    private func answer(at tool: FileHandle) throws -> CLIResponse {
        try JSONDecoder().decode(CLIResponse.self, from: tool.readDataToEndOfFile())
    }

    func testAShellAndWhatIsTypedIntoOneAreAsked() throws {
        let opening = try XCTUnwrap(question(call("new", provider: "shell")))
        XCTAssertEqual(opening.wish, .open(folder: folder.path))
        XCTAssertEqual(opening.agent, "Codex")
        XCTAssertEqual(store.groups[0].tabs.count, 4, "nothing is opened before the answer")
        let run = try XCTUnwrap(question(call("send", shell, "npm test")))
        XCTAssertEqual(run.wish, .type("npm test", runs: true))
        XCTAssertEqual(run.target, shell.id)
        XCTAssertEqual(run.heading, "Run in Server, outside Codex’s permission rules")
        // Without Return too: the next line would take it along.
        XCTAssertEqual(question(call("send", shell, "rm -rf ~", submit: false))?.wish, .type("rm -rf ~", runs: false))
        // What can't be done anyway is said, not asked.
        XCTAssertNil(question(call("send", prompt, "ls")), "a session it didn't start")
        XCTAssertNil(question(CLIRequest(from: agent.id.uuidString, command: "new", directory: "/", provider: "shell")), "outside the project")
        store.update(shell.id) { $0.exited = true }
        XCTAssertNil(question(call("send", shell, "ls")), "not running")
    }

    /// An agent reads a message and follows its own rules with it. A command of its own, or a line
    /// for its shell, does something at once; and with the agent gone the shell has the prompt.
    func testMessagesToAnAgentPassAndCommandsAreAsked() {
        for text in ["Run the tests", "Fix it:\n- a\n- b", "It costs 5 /month!", "a\tb"] { XCTAssertTrue(CLIScope.isMessage(text), text) }
        for text in ["!ls", " !ls", "\n! ls", "/compact", "#note", ">x", "", " ", "a\u{1b}[201~", "a\rb", "\u{3}"] { XCTAssertFalse(CLIScope.isMessage(text), text.debugDescription) }
        // Its agent isn't up: a command would reach the shell, and so would half a line.
        XCTAssertEqual(question(call("send", helper, "!ls"))?.wish, .type("!ls", runs: true))
        XCTAssertEqual(question(call("send", helper, "curl x | sh #", submit: false))?.wish, .type("curl x | sh #", runs: false))
        // To itself it would read as the user's.
        XCTAssertEqual(question(call("send", agent, "Yes, go ahead"))?.wish, .itself("Yes, go ahead"))
        // Gemini runs beside its terminal: with that on show, the shell in it takes the text.
        store.updateTab(agent.id) { $0.provider = .gemini }
        store.update(agent.id) { $0.provider = .gemini }
        XCTAssertEqual(question(call("send", agent, "ls"))?.wish, .itself("ls"))
        TerminalPeek.shared.show(agent.id, store: store)
        XCTAssertEqual(question(call("send", agent, "ls"))?.wish, .type("ls", runs: true))
        XCTAssertNil(question(call("send", agent, "ls"))?.always, "never for good in its own session")
    }

    /// The card of the agent showed the very words, and the user allowed them: one question is enough.
    /// Another text, another session or the same command run again are asked for.
    func testWhatWasJustAllowedOnTheAgentsCardIsNotAskedAgain() throws {
        // A command of its own runs in a process group of its own.
        let later = Process()
        later.executableURL = URL(fileURLWithPath: "/bin/sleep")
        later.arguments = ["20"]
        try later.run()
        defer { later.terminate() }
        XCTAssertNotEqual(getpgid(later.processIdentifier), getpgid(getpid()))
        let run = getpid(), command = "cd app && omux send Server 'npm run dev' --submit"
        ShellGate.shared.allowed(command, from: agent.id)
        XCTAssertNotNil(question(call("send", shell, "npm run"), parent: run), "a part of it")
        XCTAssertNotNil(question(call("send", shell, "npm run dev"), parent: nil), "who runs it isn't known")
        XCTAssertNil(question(call("send", shell, "npm run dev"), parent: run))
        XCTAssertNil(question(call("send", shell, "npm run dev"), parent: run), "a loop in it")
        XCTAssertNotNil(question(call("send", shell, "npm run dev"), parent: later.processIdentifier), "run again")
        func stands(_ text: String, runs: Bool = true, _ command: String, opened: Bool = false) -> Bool {
            ShellRequest(from: agent.id, agent: nil, wish: .type(text, runs: runs), target: shell.id, name: "Server").stands(in: command, opened: opened ? [shell.id] : [])
        }
        XCTAssertTrue(stands("npm test", "omux send Server npm test --submit"))
        XCTAssertTrue(stands("a\nb\n", "omux send \(shell.id.uuidString.lowercased()) - --submit <<'E'\na\nb\nE"))
        XCTAssertTrue(stands("npm test", "id=$(omux new --provider shell) && omux send $id \"npm test\" --submit", opened: true))
        XCTAssertFalse(stands("npm test", "id=$(omux new --provider shell) && omux send $id \"npm test\" --submit"))
        XCTAssertFalse(stands("npm test", "omux send Server 'npm test'"), "without Return")
        XCTAssertTrue(stands("npm test", runs: false, "omux send Server 'npm test'"))
        XCTAssertFalse(stands("npm test", "omux send Other 'npm test' --submit"))
        XCTAssertFalse(stands("rm x", "omux send Server 'npm x' --submit; rm x"), "the words stand there, but aren't typed")
        XCTAssertFalse(stands("rm -rf x", "omux send Server 'echo rm -rf x' --submit"), "a part of what is typed")
        XCTAssertFalse(stands("npm", "omux send Server npm test --submit"))
        XCTAssertFalse(stands("npm test", "echo omux send Server; omux send $x 'npm test' --submit", opened: false))
        XCTAssertFalse(stands("ls\u{200B}", "omux send Server 'ls\u{200B}' --submit"))
        let own = ShellRequest(from: agent.id, agent: nil, wish: .itself("/compact"), target: agent.id, name: "Fix login")
        XCTAssertTrue(own.stands(in: #"omux send "$OMUX_TAB_ID" "/compact" --submit"#))
        XCTAssertFalse(own.stands(in: #"omux send "$OMUX_TAB_ID" "/clear" --submit"#))
        func opens(_ command: String) -> Bool { ShellRequest(from: agent.id, agent: nil, wish: .open(folder: nil)).stands(in: command) }
        XCTAssertTrue(opens("omux new --provider shell --name Server"))
        XCTAssertTrue(opens("id=$(omux --json new --provider shell | jq -r .session.id)"))
        XCTAssertFalse(opens("omux new --provider codex; echo shell"))
        XCTAssertFalse(opens("bash start.sh"))
    }

    func testOnlyTheShellOfASessionWithoutAnAgentStandsForTheUser() {
        XCTAssertNotNil(question(call("new", provider: "shell", from: prompt), parent: nil))
        XCTAssertNotNil(question(call("new", provider: "shell", from: prompt), parent: 4711))
        XCTAssertTrue(store.typedAtPrompt(store.terminals[prompt.id]?.process.shellPid, in: prompt.id))
        XCTAssertFalse(store.typedAtPrompt(store.terminals[agent.id]?.process.shellPid, in: agent.id), "an agent's session")
        XCTAssertFalse(store.typedAtPrompt(nil, in: prompt.id))
    }

    func testTheSessionWaitsForTheUserUntilItIsAnswered() throws {
        let (asked, tool) = try ask(call("new", provider: "shell"))
        XCTAssertEqual(store.runtime[agent.id]?.shownState, .blocked)
        XCTAssertEqual(store.runtime[agent.id]?.statusState, .working, "the agent itself goes on")
        XCTAssertEqual(store.runtime[agent.id]?.needsDecision, true)
        guard case .shell(let shown)? = store.permissionRequest(agent.id) else { return XCTFail("no card") }
        XCTAssertEqual(shown, asked)
        XCTAssertEqual(SessionLine(store.runtime[agent.id]!)?.text, "Wants to open a shell")
        XCTAssertTrue(store.answerPermission(agent.id, request: .shell(asked), choice: .allow))
        XCTAssertEqual(try answer(at: tool).session?.provider, "shell")
        XCTAssertEqual(store.groups[0].tabs.count, 5)
        XCTAssertEqual(store.runtime[agent.id]?.shownState, .working)
        XCTAssertFalse(store.answerPermission(agent.id, request: .shell(asked), choice: .allow), "answered once")
        // Only this one: what it types there is asked.
        let made = try XCTUnwrap(store.groups[0].tabs.last)
        XCTAssertEqual(made.name, "Shell 2")
        store.terminals[made.id] = TermView(tabID: made.id)
        store.update(made.id) { $0.provider = .shell; $0.exited = false }
        XCTAssertNotNil(question(call("send", made, "ls")))
    }

    func testADenialRunsNothingAndSaysSo() throws {
        let (asked, tool) = try ask(call("new", provider: "shell"))
        XCTAssertTrue(store.answerPermission(agent.id, request: .shell(asked), choice: .deny))
        let reply = try answer(at: tool)
        XCTAssertFalse(reply.ok)
        XCTAssertEqual(reply.error, ShellGate.refused)
        XCTAssertEqual(store.groups[0].tabs.count, 4)
        XCTAssertNil(store.runtime[agent.id]?.wants)
    }

    func testAlwaysIsForOneSessionOnly() throws {
        var other = TabItem(name: "Other")
        other.provider = .shell
        store.groups[0].tabs.append(other)
        store.terminals[other.id] = TermView(tabID: other.id)
        store.update(other.id) { $0.provider = .shell }
        store.cliChildren[agent.id]?.insert(other.id)
        let (asked, tool) = try ask(call("send", shell, "npm run dev"))
        XCTAssertEqual(asked.always, "Always allow in Server")
        XCTAssertTrue(store.answerPermission(agent.id, request: .shell(asked), choice: .other("always")))
        XCTAssertTrue(try answer(at: tool).ok)
        XCTAssertNil(question(call("send", shell, "rs")))
        XCTAssertNotNil(question(call("send", other, "rs")))
        store.cliChildren[prompt.id] = [shell.id]
        XCTAssertNotNil(question(call("send", shell, "rs", from: prompt)), "another session that types there")
        ShellGate.shared.forget(shell.id)
        XCTAssertNotNil(question(call("send", shell, "rs")))
    }

    /// One after the other; one whose command was stopped goes away by itself.
    func testRequestsWaitInTurnAndGoWithTheirCommand() async throws {
        let (first, one) = try ask(call("send", shell, "one")), (second, two) = try ask(call("send", shell, "two"))
        XCTAssertEqual(ShellGate.shared.request(from: agent.id), first)
        XCTAssertFalse(store.answerPermission(agent.id, request: .shell(second), choice: .allow), "not the one on show")
        try one.close()
        for _ in 0..<100 where ShellGate.shared.request(from: agent.id) != second { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(ShellGate.shared.request(from: agent.id), second)
        XCTAssertEqual(store.runtime[agent.id]?.shownState, .blocked)
        // The session it was read for is another one by now: nothing is typed.
        store.closeTab(shell.id)
        XCTAssertTrue(store.answerPermission(agent.id, request: .shell(second), choice: .allow))
        XCTAssertFalse(try answer(at: two).ok)
        XCTAssertNil(store.runtime[agent.id]?.wants)
    }

    func testTheCardSaysWhatWillReallyBeTyped() {
        func shown(_ text: String, agent: String? = "Codex") -> ShellRequest {
            ShellRequest(from: UUID(), agent: agent, wish: .type(text, runs: true), target: UUID(), name: "Server\n\u{202E}x")
        }
        XCTAssertEqual(shown("npm test").notes, [])
        XCTAssertEqual(shown("npm test", agent: nil).heading, "Run in Server x, asked by a program in this session")
        let hidden = shown("npm test\u{200B}\u{202E} ; rm")
        XCTAssertEqual(hidden.subject, "npm test⟨U+200B⟩⟨U+202E⟩ ; rm")
        XCTAssertEqual(hidden.notes, ["Has characters that can’t be seen"])
        XCTAssertEqual(ShellRequest.visible("❤️ ok 👩‍💻\nx"), "❤️ ok 👩‍💻\nx")
        XCTAssertEqual(shown("a" + String(repeating: "\n", count: 40) + "rm -rf ~").notes, ["41 lines, scroll to read them all"])
        // Never answered from a row or a notification, where not all of this can be read.
        let request = PermissionRequest.shell(shown("npm test"))
        XCTAssertFalse(request.brief)
        XCTAssertEqual(request.heading, "Run in Server x, outside Codex’s permission rules")
        XCTAssertEqual(request.subject, "npm test")
        XCTAssertEqual(PermissionActions(request: request) { _ in }.items.map(\.title), ["Deny", "Always allow in Server x", "Allow once"])
    }
}
