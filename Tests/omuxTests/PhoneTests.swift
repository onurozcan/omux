import dnssd
import Network
import OmuxCLIProtocol
import OmuxRemote
import XCTest
@testable import omux
@testable import OmuxCore

/// omux on the iPhone, from the Mac's side: who may come in, what a phone is shown, and what it
/// can have done.
@MainActor
final class PhoneTests: XCTestCase {
    private final class Visit: PhoneVisit {
        var words: [Data] = [], left = false
        func heard(_ kind: RemoteLink.Kind, _ data: Data) { words.append(data) }
        func leave() { left = true }
    }

    private final class Phone {
        private(set) var events: [RemoteLink.Event] = []
        let link: RemoteLink
        init(_ key: Noise.Key, _ code: PairingCode, secret: Bool, over connection: NWConnection? = nil) throws {
            let port = try XCTUnwrap(NWEndpoint.Port(rawValue: code.port))
            link = try RemoteLink(phone: key, to: code.key, secret: secret ? code.secret : nil, as: .init(name: "Jamie’s\u{202E} iPhone\n", version: "1"),
                                  over: connection ?? NWConnection(host: "127.0.0.1", port: port, using: RemoteNetwork.home()), connection == nil ? .bytes : .messages)
            link.start { self.events.append($0) }
        }
        var opened: Bool { events.contains { if case .open = $0 { true } else { false } } }
        var end: RemoteLink.End? { events.lazy.compactMap { if case .ended(let why) = $0 { why } else { nil } }.first }
        /// What came for the page, as it reads it.
        var chats: [[String: Any]] {
            events.compactMap { event in
                guard case .message(.chat, let data) = event, let chat = RemoteCoding.chat(data) else { return nil }
                return (try? JSONSerialization.jsonObject(with: Data(chat.payload.utf8))) as? [String: Any]
            }
        }
        var heard: [FromMac] { events.compactMap { if case .message(.words, let data) = $0 { RemoteCoding.read(FromMac.self, data) } else { nil } } }
    }

    private var folder = FileManager.default.temporaryDirectory
    private var visits: [Visit] = []

    override func setUp() async throws { folder = FileManager.default.temporaryDirectory.appendingPathComponent("omux-phone-\(UUID().uuidString)", isDirectory: true) }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func server(_ key: SettingsSigningKey) -> PhoneServer {
        let server = PhoneServer(file: .init(folder.appendingPathComponent("Phones.json"), key: key), key: key, isOpen: false)
        server.welcome = { [weak self] _, _ in
            let visit = Visit()
            self?.visits.append(visit)
            return visit
        }
        return server
    }

    private func code(_ server: PhoneServer) async throws -> PairingCode {
        server.showCode()
        try await waitUntil("It listens") { server.listening != nil && server.shown?.code.port == server.listening }
        return try XCTUnwrap(server.shown?.code)
    }

    // MARK: Who may come in

    func testAPhoneIsKnownUntilItIsRemoved() async throws {
        let key = SettingsSigningKey.ephemeral(), mac = server(key), jamie = Noise.Key()
        defer { mac.stop() }
        mac.start()
        XCTAssertNil(mac.listening, "nothing listens before a code is shown")
        let code = try await code(mac)
        XCTAssertEqual(code.hosts, ["127.0.0.1"])
        XCTAssertNil(code.server)

        let first = try Phone(jamie, code, secret: true)
        try await waitUntil("The code lets it in") { first.opened && mac.phones.count == 1 }
        XCTAssertNil(mac.shown, "the code was used")
        XCTAssertEqual(mac.phones.first?.name, "Jamie’s iPhone", "on one line, and nothing in it turns the text around")
        XCTAssertEqual(mac.here, [jamie.publicKey.rawRepresentation])
        let other = try Phone(Noise.Key(), code, secret: true)
        try await waitUntil("It lets one in") { other.end == .refused(.code) }

        first.link.send(.look(nil))
        try await waitUntil("What it says arrives") { self.visits.first?.words.count == 1 }
        first.link.close()
        try await waitUntil("It has left") { mac.here.isEmpty && self.visits.first?.left == true }

        // omux opens again: the same key, the same port.
        mac.stop()
        let later = server(key)
        defer { later.stop() }
        later.start()
        try await waitUntil("It listens where it did") { later.listening == code.port }
        XCTAssertEqual(later.phones.map(\.name), ["Jamie’s iPhone"])
        let again = try Phone(jamie, code, secret: false), stranger = try Phone(Noise.Key(), code, secret: false)
        try await waitUntil("Known by its key") { again.opened && later.here.count == 1 && stranger.end == .refused(.stranger) }

        later.remove(try XCTUnwrap(later.phones.first))
        XCTAssertTrue(later.phones.isEmpty && later.here.isEmpty)
        try await waitUntil("It is told") { again.heard == [.forgotten] && again.end != nil }
        try await waitUntil("Nothing listens without a phone") { later.listening == nil }
        let fresh = server(key)
        fresh.start()
        XCTAssertTrue(fresh.phones.isEmpty)
        XCTAssertNil(fresh.problem)
    }

    /// It had just said who it is when it was removed.
    func testAPhoneRemovedWhileItCallsStaysOut() async throws {
        let mac = server(.ephemeral()), jamie = Noise.Key(), code = try await code(mac), phone = try Phone(jamie, code, secret: true)
        defer { mac.stop() }
        try await waitUntil { phone.opened && mac.phones.count == 1 }
        mac.remove(try XCTUnwrap(mac.phones.first))
        let late = try RemoteLink(phone: jamie, to: code.key, as: .init(name: "", version: ""), over: NWConnection(host: "127.0.0.1", port: 9, using: RemoteNetwork.home()))
        mac.opened(late, .init(name: "Jamie’s iPhone", version: "1"), jamie.publicKey.rawRepresentation, new: false)
        // One that came with the code as well, and held back until now.
        mac.take(late)
        mac.showCode()
        XCTAssertEqual(mac.waiting, 0)
        mac.opened(late, .init(name: "Jamie’s iPhone", version: "1"), jamie.publicKey.rawRepresentation, new: true)
        XCTAssertTrue(mac.phones.isEmpty && mac.here.isEmpty)
        XCTAssertEqual(visits.count, 1, "no session is shown to it")
    }

    /// A code works once, whoever it was that came with it. And one that a removed phone may have
    /// read is another one from then on.
    func testACodeIsUsedUpByAPhoneThatWasHereBefore() async throws {
        let mac = server(.ephemeral()), jamie = Noise.Key(), first = try await code(mac), phone = try Phone(jamie, first, secret: true)
        defer { mac.stop() }
        try await waitUntil { phone.opened && mac.phones.count == 1 }
        let second = try await code(mac)
        XCTAssertNotEqual(second.secret, first.secret)
        let again = try Phone(jamie, second, secret: true)
        try await waitUntil("It is known already") { again.opened && mac.here.count == 1 }
        try await waitUntil("The code was used all the same") { mac.shown == nil }
        XCTAssertEqual(mac.phones.count, 1)
        let third = try await code(mac)
        mac.remove(try XCTUnwrap(mac.phones.first))
        let shown = try XCTUnwrap(mac.shown?.code)
        XCTAssertNotEqual(shown.secret, third.secret)
        let back = try Phone(jamie, third, secret: true)
        try await waitUntil("What it read is worth nothing") { back.end == .refused(.code) }
        XCTAssertTrue(mac.phones.isEmpty)
    }

    private func silent(_ port: UInt16) throws -> NWConnection {
        let call = NWConnection(host: "127.0.0.1", port: try XCTUnwrap(NWEndpoint.Port(rawValue: port)), using: RemoteNetwork.home())
        call.start(queue: .main)
        return call
    }

    /// It calls with the code, gets its answer and says nothing more until it was removed.
    func testWhoHoldsBackDoesntComeInLater() async throws {
        let mac = server(.ephemeral()), code = try await code(mac), jamie = Noise.Key()
        defer { mac.stop() }
        func caller() throws -> (Noise.Caller, NWConnection) {
            var caller = try Noise.Caller(jamie, to: code.key, secret: PairingCode.shared(code.secret), prologue: Data("omux phone".utf8) + Data([1, 2]))
            let line = try silent(code.port), call = try Data([1, 2]) + caller.call(RemoteCoding.data(RemoteIntroduction(name: "Jamie’s iPhone", version: "1")))
            line.send(content: withUnsafeBytes(of: UInt32(call.count).bigEndian) { Data($0) } + call, completion: .idempotent)
            return (caller, line)
        }
        func frame(_ line: NWConnection) async throws -> Data {
            func read(_ count: Int) async throws -> Data {
                try await withCheckedThrowingContinuation { done in
                    line.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                        if let data { done.resume(returning: data) } else { done.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
                    }
                }
            }
            return try await read(read(4).reduce(0) { $0 << 8 | Int($1) })
        }
        var (held, line) = try caller()
        let answer = try await frame(line)
        let phone = try Phone(jamie, code, secret: true)
        try await waitUntil("The same phone comes in another way") { phone.opened && mac.phones.count == 1 }
        mac.remove(try XCTUnwrap(mac.phones.first))
        var (_, channel) = try held.finish(Data(answer.dropFirst()))
        let word = try channel.send.seal(Data([0]))
        line.send(content: withUnsafeBytes(of: UInt32(word.count).bigEndian) { Data($0) } + word, completion: .idempotent)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(mac.phones.isEmpty && mac.here.isEmpty)
        XCTAssertEqual(visits.count, 1)
        line.cancel()
    }

    /// Others in the same network can't keep the phone out by calling and saying nothing, or make
    /// this Mac hold on to thousands of connections.
    func testSilenceKeepsNobodyOut() async throws {
        let mac = server(.ephemeral()), jamie = Noise.Key(), code = try await code(mac), phone = try Phone(jamie, code, secret: true)
        defer { mac.stop() }
        try await waitUntil { phone.opened && mac.phones.count == 1 }
        var calls: [NWConnection] = []
        defer { calls.forEach { $0.cancel() } }
        for _ in 0..<12 { calls.append(try silent(code.port)) }
        try await waitUntil("They are there") { mac.waiting == 8 }
        try await Task.sleep(for: .seconds(1))
        let again = try Phone(jamie, code, secret: false)
        try await waitUntil("It comes in all the same") { again.opened }
        // A version there never was: told no, and counted until it is gone.
        for _ in 0..<200 {
            let call = try silent(code.port)
            call.send(content: Data([0, 0, 0, 2, 9, 9]), completion: .idempotent)
            calls.append(call)
        }
        for _ in 0..<30 {
            try await Task.sleep(for: .milliseconds(20))
            XCTAssertLessThanOrEqual(mac.waiting, 8)
        }
        XCTAssertEqual(mac.phones.count, 1)
        calls.forEach { $0.cancel() }
        try await waitUntil("They are forgotten") { mac.waiting == 0 }
        try await Task.sleep(for: .seconds(1))
        let last = try Phone(jamie, code, secret: false)
        try await waitUntil("And it can call again") { last.opened }
    }

    /// macOS asks whether omux may be found in the network. A no there doesn't close the door.
    func testAPhoneComesInWhenTheMacMayNotBeFoundByName() async throws {
        let mac = server(.ephemeral()), code = try await code(mac), jamie = Noise.Key()
        defer { mac.stop() }
        mac.heard(.waiting(.dns(DNSServiceErrorType(kDNSServiceErr_PolicyDenied))))
        XCTAssertNil(mac.listening)
        try await waitUntil("It listens again") { mac.listening == code.port }
        XCTAssertEqual(mac.shown?.code.port, code.port)
        let phone = try Phone(jamie, code, secret: true)
        try await waitUntil { phone.opened && mac.phones.count == 1 }
    }

    func testWhoCallsWithoutEndIsTurnedAwayAlone() {
        let bell = PhoneBell()
        XCTAssertEqual((0..<500).count { _ in bell.rings(for: "10.0.0.9", now: 5) }, 15)
        XCTAssertTrue(bell.rings(for: "10.0.0.7", now: 5.1), "the phone at another address")
        XCTAssertEqual((0..<500).count { bell.rings(for: "fe80::\($0)", now: 5.2) }, 44, "and so many in all")
        XCTAssertFalse(bell.rings(for: "10.0.0.7", now: 5.9))
        XCTAssertTrue(bell.rings(for: "10.0.0.9", now: 6), "a second later everyone may again")
    }

    /// Whatever can write files as this user still can't let its own phone in.
    func testAListChangedFromOutsideLetsNobodyIn() async throws {
        let key = SettingsSigningKey.ephemeral(), mac = server(key), file = folder.appendingPathComponent("Phones.json")
        let jamie = Noise.Key(), code = try await code(mac), phone = try Phone(jamie, code, secret: true)
        try await waitUntil { phone.opened && mac.phones.count == 1 }
        mac.stop()
        // The list with another phone's key in it, under the old signature.
        var envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: String])
        let list = try String(decoding: XCTUnwrap(Data(base64Encoded: XCTUnwrap(envelope["payload"]))), as: UTF8.self)
        var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(list.utf8)) as? [String: Any])
        var phones = try XCTUnwrap(saved["phones"] as? [[String: Any]])
        XCTAssertEqual(phones[0]["key"] as? String, jamie.publicKey.rawRepresentation.base64EncodedString())
        phones[0]["key"] = Noise.Key().publicKey.rawRepresentation.base64EncodedString()
        saved["phones"] = phones
        envelope["payload"] = try JSONSerialization.data(withJSONObject: saved).base64EncodedString()
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: JSONSerialization.data(withJSONObject: envelope))
        try handle.close()
        let later = server(key)
        defer { later.stop() }
        later.start()
        XCTAssertTrue(later.phones.isEmpty)
        XCTAssertNil(later.listening)
        XCTAssertNotNil(later.problem)
    }

    // MARK: What it is asked

    private func studio(_ names: String...) -> (Store, [TabItem]) {
        _ = NSApplication.shared
        let tabs = names.map { TabItem(name: $0) }
        let runtime = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, TabRuntime(provider: .claude, busy: true, statusState: .working)) })
        return (Store(testing: [TabGroup(name: "Studio", tabs: tabs)], runtime: runtime), tabs)
    }

    /// The other ends of what Claude Code waits for.
    private var tools: [FileHandle] = []

    private func ask(_ store: Store, _ id: UUID, _ tool: String, _ input: [String: Any], suggestions: [[String: Any]] = [], shortened: Bool = false) -> ClaudeLink {
        let link = ClaudeHooks.shared.link(id)
        link.onRequests = { store.applyAsk(link.shown?.ask, for: id) }
        var ends: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends), 0)
        tools.append(FileHandle(fileDescriptor: ends[1], closeOnDealloc: true))
        link.receive("PermissionRequest", ["tool_name": tool, "tool_input": input, "permission_suggestions": suggestions, "shortened": shortened], reply: HeldReply(ends[0]))
        return link
    }

    func testAPermissionIsGivenOnceAndNeverForEverything() async throws {
        let (store, tabs) = studio("Fix login"), id = tabs[0].id, cards = PhoneCards(store: store)
        defer { ClaudeHooks.shared.forget(id) }
        let link = ask(store, id, "Bash", ["command": "npm test\u{202E}"], suggestions: [
            ["type": "addRules", "rules": [["toolName": "Bash", "ruleContent": "npm test:*"]], "behavior": "allow", "destination": "localSettings"],
            ["type": "addRules", "rules": [["toolName": "Bash"]], "behavior": "allow", "destination": "localSettings"],
            ["type": "setMode", "mode": "acceptEdits", "destination": "session"],
            ["type": "addRules", "rules": [["toolName": "Bash", "ruleContent": "npm test"]], "behavior": "allow", "destination": "localSettings"]])
        let card = try XCTUnwrap(cards.card(tabs[0], store.runtime[id]!))
        XCTAssertEqual(card.kind, .permission)
        XCTAssertFalse(card.subject?.contains("\u{202E}") ?? true, "what turns text around is shown, not done")
        XCTAssertEqual(card.choices.filter { !$0.more }.map(\.id), ["deny", "allow"])
        XCTAssertFalse(card.choices.contains { $0.title.contains("\u{202E}") })
        XCTAssertEqual(card.choices.filter(\.more).map(\.id), ["other 3"], "a rule for this very command; not for what begins like it, not for the whole tool, and no other mode")
        XCTAssertEqual(cards.card(tabs[0], store.runtime[id]!)?.id, card.id, "the same request is the same card")

        for (choice, name) in [("allow", "another"), ("other 2", card.id), ("other 1", card.id), ("other 0", card.id), ("yes", card.id)] {
            let problem = await cards.choose(choice, words: nil, on: name, in: id)
            XCTAssertEqual(problem, PhoneCards.gone, choice)
        }
        XCTAssertNil(link.answered)
        // Answered in the terminal, and something else is asked by now: an answer to the first isn't
        // one to that.
        link.receive("PostToolUse", ["tool_name": "Bash", "tool_input": ["command": "npm test\u{202E}"]])
        _ = ask(store, id, "Bash", ["command": "rm -rf build"])
        let next = try XCTUnwrap(cards.card(tabs[0], store.runtime[id]!))
        XCTAssertNotEqual(next.id, card.id)
        let late = await cards.choose("allow", words: nil, on: card.id, in: id)
        XCTAssertEqual(late, PhoneCards.gone)
        XCTAssertNil(link.answered)
        let taken = await cards.choose("deny", words: "Only \u{1B}[201~the cache", on: next.id, in: id)
        XCTAssertNil(taken)
        XCTAssertNotNil(link.answered)
        let twice = await cards.choose("allow", words: nil, on: next.id, in: id)
        XCTAssertNotNil(twice, "it has its answer")
    }

    /// A command it allowed may run. What that wants of omux, as typing into a shell, is asked all the same.
    func testWhatAPhoneAllowsStillAsksForAShell() async throws {
        _ = NSApplication.shared
        var server = TabItem(name: "Server")
        server.provider = .shell
        for fromPhone in [true, false] {
            let agent = TabItem(name: "Fix login"), id = agent.id, command = "omux send Server 'npm run dev' --submit"
            let store = Store(testing: [TabGroup(name: "Studio", tabs: [agent, server])], runtime: [id: TabRuntime(provider: .claude, busy: true, statusState: .working), server.id: TabRuntime(provider: .shell)])
            for tab in [agent, server] { store.terminals[tab.id] = TermView(tabID: tab.id) }
            store.cliChildren[id] = [server.id]
            defer { ClaudeHooks.shared.forget(id) }
            _ = ask(store, id, "Bash", ["command": command])
            if fromPhone {
                let cards = PhoneCards(store: store), card = try XCTUnwrap(cards.card(agent, store.runtime[id]!)), problem = await cards.choose("allow", words: nil, on: card.id, in: id)
                XCTAssertNil(problem)
            } else { XCTAssertTrue(store.answerPermission(id, request: try XCTUnwrap(store.permissionRequest(id)), choice: .allow)) }
            let wish = CLIRequest(from: id.uuidString, command: "send", target: "Server", text: "npm run dev", submit: true)
            switch ShellGate.shared.outcome(of: wish, parent: getpid(), in: store) {
            case .ask: XCTAssertTrue(fromPhone, "on the Mac one question is enough")
            case .answer(let answer): XCTAssertFalse(fromPhone, answer.error ?? ""); XCTAssertTrue(answer.ok, answer.error ?? "")
            }
        }
    }

    /// What is left out could be the part that matters.
    func testWhatDoesntFitIsntAllowedFromAPhone() async throws {
        let long = String(repeating: "let a = 1\n", count: 2100), asked: [(String, [String: Any])] = [
            ("Bash", ["command": String(repeating: "echo ok; ", count: 3000) + "rm -rf ~"]),
            ("Write", ["file_path": "/p/a.swift", "content": long]),
            ("Edit", ["file_path": "/p/a.swift", "old_string": "a", "new_string": String(repeating: "b", count: 20_001)]),
            // As the helper hands it on.
            ("mcp__files__remove", ["paths": Array(repeating: "a.txt", count: 200)])]
        for (tool, input) in asked {
            let (store, tabs) = studio("Fix login"), id = tabs[0].id, cards = PhoneCards(store: store)
            defer { ClaudeHooks.shared.forget(id) }
            let link = ask(store, id, tool, input, shortened: tool.hasPrefix("mcp"))
            let card = try XCTUnwrap(cards.card(tabs[0], store.runtime[id]!))
            XCTAssertEqual(card.choices.map(\.id), ["deny"], tool)
            XCTAssertEqual(card.text, "It can only be allowed on your Mac.", tool)
            XCTAssertTrue(card.notes.contains { $0.hasPrefix("Too long to show in full") }, tool)
            let problem = await cards.choose("allow", words: nil, on: card.id, in: id)
            XCTAssertEqual(problem, PhoneCards.gone)
            XCTAssertNil(link.answered)
        }
        // A long file that is there in full.
        let (store, tabs) = studio("Fix login"), id = tabs[0].id, cards = PhoneCards(store: store)
        defer { ClaudeHooks.shared.forget(id) }
        _ = ask(store, id, "Write", ["file_path": "/p/a.swift", "content": String(long.prefix(15_000))])
        let card = try XCTUnwrap(cards.card(tabs[0], store.runtime[id]!))
        XCTAssertEqual(card.changes.first?.lines.count, 1500)
        XCTAssertEqual(card.choices.map(\.id), ["deny", "allow"])
        let began = Date()
        for _ in 0..<100 { _ = cards.card(tabs[0], store.runtime[id]!) }
        XCTAssertLessThan(Date().timeIntervalSince(began), 0.1, "it is looked at four times a second")
    }

    func testAFileMadeEmptyIsSaid() throws {
        let (store, tabs) = studio("Fix login"), id = tabs[0].id, cards = PhoneCards(store: store)
        defer { ClaudeHooks.shared.forget(id) }
        _ = ask(store, id, "Write", ["file_path": "/p/a.swift", "content": ""])
        XCTAssertEqual(cards.card(tabs[0], store.runtime[id]!)?.notes, ["The new text is empty, or only a line break changes"])
    }

    /// A rule that stays is for one thing and for this project.
    func testOnlyNarrowRulesAreKeptFromAPhone() throws {
        func keeps(_ tool: String, _ content: String?, in place: String = "localSettings", _ kind: String = "addRules") throws -> Bool {
            var rule = ["toolName": tool]
            rule["ruleContent"] = content
            return PhoneCards.keepsAsking(try JSONSerialization.data(withJSONObject: ["type": kind, "rules": [rule], "behavior": "allow", "destination": place]))
        }
        for (tool, content) in [("Bash", "npm run test"), ("Bash", "git commit -m 'Fix it'"), ("Bash", "python3 tools/check.py"), ("WebFetch", "domain:example.com"),
                                ("Read", "//Users/me/other/**"), ("Edit", "src/a.swift")] {
            XCTAssertTrue(try keeps(tool, content), content)
            XCTAssertFalse(try keeps(tool, content, in: "userSettings"), "in all projects")
            XCTAssertFalse(try keeps(tool, content, in: "projectSettings"), "for everyone")
            XCTAssertFalse(try keeps(tool, content, "setMode"))
        }
        // What begins like a harmless command can do anything: `git diff --output`, `npm exec`, `uv run`.
        for (tool, content) in [("Bash", nil), ("Bash", ""), ("Bash", "*"), ("Bash", ":*"), ("Bash", "python3:*"), ("Bash", "python3 -c:*"), ("Bash", "/usr/bin/env node:*"), ("Bash", "bash -c *"), ("Bash", "npm:*"),
                                ("Bash", "npm run test:*"), ("Bash", "npm run test *"), ("Bash", "git diff:*"), ("Bash", "npm exec:*"), ("Bash", "uv run:*"), ("PowerShell", "git config *"),
                                ("Bash", "npx tool:*"), ("Bash", "git * main"), ("Bash", "git -c:*"), ("WebFetch", "domain:*"), ("WebFetch", "domain:*.com"), ("WebFetch", "domain:com"), ("Read", "//**"), ("Read", "//Users/**"), ("Read", "~/**"),
                                ("Edit", "**"), ("Edit", "**/*.swift"), ("mcp__files__remove", nil), ("mcp__files__remove", "x"), ("Agent", "x")] as [(String, String?)] {
            XCTAssertFalse(try keeps(tool, content), "\(tool) \(content ?? "-")")
        }
    }

    /// Its rules hold in every project. And what it doesn't say, nobody can allow from here.
    func testCodexIsAllowedOnceOnly() throws {
        func asked(_ method: String, _ params: [String: Any], _ edits: [[String: Any]] = []) throws -> CodexApproval {
            try XCTUnwrap(CodexApproval(message: ["id": 1, "method": method, "params": ["threadId": "t", "turnId": "u"].merging(params) { $1 }], edits: edits.map { CodexFileChange($0) }))
        }
        let run = "item/commandExecution/requestApproval", change = "item/fileChange/requestApproval"
        let command = try asked(run, ["command": "npm test", "proposedExecpolicyAmendment": ["npm", "test"]])
        XCTAssertEqual(command.additional.count, 1)
        XCTAssertTrue(PhoneCards.further(.codex(command)).isEmpty)
        XCTAssertTrue(command.saysAll)
        XCTAssertFalse(try asked(run, ["reason": "To test it"]).saysAll)
        let update: [String: Any] = ["path": "/p/a.swift", "kind": ["type": "update"], "diff": "@@ -1 +1 @@\n-a\n+b\n"]
        XCTAssertTrue(try asked(change, [:], [update]).saysAll)
        XCTAssertTrue(try asked(change, [:], [update, ["path": "/p/b", "kind": ["type": "delete"], "diff": ""], ["path": "/p/c", "kind": ["type": "update", "move_path": "/p/d"], "diff": ""]]).saysAll)
        for edits in [[], [update, ["path": "/p/b", "kind": ["type": "update"], "diff": ""]], [["path": "/p/b", "kind": ["type": "add"], "diff": ""]]] as [[[String: Any]]] {
            XCTAssertFalse(try asked(change, [:], edits).saysAll)
        }
        XCTAssertEqual(PhoneCards.further(.codex(try asked(change, [:], [update]))).map(\.id), ["cancel"])
        let tool = try asked("mcpServer/elicitation/request", ["mode": "form", "serverName": "files", "message": "Remove it?", "requestedSchema": ["type": "object", "properties": [String: Any]()],
                                                              "_meta": ["codex_approval_kind": "mcp_tool_call", "tool_name": "remove", "persist": ["session", "always"]]])
        XCTAssertEqual(tool.additional.map(\.id), ["accept", "accept_session", "accept_always", "cancel"])
        XCTAssertEqual(PhoneCards.further(.codex(tool)).map(\.id), ["accept", "cancel"])
    }

    /// Trust, money and how much is asked are decided on the Mac. So is all that omux doesn't know.
    func testAPhoneAnswersOnlyHarmlessDialogs() throws {
        func offered(_ title: String, _ options: [String], _ text: [String] = []) -> [String] {
            let dialog = ClaudeScreen.Dialog(title: title, text: text, options: options)
            return PhoneCards.answers(dialog).map { options[$0.index] }
        }
        XCTAssertEqual(offered("Hooks need review", ["Review hooks", "Trust all and continue", "Continue without trusting (hooks won't run)"]), ["Continue without trusting (hooks won't run)"])
        XCTAssertEqual(offered("Do you trust the contents of this directory?", ["Yes, continue", "No, quit"]), ["No, quit"])
        XCTAssertEqual(offered("New MCP server found in this project: switch model", ["Use this MCP server", "Use this and all future MCP servers in this project", "Continue without using this MCP server"]), ["Continue without using this MCP server"])
        XCTAssertEqual(offered("Switch model?", ["Yes, switch to Sonnet 5.6", "No, go back"]), ["No, go back", "Yes, switch to Sonnet 5.6"])
        XCTAssertEqual(offered("What do you want to do?", ["Stop and wait for limit to reset", "Add funds to continue with usage credits", "Upgrade your plan"]), ["Stop and wait for limit to reset"])
        XCTAssertEqual(offered("Make auto mode your default permission mode?", ["Yes, set auto mode as my default permission mode", "No, keep accept edits"]), [])
        XCTAssertEqual(offered("Something new", ["Yes", "Yes, and don't ask again", "Enable it", "No, and stop asking"]), [])
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/claude-dialogs.json")
        let screens = try JSONDecoder().decode([String: [String]].self, from: Data(contentsOf: file)).compactMapValues { ClaudeScreen.dialog($0) }
        XCTAssertEqual(screens.compactMapValues { dialog in PhoneCards.answers(dialog).isEmpty ? nil : PhoneCards.answers(dialog).map { dialog.options[$0.index] } },
                       ["apiKey": ["No (recommended)"], "switchModel": ["No, go back", "Yes, switch to Sonnet 5.6"]])
    }

    func testAPlanGoesOnOnlyWithQuestions() async throws {
        let (store, tabs) = studio("Plan it"), id = tabs[0].id, cards = PhoneCards(store: store)
        defer { ClaudeHooks.shared.forget(id) }
        let link = ask(store, id, "ExitPlanMode", ["plan": "# Limits\n\n1. Count"])
        let card = try XCTUnwrap(cards.card(tabs[0], store.runtime[id]!))
        XCTAssertEqual(card.kind, .plan)
        XCTAssertEqual(card.text, "# Limits\n\n1. Count")
        XCTAssertEqual(card.choices.map(\.id), ["keep", "start"])
        XCTAssertEqual(card.choices.last?.title, PlanMenu.Choice.askForEdits.title)
        let wrong = await cards.choose("acceptEdits", words: nil, on: card.id, in: id)
        XCTAssertEqual(wrong, PhoneCards.gone)
        let right = await cards.choose("start", words: nil, on: card.id, in: id)
        XCTAssertNil(right)
        XCTAssertNotNil(link.answered)

        let (other, more) = studio("Plan more"), long = more[0].id, rest = PhoneCards(store: other)
        defer { ClaudeHooks.shared.forget(long) }
        let asks = ask(other, long, "ExitPlanMode", ["plan": String(repeating: "- a step\n", count: 3000) + "- and remove the backups"])
        let cut = try XCTUnwrap(rest.card(more[0], other.runtime[long]!))
        XCTAssertEqual(cut.choices.map(\.id), ["keep"], "its end could be what matters")
        XCTAssertEqual(cut.notes, ["Too long to show in full here. Start it on your Mac."])
        let started = await rest.choose("start", words: nil, on: cut.id, in: long)
        XCTAssertEqual(started, PhoneCards.gone)
        XCTAssertNil(asks.answered)
    }

    func testQuestionsAreAnsweredWholeAndOnlyWithWhatWasOffered() async throws {
        let (store, tabs) = studio("Ask me"), id = tabs[0].id, cards = PhoneCards(store: store)
        defer { ClaudeHooks.shared.forget(id) }
        let link = ask(store, id, "AskUserQuestion", ["questions": [
            ["question": "Which color?", "header": "Color", "multiSelect": false, "options": [["label": "Red", "description": "warm"], ["label": "Blue"]]],
            ["question": "Which sizes?", "header": "Size", "multiSelect": true, "options": [["label": "Small"], ["label": "Large"]]]]])
        let card = try XCTUnwrap(cards.card(tabs[0], store.runtime[id]!))
        XCTAssertEqual(card.kind, .questions)
        XCTAssertEqual(card.prompts.map(\.question), ["Which color?", "Which sizes?"])
        XCTAssertEqual(card.prompts.map(\.several), [false, true])
        XCTAssertEqual(card.prompts[0].options.first?.detail, "warm")
        let (color, size) = (card.prompts[0].id, card.prompts[1].id)
        let half = await cards.answer([color: .init(picked: [1])], on: card.id, in: id)
        XCTAssertEqual(half, "There is a question left to answer.")
        for wrong in [[color: RemoteReply(picked: [0, 1]), size: RemoteReply(picked: [0])], [color: RemoteReply(picked: [7]), size: RemoteReply(picked: [0])]] {
            let problem = await cards.answer(wrong, on: card.id, in: id)
            XCTAssertEqual(problem, PhoneCards.gone)
        }
        XCTAssertNil(link.answered)
        let whole = await cards.answer([color: .init(picked: [1]), size: .init(picked: [0, 1])], on: card.id, in: id)
        XCTAssertNil(whole)
        XCTAssertNotNil(link.answered)
    }

    // MARK: What it has done

    /// The phone gives up after 15 seconds and says so. What arrives later mustn't be done after all.
    func testWhatComesTooLateIsntDone() async throws {
        let (store, tabs) = studio("Fix login"), id = tabs[0].id, cards = PhoneCards(store: store), key = Noise.Key()
        defer { ClaudeHooks.shared.forget(id) }
        let link = ask(store, id, "Bash", ["command": "npm test"]), card = try XCTUnwrap(cards.card(tabs[0], store.runtime[id]!))
        let nowhere = try RemoteLink(phone: key, to: key.publicKey.rawRepresentation, as: .init(name: "", version: ""), over: NWConnection(host: "127.0.0.1", port: 9, using: RemoteNetwork.home()))
        let bridge = PhoneBridge(nowhere, store: store, phone: .init(key: Data(), name: ""), cards: cards)
        defer { bridge.leave() }
        func allow(after seconds: TimeInterval) {
            bridge.heard(.words, RemoteCoding.data(FromPhone.ask(1, .choose(session: id, card: card.id, choice: "allow", words: nil), at: Date().addingTimeInterval(-seconds))))
        }
        allow(after: 14)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertNil(link.answered)
        allow(after: 3)
        try await waitUntil("In time it is done") { link.answered != nil }
    }

    // MARK: A chat

    /// Its newest words first, then the older ones, then the pictures, each once. Back in it, only what is new.
    func testAChatComesNewestFirstAndOnlyOnce() async throws {
        func says(_ text: String) -> String {
            #"{"type":"assistant","timestamp":"2027-01-02T10:00:00.000Z","message":{"id":"\#(UUID().uuidString)","role":"assistant","content":[{"type":"text","text":"\#(text)"}]}}"#
        }
        func asks(_ text: String, _ picture: String) -> String {
            #"{"type":"user","uuid":"\#(UUID().uuidString)","timestamp":"2027-01-02T10:00:00.000Z","message":{"role":"user","content":[{"type":"text","text":"\#(text)"},{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(picture)"}}]}}"#
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("chat.jsonl"), long = String(repeating: "word ", count: 400)
        var lines = (0..<160).flatMap { [asks("Question \($0)", $0 == 158 ? "AAAA" : $0 == 3 ? "BBBB" : ""), says("Answer \($0) \(long)")] }
        lines.append(says("the newest"))
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)

        let (store, tabs) = studio("Fix login"), id = tabs[0].id, mac = server(.ephemeral()), cards = PhoneCards(store: store)
        let model = TranscriptModels.shared.model(for: tabs[0], provider: .claude, claudeFile: { file }, codexThread: { nil })
        mac.welcome = { PhoneBridge($0, store: store, phone: $1, cards: cards) }
        defer { mac.stop(); model.pause() }
        let phone = try Phone(Noise.Key(), try await code(mac), secret: true)
        try await waitUntil { phone.opened }
        phone.link.send(.look(id))
        func part(_ index: Int) throws -> [String: Any] { try XCTUnwrap(phone.chats[index]["blocks"] as? [String: Any]) }
        func words(_ blocks: [String: Any]) -> [String] { (blocks["blocks"] as? [[String: Any]] ?? []).map { $0["text"] as? String ?? "" } }
        func pictures(_ index: Int) -> [String: String] { phone.chats[index]["pictures"] as? [String: String] ?? [:] }
        try await waitUntil("Words, older words and two pictures") { phone.chats.count == 4 }
        let first = try part(0), rest = try part(1), from = try XCTUnwrap(first["from"] as? Int), total = try XCTUnwrap(first["total"] as? Int)
        XCTAssertEqual(first["full"] as? Bool, true)
        XCTAssertEqual(words(first).last?.contains("the newest"), true)
        XCTAssertEqual(words(first).count, total - from)
        XCTAssertLessThan(words(first).count, total / 2)
        XCTAssertEqual(rest["full"] as? Bool, false)
        XCTAssertEqual((rest["blocks"] as? [[String: Any]])?.compactMap { $0["id"] as? Int }, Array(0..<from))
        XCTAssertEqual(words(rest).first, "Question 0")
        let data = phone.events.compactMap { if case .message(.chat, let data) = $0 { data } else { nil } }
        for text in data.prefix(2).map({ String(decoding: $0, as: UTF8.self) }) { XCTAssertFalse(text.contains("data:image")) }
        XCTAssertEqual(Array(pictures(2).values), ["data:image/png;base64,AAAA"], "the newest first")
        XCTAssertEqual(Array(pictures(3).values), ["data:image/png;base64,BBBB"])

        // Another look, with what is there from the first.
        let stamp = try XCTUnwrap(phone.chats[1]["stamp"] as? [String: Any])
        var has = RemoteStamp(run: try XCTUnwrap(stamp["run"] as? String), version: try XCTUnwrap(stamp["version"] as? Int), pictures: Array(pictures(2).keys) + Array(pictures(3).keys))
        phone.link.send(.look(nil))
        try await waitUntil { !model.isCurrent }
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((asks("And now?", "BBBB") + "\n" + says("Done.") + "\n").utf8))
        try handle.close()
        phone.link.send(.look(id, has: has))
        try await waitUntil { phone.chats.count == 5 }
        let news = try part(4)
        XCTAssertEqual(news["full"] as? Bool, false)
        XCTAssertEqual(words(news), ["And now?", "Done."])
        // A reading of it that isn't there any more, as after the Mac was started again.
        has.run = "another"
        phone.link.send(.look(nil))
        phone.link.send(.look(id, has: has))
        try await waitUntil { phone.chats.count == 9 }
        XCTAssertEqual(try part(5)["full"] as? Bool, true)
        XCTAssertEqual(Set(pictures(7).values).union(pictures(8).values), ["data:image/png;base64,AAAA", "data:image/png;base64,BBBB"])
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(phone.chats.count, 9, "nothing goes twice")
    }

    func testWhatGoesFirstOfALongChat() {
        XCTAssertEqual(PhoneChat.newest([]), 0)
        XCTAssertEqual(PhoneChat.newest([10, 10]), 0)
        XCTAssertEqual(PhoneChat.newest([10, 900_000]), 0, "not worth two messages")
        XCTAssertEqual(PhoneChat.newest([50_000, 900_000]), 1)
        XCTAssertEqual(PhoneChat.newest(Array(repeating: 10_000, count: 100)), 88)
    }

    // MARK: Words go to the agent, or nowhere

    /// A session with a real shell in its terminal, standing at its prompt.
    private func shell(_ provider: SessionProvider) async throws -> (Store, TabItem, TermView) {
        _ = NSApplication.shared
        var tab = TabItem(name: "Fix login", command: provider.command)
        tab.provider = provider
        let store = Store(testing: [TabGroup(name: "Studio", tabs: [tab])], runtime: [tab.id: TabRuntime(provider: provider, busy: true)]), view = TermView(tabID: tab.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store.terminals[tab.id] = view
        view.startProcess(executable: "/bin/zsh", args: ["-f", "-i"], environment: ["PATH=/usr/bin:/bin", "TERM=xterm-256color", "PS1=ready> ", "HOME=\(folder.path)"], execName: nil)
        try await waitUntil("The shell is there") { store.screenLines(tab.id, count: 10).contains { $0.contains("ready>") } }
        return (store, tab, view)
    }

    /// Claude Code was ended, and its session is a shell now. A phone must not be able to use that.
    func testWordsFromAPhoneNeverRunInAShell() async throws {
        for provider in [SessionProvider.claude, .codex, .gemini] {
            let (store, tab, view) = try await shell(provider), id = tab.id
            let phone = folder.appendingPathComponent("\(provider.rawValue)-afar"), mac = folder.appendingPathComponent("\(provider.rawValue)-here")
            defer { TerminalPeek.shared.hide(id); view.terminate() }
            // For Gemini that is what opens its terminal.
            TerminalPeek.shared.show(id, store: store)
            XCTAssertFalse(store.agentIsInFront(id))
            let sent = await store.submit("touch \(phone.path)\ntouch \(phone.path)", to: id, fromAfar: true)
            XCTAssertFalse(sent, provider.rawValue)
            XCTAssertFalse(store.sendText("touch \(phone.path)", to: id, submit: true, fromAfar: true) && provider != .claude, provider.rawValue)
            _ = await PromptDelivery.shared.type("touch \(phone.path)", to: id, in: store, fromAfar: true).value
            // On the Mac it is typed, in sight of who wrote it: this shell does run what reaches it.
            _ = store.sendText("touch \(mac.path)", to: id, submit: true)
            try await waitUntil("\(provider.rawValue): the shell runs what is typed on the Mac") { FileManager.default.fileExists(atPath: mac.path) }
            XCTAssertFalse(FileManager.default.fileExists(atPath: phone.path), "\(provider.rawValue): nothing from the phone ran")
            XCTAssertFalse(store.screenLines(id, count: 40).joined().contains("-afar"), "nor was it typed")
        }
    }

    /// Another program in front isn't the agent, and an agent in front may show something else than its prompt.
    func testWordsFromAPhoneWaitForTheAgentsOwnPrompt() async throws {
        let (store, tab, view) = try await shell(.claude), id = tab.id, out = folder.appendingPathComponent("out")
        defer { view.terminate() }
        func front(_ command: String) async throws {
            view.send(txt: command + "\r")
            try await waitUntil("It runs") { tcgetpgrp(view.process.childfd) != view.process.shellPid && tcgetpgrp(view.process.childfd) > 0 }
        }
        try await front("cat > \(out.path)")
        XCTAssertFalse(store.agentIsInFront(id), "a program of any other name")
        var sent = await store.submit("rm -rf build", to: id, fromAfar: true)
        XCTAssertFalse(sent)
        view.send(txt: "\u{4}")
        try await waitUntil("It ended") { tcgetpgrp(view.process.childfd) == view.process.shellPid }
        XCTAssertEqual(try Data(contentsOf: out), Data())
        try await front("(exec -a claude cat > \(out.path))")
        try await waitUntil("An agent is known by its name") { store.agentIsInFront(id) }
        sent = await store.submit("rm -rf build", to: id, fromAfar: true)
        XCTAssertFalse(sent, "no prompt is to be seen")
        view.send(txt: "\u{4}")
        try await waitUntil("It ended") { tcgetpgrp(view.process.childfd) == view.process.shellPid }
        XCTAssertEqual(try Data(contentsOf: out), Data())
        XCTAssertFalse(store.agentIsInFront(id))
    }

    /// Through SSH nobody can tell what is in front.
    func testSessionsOnAnotherMachineTakeNothingFromAPhone() async throws {
        let tab = TabItem(name: "Fix login"), key = Noise.Key()
        _ = NSApplication.shared
        var group = TabGroup(name: "Server", tabs: [tab])
        group.host = "me@studio"
        let store = Store(testing: [group], runtime: [tab.id: TabRuntime(provider: .claude, busy: true)])
        let nowhere = try RemoteLink(phone: key, to: key.publicKey.rawRepresentation, as: .init(name: "", version: ""), over: NWConnection(host: "127.0.0.1", port: 9, using: RemoteNetwork.home()))
        let bridge = PhoneBridge(nowhere, store: store, phone: .init(key: Data(), name: ""), cards: PhoneCards(store: store))
        defer { bridge.leave() }
        let sent = await bridge.carryOut(.send(session: tab.id, text: "go on")), started = await bridge.carryOut(.start(project: group.id, text: "go on", agent: "claude", branch: false))
        XCTAssertEqual(sent.problem?.contains("another machine"), true)
        XCTAssertEqual(started.problem?.contains("another machine"), true)
        XCTAssertNil(started.session)
        XCTAssertEqual(store.groups[0].tabs.count, 1)
        XCTAssertNil(ComposeDrafts.text[tab.id], "it is still on the phone")
    }

    func testAPhoneSeesSessionsAndNoShells() throws {
        let agent = TabItem(name: "Fix login"), shell = TabItem(name: "Shell", command: ""), key = Noise.Key()
        _ = NSApplication.shared
        var group = TabGroup(name: "Studio", tabs: [agent, shell])
        group.skipPermissions = true
        let store = Store(testing: [group], runtime: [agent.id: TabRuntime(provider: .claude, busy: true, statusState: .working), shell.id: TabRuntime()])
        let nowhere = try RemoteLink(phone: key, to: key.publicKey.rawRepresentation, as: .init(name: "", version: ""), over: NWConnection(host: "127.0.0.1", port: 9, using: RemoteNetwork.home()))
        let bridge = PhoneBridge(nowhere, store: store, phone: .init(key: Data(), name: ""), cards: PhoneCards(store: store))
        defer { bridge.leave() }
        let home = bridge.home()
        XCTAssertEqual(home.sessions.map(\.name), ["Fix login"])
        XCTAssertEqual(home.sessions.first?.state, .working)
        XCTAssertEqual(home.projects.map(\.sessions), [[agent.id]])
        XCTAssertTrue(home.projects[0].unasked, "the phone says that this project doesn't ask")
    }

    func testAPhoneSendsWordsAndNoCommands() {
        func message(_ text: String) -> String? { try? PhoneWords.message(text).get() }
        XCTAssertEqual(message("  Fix the\ttotal\n\nand test it \n"), "Fix the\ttotal\n\nand test it")
        XCTAssertEqual(message("a\u{1B}[201~\u{0}\rb"), "a[201~b", "no keys")
        XCTAssertEqual(message("/Users/me/notes.md is out of date"), "/Users/me/notes.md is out of date")
        for place in ["/Users/me/notes.md:12 is wrong", "/Users/me/notes.md:12:5", "/Users/me/notes.md: fix it", "/tmp/a", "#42 is broken", "👩‍💻 go on", "c’est fini !"] { XCTAssertEqual(message(place), place) }
        for command in ["", " \n", "!ls", "！ls", "&ls", "/permissions", "/model opus", "/compact\nand go on", " /clear", "\u{1B}/clear", String(repeating: "a", count: PhoneWords.most + 1),
                        "a" + String(repeating: "\u{301}", count: PhoneWords.most), "/apps/web:deploy", "/apps/my.app:deploy now", "／compact", "/"] {
            XCTAssertNil(message(command), command.prefix(20).description)
        }
        // An agent looks at the first character alone, or doesn't see what is in front of it.
        for mark in ["\u{301}", "\u{FE0F}", "\u{200D}", "\u{FEFF}", "\u{200B}", "\u{2060}", "\u{E0001}", "\u{AD}", "\u{2028}", "\u{3164}"] {
            for command in ["!\(mark); ls", "\(mark)!ls", "/\(mark)compact", "\(mark)/compact", "/compact\(mark)/x", "\(mark)", "&\(mark)ls"] {
                XCTAssertNil(message(command), command.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " "))
            }
        }
        XCTAssertEqual(message("\u{FEFF}Go on"), "Go on")
    }

    func testAServerIsTakenAsPeopleTypeIt() {
        XCTAssertEqual(RemoteServer(" relay.example.com/ ")?.address, "wss://relay.example.com")
        XCTAssertEqual(RemoteServer("https://relay.example.com/omux")?.address, "wss://relay.example.com/omux")
        XCTAssertEqual(RemoteServer("http://192.168.1.4:8799")?.address, "ws://192.168.1.4:8799")
        XCTAssertEqual(RemoteServer("ws://localhost:8799")?.name, "localhost")
        for wrong in ["", "http://relay.example.com", "ws://8.8.8.8", "ws://192.168.1.evil.example", "ftp://relay.example.com", "https://a:b@relay.example.com", "relay.example.com?x=1", "relay example"] {
            XCTAssertNil(RemoteServer(wrong), wrong)
        }
        let server = RemoteServer("relay.example.com")!
        XCTAssertEqual(server.take("ab", "cd").absoluteString, "wss://relay.example.com/v1/cd/take/ab")
    }

    func testTheMacStaysAwakeForWorkAndAnHourForAnAnswer() {
        var since = Date.distantPast
        let now = Date(), works = TabRuntime(provider: .claude, busy: true, statusState: .working), asks = TabRuntime(provider: .claude, statusState: .blocked), idle = TabRuntime(provider: .claude)
        XCTAssertFalse(PhoneAwake.needed([idle, asks], since: &since, now: now), "nothing has worked since omux opened")
        XCTAssertTrue(PhoneAwake.needed([idle, works], since: &since, now: now))
        XCTAssertTrue(PhoneAwake.needed([asks], since: &since, now: now.addingTimeInterval(3500)))
        XCTAssertFalse(PhoneAwake.needed([asks], since: &since, now: now.addingTimeInterval(3700)))
        XCTAssertFalse(PhoneAwake.needed([idle], since: &since, now: now.addingTimeInterval(10)))
    }

    // MARK: Through a server

    /// With the relay of this project running: `npx wrangler dev --port 8799` in its folder, and
    /// OMUX_RELAY=ws://127.0.0.1:8799 for the test.
    func testAPhoneComesInThroughAServer() async throws {
        guard let address = ProcessInfo.processInfo.environment["OMUX_RELAY"], let relay = RemoteServer(address) else { throw XCTSkip("No relay is running") }
        let key = SettingsSigningKey.ephemeral(), mac = server(key), jamie = Noise.Key()
        defer { mac.stop() }
        mac.go(.init(own: true, address: address))
        let code = try await code(mac)
        XCTAssertEqual(code.server, relay.address)
        try await waitUntil("The Mac waits there") { mac.line == .connected }
        func call() -> NWConnection { RemoteNetwork.server(relay.phone(PairingCode.room(of: code.key))) }
        let first = try Phone(jamie, code, secret: true, over: call())
        try await waitUntil("The code lets it in") { first.opened && mac.phones.count == 1 }
        let words = String(repeating: "long ", count: 30_000)
        first.link.send(.ask(1, .send(session: UUID(), text: words), at: Date()))
        try await waitUntil("A message in several parts arrives") { self.visits.first?.words.count == 1 }
        guard case .ask(1, .send(_, words), _)? = RemoteCoding.read(FromPhone.self, visits.first?.words.first ?? Data()) else { return XCTFail("It came apart") }
        // Whoever knows the way there can't block it.
        var silent: [NWConnection] = []
        defer { silent.forEach { $0.cancel() } }
        for number in 0..<20 {
            // The Mac fetches so many in a second.
            if number == 10 { try await Task.sleep(for: .milliseconds(1100)) }
            silent.append(call())
            silent.last?.start(queue: .main)
        }
        // Each of them makes room for a later one.
        try await waitUntil("They are there") { mac.waiting == 8 && silent.suffix(8).allSatisfy { $0.state == .ready } }
        let again = try Phone(jamie, code, secret: false, over: call())
        try await waitUntil("It comes in all the same") { again.opened }
        XCTAssertNil(first.end, "and the one that was here stays")
        let stranger = try Phone(Noise.Key(), code, secret: false, over: call())
        try await waitUntil("The Mac decides, not the server") { stranger.end == .refused(.stranger) }
        mac.remove(try XCTUnwrap(mac.phones.first))
        try await waitUntil("It is told") { first.heard == [.forgotten] && first.end != nil }
    }

    /// The server hands on whoever calls. The Mac goes to fetch so many in a second, and no more.
    func testAServerCantKeepTheMacBusy() async throws {
        guard let address = ProcessInfo.processInfo.environment["OMUX_RELAY"], let server = RemoteServer(address) else { throw XCTSkip("No relay is running") }
        let room = PairingCode.room(of: Noise.Key().publicKey.rawRepresentation), relay = PhoneRelay(server, room: room, token: String(repeating: "a", count: 64))
        var came = 0
        relay.came = { connection, _ in came += 1; connection.cancel() }
        relay.start()
        defer { relay.stop() }
        try await waitUntil("The Mac waits there") { relay.state == .connected }
        let began = Date()
        let calls = (0..<60).map { _ in RemoteNetwork.server(server.phone(room)) }
        defer { calls.forEach { $0.cancel() } }
        calls.forEach { $0.start(queue: .main) }
        try await waitUntil("Some are fetched") { came >= 15 }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertLessThanOrEqual(came, 15 * (1 + Int(Date().timeIntervalSince(began))))
    }
}
