import XCTest
@testable import omux
@testable import OmuxCore

/// Messages to Codex over its app-server, against the stand-in in Fixtures/fake-codex.py.
final class CodexSendTests: XCTestCase {
    private var home: URL!

    @MainActor private func manager() throws -> CodexManager {
        guard (ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh").hasSuffix("/zsh") else {
            throw XCTSkip("Puts a fake codex on the login shell's PATH through ZDOTDIR")
        }
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let fake = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/fake-codex.py")
        try "codex() { exec /usr/bin/python3 \(Git.quote(fake.path)) \"$@\"; }\n"
            .write(to: home.appendingPathComponent(".zprofile"), atomically: true, encoding: .utf8)
        var env = ProcessInfo.processInfo.environment
        env["ZDOTDIR"] = home.path
        return CodexManager(environment: env)
    }

    override func tearDown() { if let home { try? FileManager.default.removeItem(at: home) } }

    @MainActor private func log(_ manager: CodexManager, _ tab: UUID) async throws -> [String] {
        let rows = try await manager.connection(for: tab).request("test/log")["log"] as? [[String: Any]] ?? []
        return rows.map { row in
            ([row["method"] as? String ?? ""] + (row["said"] as? [String] ?? []) + [row["target"] as? String].compactMap { $0 }).joined(separator: " ")
        }
    }

    @MainActor
    func testMessagesStartATurnThenSteerItInOrder() async throws {
        let manager = try manager(), tab = UUID()
        defer { manager.shutdown() }
        let launch = try await manager.prepare(tabID: tab, threadID: nil, cwd: "/tmp", name: "Test")
        XCTAssertTrue(manager.canSend(tab))
        // Sent together: the second must find the turn the first one started, before its event.
        async let one: Void = manager.send("first", tabID: tab)
        async let two: Void = manager.send("second", tabID: tab)
        _ = try await (one, two)
        XCTAssertNotNil(manager.turn(of: tab))
        // The turn ends without omux hearing of it: Codex turns the steer away, and only then
        // is the message sent as a new turn. It is never sent twice.
        _ = try await manager.connection(for: tab).request("test/finish", params: ["threadId": launch.threadID, "quietly": true])
        try await manager.send("third", tabID: tab)
        let log = try await log(manager, tab)
        XCTAssertEqual(Set(log.prefix(2)), log.first == "turn/start first" ? ["turn/start first", "turn/steer second"] : ["turn/start second", "turn/steer first"])
        XCTAssertEqual(log.dropFirst(2), ["turn/steer third", "turn/start third"])
    }

    /// Going back in a session that isn't up: its shell has the token of the connection that waits
    /// for it, and with another one its Codex is turned away.
    @MainActor
    func testACopyLeavesTheSessionsConnectionAlone() async throws {
        let manager = try manager(), tab = UUID()
        defer { manager.shutdown() }
        let waiting = manager.connection(for: tab)
        let copy = try await manager.fork("thread", through: "turn", for: tab, name: "Test")
        XCTAssertEqual(copy, "fake-fork-1")
        XCTAssertTrue(manager.connection(for: tab) === waiting)
        XCTAssertFalse(waiting.isReady)
        _ = try await manager.prepare(tabID: tab, threadID: copy, cwd: "/tmp", name: "Test")
        XCTAssertTrue(manager.connection(for: tab) === waiting)
        // Up, it is asked itself.
        _ = try await manager.fork(copy, through: "turn-2", for: tab, name: "Test")
        XCTAssertTrue(manager.connection(for: tab) === waiting && waiting.isReady)
        let log = try await log(manager, tab)
        XCTAssertEqual(log.filter { $0.hasPrefix("thread/fork") }, ["thread/fork \(copy) turn-2"])
    }

    @MainActor
    func testAConversationIsCalledWhatItsSessionIs() async throws {
        let manager = try manager(), tab = UUID()
        defer { manager.shutdown() }
        var session = "Session 3"
        let start = Task { try await manager.prepare(tabID: tab, threadID: nil, cwd: "/tmp", name: session) }
        // Named by its first message while Codex starts.
        await Task.yield()
        session = "Shell 2"
        let thread = try await start.value.threadID
        func name() async throws -> String? {
            (try await manager.connection(for: tab).request("thread/read", params: ["threadId": thread])["thread"] as? [String: Any])?["name"] as? String
        }
        func expect(_ expected: String, _ why: String = "", line: UInt = #line) async throws {
            for _ in 0..<50 where try await name() != expected { try await Task.sleep(for: .milliseconds(20)) }
            let name = try await name()
            XCTAssertEqual(name, expected, why, line: line)
        }
        try await expect("Shell 2")
        manager.rename(tab, to: "Fix the header", automatic: true)
        try await expect("Fix the header")
        manager.rename(tab, to: "Something else", automatic: true)
        try await Task.sleep(for: .milliseconds(200))
        try await expect("Fix the header", "it has a name by now")
        manager.rename(tab, to: "Mine")
        try await expect("Mine", "the user's own word counts")
    }

    /// A new login token is asked for when the old one has run out, not each time.
    @MainActor
    func testUsageIsReadWithTheLoginThereIs() async throws {
        let manager = try manager(), tab = UUID(), away = UUID()
        defer { manager.shutdown() }
        _ = try await manager.prepare(tabID: tab, threadID: nil, cwd: "/tmp", name: "Test")
        for _ in 0..<100 where manager.limits.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(manager.limits.map(\.percent), [12])
        for _ in 1...2 { await manager.refreshUsage() }
        let refreshes = try await manager.connection(for: tab).request("test/log")["refreshes"] as? Int
        XCTAssertEqual(refreshes, 1)
        // Only this account's main limit shows: not a model's own, nor what another machine's login has.
        func update(_ percent: Int, _ limit: Any, from owner: UUID) {
            manager.receive(["method": "account/rateLimits/updated", "params": ["rateLimits": ["limitId": limit, "primary": ["usedPercent": percent]]]], owner: owner)
        }
        update(90, "codex_other", from: tab)
        _ = manager.connection(for: away, host: "devbox")
        update(80, "codex", from: away)
        XCTAssertEqual(manager.limits.map(\.percent), [12])
        update(13, "codex", from: tab)
        XCTAssertEqual(manager.limits.map(\.percent), [13])
        update(14, NSNull(), from: tab)
        XCTAssertEqual(manager.limits.map(\.percent), [14])
    }

    /// A conversation shown only now hears of the steps that run, also of a command that goes on
    /// after its turn.
    @MainActor
    func testAConversationShownLaterHearsWhatRuns() async throws {
        let manager = try manager(), tab = UUID()
        defer { manager.shutdown() }
        let thread = try await manager.prepare(tabID: tab, threadID: nil, cwd: "/tmp", name: "Test").threadID
        func heard() -> [String] {
            var ids: [String] = []
            manager.listen(tab) { if case .activity(let step) = $0 { ids.append(step["id"] as? String ?? "") } }
            manager.listen(tab, nil)
            return ids
        }
        try await manager.send("work", tabID: tab)
        for (id, type) in [("done", "commandExecution"), ("command", "commandExecution"), ("edit", "fileChange")] {
            manager.receive(["method": "item/started", "params": ["threadId": thread, "turnId": "turn-1", "item": ["type": type, "id": id]]], owner: tab)
        }
        manager.receive(["method": "item/completed", "params": ["threadId": thread, "turnId": "turn-1", "item": ["type": "commandExecution", "id": "done"]]], owner: tab)
        XCTAssertEqual(heard(), ["command", "edit"])
        manager.receive(["method": "turn/completed", "params": ["threadId": thread, "turn": ["id": "turn-1", "status": "interrupted"]]], owner: tab)
        XCTAssertEqual(heard(), ["command"])
        var ended = false
        manager.listen(tab) { if case .ended = $0 { ended = true } }
        manager.close(tab)
        XCTAssertTrue(ended)
    }

    /// Codex itself forgets a command its reviewer refused.
    @MainActor
    func testARefusedStepStaysInTheConversation() async throws {
        let manager = try manager(), tab = UUID()
        defer { manager.shutdown() }
        let thread = try await manager.prepare(tabID: tab, threadID: nil, cwd: "/tmp", name: "Test").threadID
        try await manager.send("work", tabID: tab)
        for (id, verdict, status) in [("one", "denied", "declined"), ("two", "approved", "completed"), ("three", "denied", "completed")] {
            manager.receive(["method": "item/autoApprovalReview/completed", "params": [
                "threadId": thread, "turnId": "turn-1", "targetItemId": id, "review": ["status": verdict, "rationale": "Because."]]], owner: tab)
            manager.receive(["method": "item/completed", "params": [
                "threadId": thread, "turnId": "turn-1", "item": ["type": "commandExecution", "id": id, "status": status, "startedAtMs": 2000]]], owner: tab)
        }
        let items = try await manager.transcriptPage(threadID: thread, tabID: tab).items
        XCTAssertEqual(items.map { $0["type"] as? String }, ["userMessage", "commandExecution"])
        XCTAssertEqual(items.map { $0["refusal"] as? String }, [nil, "Because."])
        XCTAssertEqual(items.last?["turnId"] as? String, "turn-1")
    }

    /// The main turn stops at once, whatever becomes of its sub-agents and its goal.
    @MainActor
    func testStopReachesTheMainTurnFirst() async throws {
        let manager = try manager(), tab = UUID()
        defer { manager.shutdown() }
        let thread = try await manager.prepare(tabID: tab, threadID: nil, cwd: "/tmp", name: "Test").threadID
        try await manager.send("work", tabID: tab)
        func child(_ method: String) {
            manager.receive(["method": method, "params": ["threadId": "child", "turn": ["id": "child-turn", "status": "completed"]]], owner: tab)
        }
        manager.receive(["method": "thread/started", "params": ["thread": ["id": "child", "parentThreadId": thread]]], owner: tab)
        child("turn/started")
        manager.receive(["method": "thread/goal/updated", "params": ["threadId": thread, "goal": ["objective": "tests pass", "status": "active"]]], owner: tab)
        let stop = Task { try await manager.interrupt(tab) }
        for _ in 0..<100 where manager.turn(of: tab) != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(manager.turn(of: tab))
        // The sub-agent had ended when it was told to stop, which only shows now.
        child("turn/completed")
        do { try await stop.value; XCTFail("The goal goes on, and nobody would know") } catch { XCTAssertTrue(error.localizedDescription.hasPrefix("Codex couldn't pause its goal")) }
        XCTAssertEqual(manager.agents[tab]?.map(\.state), ["completed"])
    }

    /// Nor does the turn go on while Codex leaves the pause of the goal without an answer.
    @MainActor
    func testAGoalThatDoesntAnswerDoesntKeepTheTurnGoing() async throws {
        let manager = try manager(), tab = UUID()
        defer { manager.shutdown() }
        let thread = try await manager.prepare(tabID: tab, threadID: nil, cwd: "/tmp", name: "Test").threadID
        func goal(_ status: String) {
            manager.receive(["method": "thread/goal/updated", "params": ["threadId": thread, "goal": ["objective": "tests pass", "status": status]]], owner: tab)
        }
        _ = try await manager.connection(for: tab).request("test/silence", params: ["method": "thread/goal/set"])
        for late in [false, true] {
            try await manager.send("work", tabID: tab)
            goal("active")
            let began = ContinuousClock.now
            let stop = Task { try await manager.interrupt(tab) }
            for _ in 0..<500 where manager.turn(of: tab) != nil {
                try await Task.sleep(for: .milliseconds(10))
                // Codex got to it after all, and says so.
                if late, .now - began > .milliseconds(500) { goal("paused") }
            }
            XCTAssertNil(manager.turn(of: tab))
            XCTAssertLessThan(.now - began, .seconds(4))
            do { try await stop.value; XCTAssertTrue(late, "The goal goes on, and nobody would know") } catch { XCTAssertFalse(late, "\(error)") }
        }
    }

    /// What became of the messages omux was told Codex won't read, as "text, …" per call.
    @MainActor private final class Returned { var all: [String] = [] }

    @MainActor private func watch(_ manager: CodexManager) -> Returned {
        let returned = Returned()
        manager.onUnread = { _, messages, certain in returned.all.append(messages.map(\.text).joined(separator: ", ") + (certain ? "" : "?")) }
        return returned
    }

    /// Codex drops what it hasn't read when its turn is stopped, and says nothing of it.
    @MainActor
    func testAMessageCodexNeverReadComesBack() async throws {
        let manager = try manager(), tab = UUID(), returned = watch(manager)
        defer { manager.shutdown() }
        let launch = try await manager.prepare(tabID: tab, threadID: nil, cwd: "/tmp", name: "Test")
        try await manager.send("work", tabID: tab)
        try await manager.send("read this", tabID: tab)
        _ = try await manager.connection(for: tab).request("test/read", params: ["threadId": launch.threadID])
        try await manager.send("one more", tabID: tab)
        try await manager.send("and another", tabID: tab)
        try await manager.interrupt(tab)
        XCTAssertEqual(returned.all, ["one more, and another"], "not what it read, and once")
        // The next turn starts clean.
        try await manager.send("again", tabID: tab)
        try await manager.interrupt(tab)
        XCTAssertEqual(returned.all.count, 1)
    }

    /// Codex quits with messages on their way: its saved conversation has the ones it read.
    @MainActor
    func testACrashLosesNoMessage() async throws {
        let manager = try manager(), tab = UUID()
        _ = try await manager.prepare(tabID: tab, threadID: nil, cwd: "/tmp", name: "Test")
        try await manager.send("work", tabID: tab)
        try await manager.send("one more", tabID: tab)
        try await crash(manager, tab)
    }

    @MainActor
    func testACrashLosesNoMessageThatWaitsForAReview() async throws {
        let manager = try manager(), tab = UUID()
        _ = try await manager.prepare(tabID: tab, threadID: nil, cwd: "/tmp", name: "Test")
        try await manager.review(CodexPrompt.reviewTarget(nil), tabID: tab)
        let sending = Task { try await manager.send("one more", tabID: tab) }
        for _ in 0..<200 where !manager.holdsMessages(tab) { try await Task.sleep(for: .milliseconds(10)) }
        try await crash(manager, tab)
        try await sending.value
    }

    @MainActor private func crash(_ manager: CodexManager, _ tab: UUID) async throws {
        let returned = watch(manager)
        defer { manager.shutdown() }
        _ = try? await manager.connection(for: tab).request("test/crash")
        for _ in 0..<500 where returned.all.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(returned.all, ["one more"])
        XCTAssertFalse(manager.canSend(tab))
    }

    /// The saved conversation can't be read right after a crash. The message is given back, with a
    /// doubt, and looked up again once the session is back.
    @MainActor
    func testWhatCantBeLookedUpIsLookedUpAgain() async throws {
        let manager = try manager(), tab = UUID(), returned = watch(manager), saved = home.appendingPathComponent("saved.json")
        defer { manager.shutdown() }
        let launch = try await manager.prepare(tabID: tab, threadID: nil, cwd: "/tmp", name: "Test")
        try await manager.send("work", tabID: tab)
        try await manager.send("one more", tabID: tab)
        let good = try Data(contentsOf: saved)
        try Data("[".utf8).write(to: saved)
        _ = try? await manager.connection(for: tab).request("test/crash")
        for _ in 0..<500 where returned.all.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(returned.all, ["one more?"])
        try good.write(to: saved)
        _ = try await manager.prepare(tabID: tab, threadID: launch.threadID, cwd: "/tmp", name: "Test")
        for _ in 0..<500 where returned.all.count == 1 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(returned.all, ["one more?", "one more"])
    }

    /// Codex's terminal client comes and goes while Codex works on. It still has what waits: given
    /// back as well, a message would be there twice.
    @MainActor
    func testAttachingAgainGivesNothingBack() async throws {
        let manager = try manager(), tab = UUID(), returned = watch(manager)
        defer { manager.shutdown() }
        let thread = try await manager.prepare(tabID: tab, threadID: nil, cwd: "/tmp", name: "Test").threadID
        func attach() async throws {
            _ = try await manager.prepare(tabID: tab, threadID: thread, cwd: "/tmp", name: "Test")
            try await Task.sleep(for: .milliseconds(200))
        }
        try await manager.send("work", tabID: tab)
        try await manager.send("one more", tabID: tab)
        try await attach()
        _ = try await manager.connection(for: tab).request("test/read", params: ["threadId": thread])
        try await manager.send("and another", tabID: tab)
        try await attach()
        XCTAssertEqual(returned.all, [])
        try await manager.interrupt(tab)
        XCTAssertEqual(returned.all, ["and another"], "the one it never read, once")
        // One that waits for the end of a review goes out after it.
        try await manager.review(CodexPrompt.reviewTarget(nil), tabID: tab)
        let waiting = Task { try await manager.send("hold on", tabID: tab) }
        for _ in 0..<200 where !manager.holdsMessages(tab) { try await Task.sleep(for: .milliseconds(10)) }
        try await attach()
        _ = try await manager.connection(for: tab).request("test/finish", params: ["threadId": thread])
        try await waiting.value
        let log = try await log(manager, tab)
        XCTAssertEqual(log.last, "turn/start hold on")
        XCTAssertEqual(returned.all.count, 1)
    }

    /// A long conversation comes a page at a time, newest first.
    @MainActor
    func testAPageLeadsToTheOneBeforeIt() async throws {
        let manager = try manager(), tab = UUID()
        defer { manager.shutdown() }
        let items = (0..<150).map { ["type": "agentMessage", "id": "item-\($0)", "text": "\($0)"] }
        try JSONSerialization.data(withJSONObject: items).write(to: home.appendingPathComponent("saved.json"))
        let launch = try await manager.prepare(tabID: tab, threadID: nil, cwd: "/tmp", name: "Test")
        let newest = try await manager.transcriptPage(threadID: launch.threadID, tabID: tab)
        XCTAssertEqual(newest.items.compactMap { $0["text"] as? String }, (50..<150).map(String.init))
        let first = try await manager.transcriptPage(threadID: launch.threadID, tabID: tab, before: XCTUnwrap(newest.older))
        XCTAssertEqual(first.items.compactMap { $0["text"] as? String }, (0..<50).map(String.init))
        XCTAssertNil(first.older)
    }

    /// A session closed at work: Codex stops, instead of reading on where nobody sees it.
    @MainActor
    func testClosingASessionStopsItsTurn() async throws {
        let manager = try manager(), tab = UUID(), returned = watch(manager)
        defer { manager.shutdown() }
        _ = try await manager.prepare(tabID: tab, threadID: nil, cwd: "/tmp", name: "Test")
        try await manager.send("work", tabID: tab)
        try await manager.send("one more", tabID: tab)
        manager.close(tab)
        for _ in 0..<500 where returned.all.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(returned.all, ["one more"])
        try await Task.sleep(for: .seconds(1))
        let saved = try String(contentsOf: home.appendingPathComponent("saved.json"), encoding: .utf8)
        XCTAssertFalse(saved.contains("one more"))
    }

    /// omux quits: there is no time to look anything up.
    @MainActor
    func testQuittingGivesBackWhatWaits() async throws {
        let manager = try manager(), tab = UUID(), returned = watch(manager)
        _ = try await manager.prepare(tabID: tab, threadID: nil, cwd: "/tmp", name: "Test")
        try await manager.send("work", tabID: tab)
        try await manager.send("one more", tabID: tab)
        for _ in 0..<100 where manager.turn(of: tab) == nil { try await Task.sleep(for: .milliseconds(10)) }
        manager.shutdown()
        XCTAssertEqual(returned.all, ["one more"])
    }

    /// What comes back leaves the conversation and stands in the box, before what was written since.
    @MainActor
    func testWhatCodexDidntReadGoesBackInTheBox() {
        let tab = TabItem(name: "a"), store = Store(testing: [TabGroup(name: "p", tabs: [tab])])
        store.selectedTabID = tab.id
        defer { ComposeDrafts.text[tab.id] = nil; ComposeDrafts.save() }
        let model = TranscriptModels.shared.model(for: tab, provider: .codex, claudeFile: { nil }, codexThread: { nil })
        let messages = ["look \"/tmp/shot.png\"", "and this"].enumerated().map { CodexManager.Message(id: "omux-\($0.offset)", text: $0.element) }
        for message in messages { model.echo(message.text, queued: true); model.nameEcho(message.text, message.id) }
        ComposeDrafts.text[tab.id] = "draft"
        // It may have read it: nothing moves until that is known.
        store.returnFromCodex(messages, tab.id, certain: false)
        XCTAssertEqual(ComposeDrafts.text[tab.id], "draft")
        XCTAssertTrue(model.hasQueuedEchoes)
        store.returnFromCodex(messages, tab.id)
        XCTAssertEqual(ComposeDrafts.text[tab.id], "look \"/tmp/shot.png\"\n\nand this\n\ndraft")
        XCTAssertFalse(model.hasQueuedEchoes)
        XCTAssertEqual(PromptDelivery.shared.notice(tab.id), "Codex stopped before it read your messages. They're back in the box.")
    }

    @MainActor
    func testAReviewTakesNoMessageAndWaitsForTheTurn() async throws {
        let manager = try manager(), tab = UUID()
        defer { manager.shutdown() }
        let launch = try await manager.prepare(tabID: tab, threadID: nil, cwd: "/tmp", name: "Test")
        try await manager.send("work", tabID: tab)
        do { try await manager.review(CodexPrompt.reviewTarget(nil), tabID: tab); XCTFail("Reviewed during a turn") } catch {}
        _ = try await manager.connection(for: tab).request("test/finish", params: ["threadId": launch.threadID])
        for _ in 0..<100 where manager.turn(of: tab) != nil { try await Task.sleep(for: .milliseconds(10)) }
        // What is written during a review goes out after it, in order.
        let returned = watch(manager)
        try await manager.review(CodexPrompt.reviewTarget(nil), tabID: tab)
        func send(_ texts: String...) async throws -> [Task<Void, Error>] {
            var tasks: [Task<Void, Error>] = []
            for text in texts { tasks.append(Task { try await manager.send(text, tabID: tab) }); await Task.yield() }
            for _ in 0..<200 where !manager.holdsMessages(tab) { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(manager.holdsMessages(tab))
            return tasks
        }
        let sent = try await send("hold on", "and this")
        _ = try await manager.connection(for: tab).request("test/finish", params: ["threadId": launch.threadID])
        for task in sent { try await task.value }
        XCTAssertFalse(manager.holdsMessages(tab))
        var log = try await log(manager, tab)
        XCTAssertEqual(log, ["turn/start work", "review/start uncommittedChanges", "turn/steer hold on", "turn/start hold on", "turn/steer and this"])

        // Stopped, it gives back what waited, and nothing starts again.
        try await manager.interrupt(tab)
        returned.all = []
        try await manager.review(CodexPrompt.reviewTarget(nil), tabID: tab)
        let kept = try await send("one", "two")
        try await manager.interrupt(tab)
        for task in kept { try await task.value }
        XCTAssertEqual(returned.all, ["one, two"])
        XCTAssertNil(manager.turn(of: tab))
        log = try await self.log(manager, tab)
        XCTAssertEqual(log.suffix(2), ["review/start uncommittedChanges", "turn/steer one"])
    }

    /// The model isn't asked in the turn of a "!" command. Codex takes a message into it, saves it
    /// and never answers.
    @MainActor
    func testAMessageWaitsForTheUsersOwnCommand() async throws {
        let manager = try manager(), tab = UUID(), returned = watch(manager)
        defer { manager.shutdown() }
        let thread = try await manager.prepare(tabID: tab, threadID: nil, cwd: "/tmp", name: "Test").threadID
        func command() async throws {
            _ = try await manager.connection(for: tab).request("test/shell", params: ["threadId": thread])
            for _ in 0..<200 where manager.turn(of: tab) == nil { try await Task.sleep(for: .milliseconds(10)) }
            try await Task.sleep(for: .milliseconds(50))
        }
        func send(_ text: String) async throws -> Task<Void, Error> {
            let task = Task { try await manager.send(text, tabID: tab) }
            for _ in 0..<200 where !manager.holdsMessages(tab) { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(manager.holdsMessages(tab))
            return task
        }
        try await command()
        let sent = try await send("what does it print?")
        _ = try await manager.connection(for: tab).request("test/finish", params: ["threadId": thread])
        try await sent.value
        // Beside a turn that works the command changes nothing.
        try await command()
        try await manager.send("and this", tabID: tab)
        let log = try await log(manager, tab)
        XCTAssertEqual(log, ["turn/start what does it print?", "turn/steer and this"])
        // Stopped, the command gives back what waited.
        try await manager.interrupt(tab)
        returned.all = []
        try await command()
        let kept = try await send("later")
        try await manager.interrupt(tab)
        try await kept.value
        XCTAssertEqual(returned.all, ["later"])
    }

    @MainActor
    func testAForkStartsFromTheOtherConversation() async throws {
        let manager = try manager(), tab = UUID()
        defer { manager.shutdown() }
        let launch = try await manager.prepare(tabID: tab, threadID: nil, cwd: "/tmp", name: "Copy", continuing: true,
                                               fork: CodexFork(thread: "source", turn: "turn-7"))
        XCTAssertEqual(launch.threadID, "fake-fork-1")
        let log = try await log(manager, tab)
        XCTAssertEqual(log, ["thread/fork source turn-7"])
    }

    func testWhatGoesStraightToCodex() throws {
        XCTAssertFalse(CodexPrompt.needsTerminal("fix it"))
        XCTAssertTrue(CodexPrompt.needsTerminal("/status"))
        XCTAssertTrue(CodexPrompt.needsTerminal("!ls"))
        XCTAssertEqual(CodexPrompt.Command("/compact"), .compact)
        XCTAssertNil(CodexPrompt.Command("/compact now"))
        XCTAssertEqual(CodexPrompt.Command("/review"), .review(nil))
        XCTAssertEqual(CodexPrompt.Command("/review only the parser"), .review("only the parser"))
        XCTAssertNil(CodexPrompt.Command("/reviewer"))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let shot = folder.appendingPathComponent("shot.png").path, scan = folder.appendingPathComponent("scan.tiff").path
        for path in [shot, scan] { FileManager.default.createFile(atPath: path, contents: Data([1])) }
        let text = "look \(shot) \(shot) \(scan) /nowhere/x.png"
        let input = CodexPrompt.input(text)
        XCTAssertEqual(input.map { $0["type"] as? String }, ["text", "localImage"])
        XCTAssertEqual(input.first?["text"] as? String, text)
        XCTAssertEqual(input.last?["path"] as? String, shot)
        XCTAssertEqual(CodexPrompt.input(text, local: false).count, 1, "Another machine doesn't have this Mac's files")
    }
}

private extension CodexManager {
    func send(_ text: String, tabID: UUID) async throws {
        try await send(Message(id: SessionTranscript.newMessageID(), text: text), tabID: tabID)
    }
}
