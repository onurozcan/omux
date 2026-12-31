import XCTest
@testable import omux
@testable import OmuxCore

/// What a session's row, the menu bar and a notification say of a session.
@MainActor
final class SessionLineTests: XCTestCase {
    private func glance(_ change: (inout SessionGlance) -> Void) -> SessionGlance {
        var glance = SessionGlance()
        glance.asked = "fix the login"
        change(&glance)
        return glance
    }

    func testARowSaysWhatGoesOn() {
        let edits = glance { $0.doing = "Editing login.ts"; $0.step = 4; $0.steps = 5; $0.files = 3; $0.added = 42; $0.removed = 8; $0.said = "I fixed it." }
        var rt = TabRuntime(provider: .claude, busy: true, statusState: .working, statusDetail: "Pondering")
        XCTAssertEqual(SessionLine(rt, glance: edits)?.words, "Editing login.ts, task 4 of 5")
        XCTAssertEqual(SessionLine(rt)?.text, "Pondering", "Nothing read of its conversation yet")
        XCTAssertEqual(SessionLine(rt, glance: edits, agents: 3)?.text, "3 agents at work")

        rt.statusState = .done
        XCTAssertEqual(SessionLine(rt, glance: edits)?.words, "Done · 3 files +42 −8")
        XCTAssertEqual(SessionLine(rt, glance: edits)?.tone, .quiet, "Seen: still there, so that the list doesn't move")
        rt.needsAttention = true
        XCTAssertEqual(SessionLine(rt, glance: edits)?.tone, .done)
        XCTAssertEqual(SessionLine(rt, glance: glance { $0.said = "It was the cookie." })?.text, "It was the cookie.", "Without a change, what it said")
        rt.statusKind = TabRuntime.background; rt.statusDetail = "npm run dev"
        XCTAssertEqual(SessionLine(rt, glance: edits)?.words, "Still runs npm run dev")

        rt.statusKind = nil; rt.statusState = .error; rt.statusDetail = nil
        XCTAssertEqual(SessionLine(rt, glance: edits)?.tone, .failed)
    }

    func testAtRestItIsOneLine() {
        let said = glance { $0.said = "Done." }
        XCTAssertNil(SessionLine(TabRuntime(exited: true), glance: said))
        XCTAssertNil(SessionLine(TabRuntime(), glance: said), "It hasn't run since omux came up")
        XCTAssertNil(SessionLine(TabRuntime(provider: .claude, busy: true, statusState: .idle)), "Up, with nothing asked of it yet")
        XCTAssertEqual(SessionLine(TabRuntime(provider: .shell, busy: true), program: "npm run dev · localhost:5173")?.text, "npm run dev · localhost:5173")
    }

    func testWhatItWants() {
        func asks(_ detail: String, kind: String = "permission", _ question: String? = nil) -> String? {
            SessionLine(TabRuntime(provider: .claude, busy: true, statusState: .blocked, statusDetail: detail, statusKind: kind), question: question)?.words
        }
        XCTAssertEqual(asks("approve Bash: npm test -- auth"), "Wants to run npm test -- auth")
        XCTAssertEqual(asks("approve Edit: /p/src/login.ts"), "Wants to edit login.ts")
        XCTAssertEqual(asks("approve claude.ai Google Drive - search_files (MCP): report"), "Wants to use search files from claude.ai Google Drive")
        XCTAssertEqual(asks("permission prompt"), "Wants your permission")
        XCTAssertEqual(asks("approve plan"), "Has a plan to review")
        XCTAssertEqual(asks("approve AskUserQuestion: Which page?", "Which page?"), "Which page?")
        XCTAssertEqual(asks("approve AskUserQuestion: Which page?"), "Waits for your answer", "The first of several may have its answer")
    }

    private func claude(_ tool: String, _ input: [String: Any]) throws -> PermissionRequest {
        .claudeCode(try XCTUnwrap(ClaudeRequest(["tool_name": tool, "tool_input": input])))
    }

    private func codex(_ params: [String: Any]) throws -> PermissionRequest {
        let all = ["threadId": "thread", "turnId": "turn"].merging(params) { $1 }
        return .codex(try XCTUnwrap(CodexApproval(message: ["id": 1, "method": "item/commandExecution/requestApproval", "params": all])))
    }

    func testOnlyWhatIsReadInFullIsAnsweredInARow() throws {
        let short = try claude("Bash", ["command": "npm test -- auth", "description": "Run the tests"])
        XCTAssertTrue(short.brief)
        XCTAssertEqual(short.wish.code, "npm test -- auth", "The command itself, not what it is said to be for")
        XCTAssertFalse(try claude("Bash", ["command": "cd /tmp\nrm -rf x"]).brief, "Two lines")
        XCTAssertFalse(try claude("Bash", ["command": String(repeating: "a ", count: 70)]).brief, "Too long for a row")
        XCTAssertFalse(try claude("Bash", ["command": "npm i", "dangerouslyDisableSandbox": true]).brief, "It says more than its command")
        XCTAssertFalse(try claude("Edit", ["file_path": "/p/a.ts", "old_string": "a", "new_string": "b"]).brief, "A change is looked at first")
        XCTAssertTrue(try codex(["command": "npm test"]).brief)
        XCTAssertFalse(try codex(["command": "npm test", "reason": "Needs the network"]).brief, "The reason is read on the card")
    }

    func testNamesOfPrograms() {
        XCTAssertEqual(ShellPrograms.words(["node", "/opt/homebrew/bin/npm", "run", "dev"]), "npm run dev")
        XCTAssertEqual(ShellPrograms.words(["npm run dev", "", "", ""]), "npm run dev", "npm names itself")
        XCTAssertEqual(ShellPrograms.words(["/usr/bin/tail", "-f", "/var/log/system.log"]), "tail -f /var/log/system.log")
        XCTAssertEqual(ShellPrograms.words(["python3", "-m", "http.server"]), "python3 -m http.server")
        XCTAssertEqual(ShellPrograms.words(["/Library/Frameworks/Python.framework/Resources/Python.app/Contents/MacOS/Python", "-m", "http.server"]), "python3 -m http.server")
        XCTAssertNil(ShellPrograms.words([]))
        XCTAssertEqual(ProcessTree.arguments(of: getpid()).first.map { ($0 as NSString).lastPathComponent }?.isEmpty, false)
    }

    func testAListeningPortIsFound() throws {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        defer { close(socket) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let port = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw -> Int in
                guard Darwin.bind(socket, raw, length) == 0, listen(socket, 1) == 0, getsockname(socket, raw, &length) == 0 else { return 0 }
                return 1
            }
        } == 1 ? Int(address.sin_port.byteSwapped) : 0
        XCTAssertGreaterThan(port, 0)
        XCTAssertTrue(ProcessTree.listeningPorts(of: getpid()).contains(port))
    }

    func testAges() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func age(_ seconds: Double) -> String { SessionAge.words(now.addingTimeInterval(-seconds), now: now) }
        XCTAssertEqual([age(-5), age(59), age(61), age(3700), age(90_000), age(700_000), age(40_000_000)], ["now", "now", "1m", "1h", "1d", "1w", "1y"])
    }

    // MARK: Order

    func testWhatRunsIsListedFirst() {
        let tabs = ["a", "b", "c", "d"].map { TabItem(name: $0, command: "claude") }
        let up = TabRuntime(provider: .claude, busy: true, statusState: .done)
        let group = TabGroup(name: "p", tabs: tabs)
        let store = Store(testing: [group], runtime: [tabs[1].id: up, tabs[3].id: up, tabs[0].id: TabRuntime(exited: true)])
        XCTAssertEqual(store.runningFirst(tabs).map(\.name), ["b", "d", "a", "c"])
        XCTAssertEqual(store.runningFirst([tabs[0], tabs[2]]).map(\.name), ["a", "c"])

        // A session dropped right under the line comes before the others that don't run.
        let rows: [SidebarRow] = [.group(group), .tab(tabs[1], groupID: group.id), .tab(tabs[3], groupID: group.id),
                                  .resting(groupID: group.id, tabs: [tabs[0], tabs[2]]), .tab(tabs[0], groupID: group.id), .tab(tabs[2], groupID: group.id)]
        store.moveRows(rows, from: IndexSet(integer: 5), to: 4)
        XCTAssertEqual(store.runningFirst(store.groups[0].tabs).map(\.name), ["b", "d", "c", "a"])
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count)
    }

    func testTheMenuBarListsWhatWaitsTheLongestFirst() {
        let tabs = ["late", "early", "busy", "seen", "rest"].map { TabItem(name: $0, command: "claude") }
        func state(_ state: TabRuntime.StatusState, _ ago: Double) -> TabRuntime {
            TabRuntime(provider: .claude, lastActivity: Date().addingTimeInterval(-ago), busy: true, statusState: state)
        }
        let store = Store(testing: [TabGroup(name: "p", tabs: tabs)], runtime: [
            tabs[0].id: state(.blocked, 10), tabs[1].id: state(.blocked, 90), tabs[2].id: state(.working, 5), tabs[3].id: state(.done, 60), tabs[4].id: TabRuntime(exited: true)])
        let listing = MenuBarList.listing(in: store, feed: HomeFeed())
        func names(_ ids: [UUID]) -> [String] { ids.compactMap { store.tab($0)?.name } }
        XCTAssertEqual(names(listing.waiting), ["early", "late"])
        XCTAssertEqual(names(listing.others), ["busy", "seen"])
    }

    // MARK: Codex

    func testCodexIsFollowedByWhatItSays() {
        var builder = SessionGlance.Builder()
        let now = Date()
        func hear(_ method: String, _ item: [String: Any], turn: String = "1") -> Bool {
            builder.take(codex: method, ["threadId": "t", "turnId": turn, "item": item], at: now)
        }
        XCTAssertTrue(hear("item/started", ["id": "u", "type": "userMessage", "content": [["type": "text", "text": "make it faster"]]]))
        let change: [String: Any] = ["path": "/p/index.ts", "kind": ["type": "update"], "diff": "@@ -1,2 +1,3 @@\n a\n-b\n+c\n+d\n"]
        XCTAssertTrue(hear("item/started", ["id": "e", "type": "fileChange", "changes": [change]]))
        XCTAssertEqual(builder.glance.doing, "Editing index.ts")
        XCTAssertTrue(hear("item/completed", ["id": "e", "type": "fileChange", "status": "completed", "changes": [change]]))
        XCTAssertEqual([builder.glance.added, builder.glance.removed, builder.glance.files], [2, 1, 1])
        XCTAssertTrue(builder.take(codex: "turn/plan/updated", ["plan": [["step": "a", "status": "completed"], ["step": "b", "status": "inProgress"]]], at: now))
        XCTAssertEqual([builder.glance.step, builder.glance.steps], [2, 2])
        // One more message to a turn that runs doesn't begin another.
        XCTAssertTrue(hear("item/started", ["id": "v", "type": "userMessage", "content": [["type": "text", "text": "and smaller"]]]))
        XCTAssertEqual(builder.glance.files, 1)
        XCTAssertTrue(hear("item/completed", ["id": "m", "type": "agentMessage", "text": "It is twice as fast now."]))
        XCTAssertEqual(builder.glance.said, "It is twice as fast now.")
        XCTAssertFalse(hear("item/agentMessage/delta", [:]))
        XCTAssertTrue(hear("item/started", ["id": "w", "type": "userMessage", "content": [["type": "text", "text": "next"]]], turn: "2"))
        XCTAssertEqual(builder.glance.files, 0)
    }

    // MARK: Notifications

    func testANotificationAnswersOnlyWhatItAsked() throws {
        // Closed since: an answer that comes too late would open it.
        let id = UUID(), store = Store(testing: []), notifier = Notifier.shared
        defer { _ = notifier.ask(id, nil) }
        let request = try claude("Bash", ["command": "npm test"])
        let old = try XCTUnwrap(notifier.ask(id, .permission(request)))
        XCTAssertEqual(notifier.asked[id]?.question.buttons, ["Allow once", "Deny"])
        let new = try XCTUnwrap(notifier.ask(id, .permission(request)))
        XCTAssertNotEqual(old, new)
        notifier.answer(id, token: old, button: 0, in: store)
        XCTAssertEqual(notifier.asked[id]?.token, new, "An older notification answers nothing")
        notifier.answer(id, token: new, button: 0, in: store)
        XCTAssertNil(notifier.asked[id], "Answered once")

        XCTAssertNil(notifier.ask(id, .permission(try claude("Edit", ["file_path": "/p/a.ts", "old_string": "a", "new_string": "b"]))), "Looked at first")
        let one: [String: Any] = ["question": "Which page?", "options": [["label": "Setup"], ["label": "Guide"]]]
        func questions(_ list: [[String: Any]]) throws -> Notifier.Question {
            .choices(ClaudeInput(try XCTUnwrap(ClaudeRequest(["tool_name": "AskUserQuestion", "tool_input": ["questions": list]]))))
        }
        XCTAssertEqual(try questions([one]).buttons, ["Setup", "Guide"])
        XCTAssertEqual(try questions([one, one]).buttons, [], "Several are gone through on their card")
    }
}
