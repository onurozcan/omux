import XCTest
import OmuxCLIProtocol
import OmuxCore
import SwiftTerm
@testable import omux

final class CoordinatorTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("omux-tests-\(UUID())")
    private var one: TabGroup { TabGroup(name: "HQ", directory: root.path, tabs: [TabItem(name: "Owner")]) }
    private var two: TabGroup { TabGroup(name: "Studio", directory: root.appendingPathComponent("Studio").path, tabs: [TabItem(name: "Worker")]) }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Studio"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    func testProjectIdentityAndSourceAreBoundToLocalFolders() throws {
        var source = one, target = two
        let tab = source.tabs[0]
        var scope = try XCTUnwrap(CoordinatorAccess(tab: tab, group: source))
        XCTAssertTrue(scope.matches(tab, in: source))
        XCTAssertEqual(scope.mode(target), .off)
        scope.set(.read, for: target)
        XCTAssertEqual(scope.mode(target), .read)
        XCTAssertEqual(scope.mode(two), .off)
        scope.set(.control, for: target)
        XCTAssertEqual(scope.mode(target), .control)
        var other = target.tabs[0]
        other.directory = root.path
        XCTAssertFalse(scope.contains(other, in: target))
        other.directory = nil
        XCTAssertTrue(scope.contains(other, in: target))
        XCTAssertFalse(scope.contains(other, in: target, cwd: root.path))
        XCTAssertTrue(scope.contains(other, in: target, cwd: target.directory))
        target.host = "example.invalid"
        XCTAssertEqual(scope.mode(target), .off)
        target.host = nil
        target.directory = root.path
        XCTAssertEqual(scope.mode(target), .off)
        source.host = "example.invalid"
        XCTAssertFalse(scope.matches(tab, in: source))
        XCTAssertNil(CoordinatorAccess(tab: tab, group: source))
        source.host = nil
        source.provider = .codex
        XCTAssertFalse(scope.matches(tab, in: source))
        source.provider = .claude
        source.directory = "/"
        XCTAssertFalse(scope.matches(tab, in: source))
    }

    @MainActor func testNoShellOrArbitraryCommandAsAgent() {
        var target = two
        for provider in SessionProvider.allCases {
            var tab = TabItem(name: "Target", command: provider.command)
            tab.provider = provider
            XCTAssertEqual(CoordinatorHub.supported(tab, in: target), provider.isAgent)
            tab.command = "custom"
            XCTAssertFalse(CoordinatorHub.supported(tab, in: target))
        }
        target.skipPermissions = true
        XCTAssertFalse(CoordinatorHub.supported(target.tabs[0], in: target))
        target.skipPermissions = false
        target.host = "remote"
        XCTAssertFalse(CoordinatorHub.supported(target.tabs[0], in: target))
        for text in [" ", "\n/permissions", "!command", "\u{001b}text", "hey\u{0000}", "a\rb", "text\u{7f}", "a\tb"] {
            XCTAssertFalse(CoordinatorHub.validPrompt(text))
        }
        XCTAssertTrue(CoordinatorHub.validPrompt("Read these files.\nSummarize them."))
    }

    @MainActor func testPromptFilterUsesScalarsAndPreservesMultilingualText() {
        for prefix in ["/", "!", "#", ">"] {
            for suffix in ["\u{301}", "\u{fe0f}", "\u{20e3}"] {
                XCTAssertFalse(CoordinatorHub.validPrompt(" \n" + prefix + suffix + "text"))
            }
        }
        for separator in ["\u{2028}", "\u{2029}", "\r", "\u{85}"] {
            XCTAssertFalse(CoordinatorHub.validPrompt("first" + separator + "second"))
        }
        XCTAssertTrue(CoordinatorHub.validPrompt("Re\u{301}sume\u{301}\nİstanbul · 東京"))
    }

    @MainActor func testClaudeHintRequiresBothStyleAndCursorAndNoDraft() {
        func sample(_ style: String, column: Int = 3, hint: String = "Try \"edit <file>\"") -> TerminalContentSnapshot {
            let terminal = HeadlessTerminal { _ in }
            let rule = String(repeating: "─", count: 24)
            let text = "\u{1b}[?2004h\(rule)\r\n❯ \(style)\(hint)\u{1b}[0m\r\n\(rule)\r\n⏸ manual mode on\u{1b}[2;\(column)H"
            terminal.dataReceived(slice: Array(text.utf8)[...])
            return terminal.terminalContentSnapshot(region: .viewport)
        }
        let dim = "\u{1b}[2m"
        let hint = sample(dim)
        XCTAssertTrue(CoordinatorHub.claudeInput(hint, pasted: nil, mode: .manual))
        XCTAssertTrue(CoordinatorHub.claudeInput(sample("\u{1b}[38;2;168;168;168m"), pasted: nil, mode: .manual))
        XCTAssertFalse(CoordinatorHub.claudeInput(hint, pasted: nil, mode: .auto))
        XCTAssertFalse(CoordinatorHub.claudeInput(hint, pasted: "different", mode: .manual))
        XCTAssertFalse(CoordinatorHub.claudeInput(sample(""), pasted: nil, mode: .manual))
        XCTAssertFalse(CoordinatorHub.claudeInput(sample(dim, column: 6), pasted: nil, mode: .manual))
        XCTAssertFalse(CoordinatorHub.claudeInput(sample(dim, hint: "My own draft"), pasted: nil, mode: .manual))
    }

    @MainActor func testLiveModesRequireExplicitDecisions() {
        XCTAssertEqual(CoordinatorMode.codex(.ask).policy, .send)
        XCTAssertEqual(CoordinatorMode.codex(.full).policy, .review)
        XCTAssertEqual(CoordinatorMode.codex(.review).policy, .review)
        XCTAssertEqual(CoordinatorMode.codex(.custom).policy, .hold)
        XCTAssertEqual(CoordinatorMode.codex(nil).policy, .hold)
        XCTAssertEqual(CoordinatorMode.claude(["❯ ", "─────────────", "⏵⏵ auto mode on"]).policy, .review)
        XCTAssertEqual(CoordinatorMode.claude(["⏵⏵ bypass permissions on"]).policy, .hold)
        XCTAssertEqual(CoordinatorMode.claude(["❯ ", "─────────────"]).policy, .hold)
        XCTAssertEqual(CoordinatorMode.gemini("autoEdit").policy, .review)
        XCTAssertEqual(CoordinatorMode.gemini("yolo").policy, .review)
        XCTAssertEqual(CoordinatorMode.gemini("default").policy, .send)
        XCTAssertEqual(CoordinatorMode.gemini(nil).policy, .hold)
    }

    func testReviewAppliesOnlyToDisplayedModeAndDoesNotSurviveRestart() throws {
        let target = two
        var job = CoordinatorJob(owner: UUID(), group: target, target: target.tabs[0], text: "Check", key: nil)
        XCTAssertFalse(job.allows(.full))
        job.hold(for: .auto)
        XCTAssertThrowsError(try job.approveOnce(.full))
        try job.approveOnce(.auto)
        XCTAssertTrue(job.allows(.auto))
        XCTAssertFalse(job.allows(.full))
        XCTAssertFalse(job.allows(.unknown))
        var state = CoordinatorState(jobs: [job])
        state.reconcile()
        XCTAssertFalse(state.jobs[0].allows(.auto))
        XCTAssertEqual(state.jobs[0].state, .review)
        job.transition(.sent)
        XCTAssertFalse(job.allows(.auto))
        XCTAssertTrue(job.prompt.isEmpty)
        job.hold(for: .unknown)
        XCTAssertThrowsError(try job.approveOnce(.unknown))
    }

    func testShellAfterLaunchWaitsBrieflyThenRequiresReview() {
        let target = two
        let job = CoordinatorJob(owner: UUID(), group: target, target: target.tabs[0], text: "Check", key: nil)
        let now = job.changed.addingTimeInterval(10)
        let stale = TabRuntime(provider: .claude, statusState: .done)
        XCTAssertEqual(job.checkLaunch(stale, atShell: true, now: job.changed), .wait)
        XCTAssertEqual(job.checkLaunch(stale, atShell: true, now: now), .review)
        XCTAssertEqual(job.checkLaunch(stale, atShell: false, now: now), .proceed)
        let codex = TabRuntime(provider: .codex, agentConnected: true, agentConnectedAt: now, statusState: .idle)
        XCTAssertEqual(job.checkLaunch(codex, atShell: true, now: now), .wait)
        XCTAssertEqual(job.checkLaunch(codex, atShell: true, now: now.addingTimeInterval(6)), .review)
        // Gemini uses a separate process and normally leaves its shell idle.
        XCTAssertEqual(job.checkLaunch(TabRuntime(provider: .gemini), atShell: true, now: now), .proceed)
    }

    func testQueueReservesSpaceAndExpiresReviews() throws {
        let target = two, owner = UUID()
        var job = CoordinatorJob(owner: owner, group: target, target: target.tabs[0], text: "Check", key: nil)
        job.hold(for: .auto)
        var state = CoordinatorState(jobs: Array(repeating: job, count: 32))
        XCTAssertThrowsError(try state.checkQueueSpace(for: owner))
        XCTAssertNoThrow(try state.checkQueueSpace(for: UUID()))
        let other = CoordinatorJob(owner: UUID(), group: target, target: target.tabs[0], text: "Check", key: nil)
        var full = CoordinatorState(jobs: state.jobs + Array(repeating: other, count: 32))
        XCTAssertThrowsError(try full.checkQueueSpace(for: UUID()))
        state.expireReviews(now: job.changed.addingTimeInterval(86401))
        XCTAssertTrue(state.jobs.allSatisfy { $0.state == .cancelled && $0.prompt.isEmpty })
        XCTAssertNoThrow(try state.checkQueueSpace(for: owner))
    }

    #if DEBUG
    @MainActor func testFailedResumeKeepsPromptForReviewWithoutRetrying() throws {
        let source = one, target = two, owner = source.tabs[0].id
        let store = Store(testing: [source, target])
        let hub = CoordinatorHub(file: root.appendingPathComponent("access/grants.json"), key: .ephemeral())
        var scope = try XCTUnwrap(CoordinatorAccess(tab: source.tabs[0], group: source))
        scope.set(.control, for: target)
        scope.resume = true
        try hub.configure(owner, scope)
        var job = CoordinatorJob(owner: owner, group: target, target: target.tabs[0], text: "Check", key: nil)
        job.transition(.starting)
        XCTAssertEqual(job.checkLaunch(TabRuntime(exited: true), atShell: false, now: job.changed), .wait)
        XCTAssertEqual(job.checkLaunch(TabRuntime(statusState: .error), atShell: false, now: job.changed), .review)
        job.changed = Date().addingTimeInterval(-10)
        try hub.commit { $0.jobs.append(job) }
        hub.tick(in: store)
        let held = try XCTUnwrap(hub.state.jobs.first)
        XCTAssertEqual(held.state, .review)
        XCTAssertEqual(held.prompt, "Check")
        XCTAssertTrue(held.detail.contains("requeue"))
        XCTAssertNil(store.terminal(ifRunning: job.session))
    }

    @MainActor func testHandlerChecksGrantsAndRechecksTargetAtDispatch() throws {
        let source = one, target = two, owner = source.tabs[0].id
        let store = Store(testing: [source, target])
        let hub = CoordinatorHub(file: root.appendingPathComponent("access/grants.json"), key: .ephemeral())
        var scope = try XCTUnwrap(CoordinatorAccess(tab: source.tabs[0], group: source))
        let request = CLIRequest(command: "coordinate", target: "send_prompt",
            text: #"{"project":"Studio","session":"Worker","prompt":"Summarize status"}"#)
        XCTAssertFalse(hub.handle(request, owner: owner, store: store).ok)
        scope.set(.read, for: target)
        try hub.configure(owner, scope)
        XCTAssertFalse(hub.handle(request, owner: owner, store: store).ok)
        XCTAssertTrue(hub.state.jobs.isEmpty)
        scope.set(.control, for: target)
        try hub.configure(owner, scope)
        XCTAssertTrue(hub.handle(request, owner: owner, store: store).ok)
        let queued = try XCTUnwrap(hub.state.jobs.first)
        XCTAssertEqual(queued.state, .queued)
        store.groups[1].directory = root.path
        hub.tick(in: store)
        XCTAssertEqual(hub.state.jobs.first?.state, .cancelled)
        XCTAssertThrowsError(try hub.review(queued, allow: true, store: store))
        XCTAssertNil(store.terminal(ifRunning: target.tabs[0].id))
    }

    @MainActor func testProjectListAndPromptQueueHaveNoActionBudget() throws {
        let source = one, target = two, owner = source.tabs[0].id
        let store = Store(testing: [source, target])
        let hub = CoordinatorHub(file: root.appendingPathComponent("access/grants.json"), key: .ephemeral())
        var scope = try XCTUnwrap(CoordinatorAccess(tab: source.tabs[0], group: source))
        scope.set(.control, for: target)
        try hub.configure(owner, scope)
        let list = CLIRequest(command: "coordinate", target: "list_projects", text: "{}")
        let response = hub.handle(list, owner: owner, store: store)
        let result = try XCTUnwrap(response.result)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any])
        XCTAssertEqual((object["projects"] as? [[String: String]])?.first?["id"], target.id.uuidString)
        XCTAssertNil(object["remainingActions"])
        XCTAssertNil(object["parallel"])

        // Automatic dispatch is disabled, so this exercises only the local queue.
        let request = CLIRequest(command: "coordinate", target: "send_prompt",
            text: #"{"project":"Studio","session":"Worker","prompt":"Summarize status"}"#)
        for _ in 0..<32 {
            XCTAssertTrue(hub.handle(request, owner: owner, store: store).ok)
        }
        XCTAssertEqual(hub.state.jobs.count, 32)
        XCTAssertFalse(hub.handle(request, owner: owner, store: store).ok)
        XCTAssertNil(store.terminal(ifRunning: target.tabs[0].id))
    }
    #endif

    @MainActor func testSignedLegacyGrantsLoadWithoutRetainingActionCounters() throws {
        let source = one, target = two, owner = source.tabs[0].id
        var scope = try XCTUnwrap(CoordinatorAccess(tab: source.tabs[0], group: source))
        scope.set(.control, for: target)
        scope.resume = true
        var grant = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(scope)) as? [String: Any])
        grant["daily"] = 1
        grant["parallel"] = 1
        // Codable stores UUID-keyed dictionaries as alternating keys and values.
        let legacy: [String: Any] = [
            "access": [owner.uuidString, grant] as [Any],
            "jobs": [],
            "actions": [owner.uuidString, [Date().timeIntervalSinceReferenceDate]] as [Any]
        ]
        let file = root.appendingPathComponent("access/grants.json")
        let key = SettingsSigningKey.ephemeral()
        let storage = AuthenticatedSettingsFile(file, key: key)
        try storage.write(JSONSerialization.data(withJSONObject: legacy))
        let hub = CoordinatorHub(file: file, key: key)
        XCTAssertEqual(hub.state.access[owner], scope)
        try hub.configure(owner, scope)
        let saved = try XCTUnwrap(storage.read())
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        XCTAssertNil(payload["actions"])
        let rewritten = try XCTUnwrap((payload["access"] as? [Any])?.last as? [String: Any])
        XCTAssertNil(rewritten["daily"])
        XCTAssertNil(rewritten["parallel"])
        XCTAssertEqual(CoordinatorHub(file: file, key: key).state.access[owner], scope)
    }

    @MainActor func testLegacyAccessNeedsExplicitResetAndKeepsOriginal() throws {
        let source = one, owner = source.tabs[0].id, target = two, key = SettingsSigningKey.ephemeral()
        let file = root.appendingPathComponent("access/grants.json")
        var scope = try XCTUnwrap(CoordinatorAccess(tab: source.tabs[0], group: source))
        scope.set(.control, for: target)
        let unsigned = try JSONEncoder().encode(CoordinatorState(access: [owner: scope]))
        try PrivateSettingsFile(url: file).write { unsigned }
        let hub = CoordinatorHub(file: file, key: key)
        XCTAssertTrue(hub.canArchive)
        XCTAssertTrue(hub.state.access.isEmpty)
        XCTAssertThrowsError(try hub.configure(owner, scope))
        try hub.archiveUnverifiedAccess()
        let backup = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: file.deletingLastPathComponent(),
            includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasPrefix("grants.json.unverified-") })
        XCTAssertEqual(try Data(contentsOf: backup), unsigned)
        XCTAssertTrue(hub.state.access.isEmpty)
        XCTAssertFalse(hub.canArchive)
        try hub.configure(owner, scope)
        XCTAssertEqual(CoordinatorHub(file: file, key: key).state.access[owner], scope)
        XCTAssertTrue(CoordinatorHub(file: file, key: .ephemeral()).state.access.isEmpty)
    }

    @MainActor func testClaudeNeedsAnEmptyBoxAndThePastedPromptBeforeReturn() {
        let rule = String(repeating: "─", count: 20)
        let empty = [rule, "❯ ", rule, "? for shortcuts"]
        XCTAssertTrue(CoordinatorHub.claudeInput(empty, pasted: nil))
        XCTAssertFalse(CoordinatorHub.claudeInput(empty, pasted: "Check this"))
        XCTAssertFalse(CoordinatorHub.claudeInput(["❯", rule], pasted: nil))
        XCTAssertFalse(CoordinatorHub.claudeInput(empty + [rule, "❯ my draft", rule], pasted: nil))
        XCTAssertFalse(CoordinatorHub.claudeInput(empty + ["❯ 1. Allow"], pasted: nil))
        let filled = [rule, "❯ Check", "  this", rule]
        XCTAssertTrue(CoordinatorHub.claudeInput(filled, pasted: "Check this"))
        XCTAssertFalse(CoordinatorHub.claudeInput(filled, pasted: "Check the other one"))
        XCTAssertFalse(CoordinatorHub.claudeInput(filled, pasted: nil))
    }

    @MainActor func testReadNotesKeepsProjectBoundaryAndSizeBound() throws {
        let group = two, path = ProjectNotes.place(for: group).url
        XCTAssertEqual(try CoordinatorHub.notes(group)["exists"] as? Bool, false)
        let elsewhere = root.appendingPathComponent("other.md")
        try "private".write(to: elsewhere, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: path, withDestinationURL: elsewhere)
        XCTAssertThrowsError(try CoordinatorHub.notes(group))
        try FileManager.default.removeItem(at: path)
        try FileManager.default.linkItem(at: elsewhere, to: path)
        XCTAssertThrowsError(try CoordinatorHub.notes(group))
        try FileManager.default.removeItem(at: path)
        try String(repeating: "x", count: 99000).write(to: path, atomically: true, encoding: .utf8)
        let value = try CoordinatorHub.notes(group)
        XCTAssertEqual(value["truncated"] as? Bool, true)
        XCTAssertEqual((value["text"] as? String)?.count, 65536)
    }

    @MainActor func testOnlyPublishedConversationMessagesAreShared() {
        let blocks: [ChatBlock] = [.init(id: 0, kind: .user, text: "Prompt"),
                                   .init(id: 1, kind: .thinking, text: "private"),
                                   .init(id: 2, kind: .tools, text: "tool data"),
                                   .init(id: 3, kind: .note, text: "internal"),
                                   .init(id: 4, kind: .assistant, text: "Reply")]
        XCTAssertEqual(CoordinatorHub.messages(blocks, limit: 30).compactMap { $0["text"] as? String }, ["Prompt", "Reply"])
        XCTAssertEqual(CoordinatorHub.messages(blocks, limit: 1).compactMap { $0["role"] as? String }, ["assistant"])
    }

    @MainActor func testAmbiguousNamesAndUngrantableIDs() throws {
        let a = one, b = one
        XCTAssertThrowsError(try CoordinatorHub.resolve("hq", in: [a, b], name: \.name))
        XCTAssertThrowsError(try CoordinatorHub.resolve(b.id.uuidString, in: [a], name: \.name))
        XCTAssertEqual(try CoordinatorHub.resolve(a.id.uuidString, in: [a, b], name: \.name).id, a.id)
    }

    func testDistinctSessionsCanDispatchBeyondEightActivePrompts() throws {
        let source = one, owner = source.tabs[0].id
        var target = two
        target.tabs += (1...8).map { TabItem(name: "Worker \($0)") }
        var scope = try XCTUnwrap(CoordinatorAccess(tab: source.tabs[0], group: source))
        scope.set(.control, for: target)
        var data = CoordinatorState(access: [owner: scope])
        for tab in target.tabs {
            let job = CoordinatorJob(owner: owner, group: target, target: tab, text: "Check", key: nil)
            data.jobs.append(job)
            XCTAssertTrue(data.canDispatch(job))
            data.jobs[data.jobs.count - 1].transition(.working)
        }
        XCTAssertEqual(data.jobs.filter { $0.state.active }.count, 9)
    }

    func testSameSessionFIFOAcrossCoordinatorsAndRevocation() throws {
        let source = one, target = two, owner = source.tabs[0].id, other = UUID()
        var scope = try XCTUnwrap(CoordinatorAccess(tab: source.tabs[0], group: source))
        scope.set(.control, for: target)
        var data = CoordinatorState()
        data.configure(owner, access: scope)
        data.configure(other, access: scope)
        let first = CoordinatorJob(owner: owner, group: target, target: target.tabs[0], text: "one", key: nil)
        let second = CoordinatorJob(owner: other, group: target, target: target.tabs[0], text: "two", key: nil)
        let third = CoordinatorJob(owner: owner, group: target, target: TabItem(name: "New"), text: "three", key: nil)
        data.jobs = [first, second, third]
        XCTAssertTrue(data.canDispatch(first))
        XCTAssertFalse(data.canDispatch(second))
        data.jobs[0].transition(.working)
        XCTAssertFalse(data.canDispatch(second))
        XCTAssertTrue(data.canDispatch(third))
        data.jobs[0].transition(.done)
        XCTAssertTrue(data.canDispatch(second))
        XCTAssertTrue(data.canDispatch(third))
        data.configure(owner, access: nil)
        XCTAssertEqual(data.jobs, [second])
        XCTAssertFalse(data.canDispatch(third))
        XCTAssertTrue(data.canDispatch(second))
        scope.set(.read, for: target)
        data.configure(other, access: scope)
        XCTAssertTrue(data.jobs.isEmpty)
        XCTAssertFalse(data.canDispatch(second))
    }

    @MainActor func testRecoveryNeverReplaysAndRevocationSurvivesRestart() throws {
        let source = one, target = two, owner = source.tabs[0].id
        var scope = try XCTUnwrap(CoordinatorAccess(tab: source.tabs[0], group: source))
        scope.set(.control, for: target)
        let file = root.appendingPathComponent("access/grants.json")
        let key = SettingsSigningKey.ephemeral()
        let hub = CoordinatorHub(file: file, key: key)
        try hub.configure(owner, scope)
        try hub.commit { state in
            for phase in [CoordinatorJob.State.queued, .starting, .sent, .working, .done] {
                var job = CoordinatorJob(owner: owner, group: target, target: target.tabs[0], text: "pending", key: nil)
                job.transition(phase)
                state.jobs.append(job)
            }
        }
        XCTAssertThrowsError(try hub.configure(target.tabs[0].id, scope))
        let reopened = CoordinatorHub(file: file, key: key)
        XCTAssertEqual(reopened.state.jobs.map(\.state), [.review, .review, .failed, .failed, .done])
        XCTAssertEqual(reopened.state.jobs.map(\.prompt), ["pending", "pending", "", "", ""])
        XCTAssertTrue(reopened.state.jobs.allSatisfy { !reopened.state.canDispatch($0) })
        XCTAssertEqual(reopened.state.access[owner], scope)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.deletingLastPathComponent().path)
        XCTAssertTrue(CoordinatorHub(file: file, key: key).state.access.isEmpty)
        XCTAssertThrowsError(try reopened.configure(owner, scope))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.deletingLastPathComponent().path)
        try reopened.configure(owner, nil)
        let revoked = CoordinatorHub(file: file, key: key)
        XCTAssertTrue(revoked.state.jobs.isEmpty)
        XCTAssertNil(revoked.state.access[owner])
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        let unsafe = CoordinatorHub(file: file, key: key)
        XCTAssertNotNil(unsafe.issue)
        XCTAssertThrowsError(try unsafe.configure(owner, scope))
        try Data("bad state".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        XCTAssertThrowsError(try CoordinatorHub(file: file, key: key).configure(owner, scope))
    }

    func testProtocolRejectsUnknownFieldsTypesAndBounds() throws {
        XCTAssertEqual(Set(CoordinatorTool.allCases.map(\.rawValue)).count, 13)
        for method in CoordinatorTool.allCases {
            XCTAssertTrue(JSONSerialization.isValidJSONObject(method.schema))
            XCTAssertThrowsError(try method.validate(["access": "control"]))
        }
        let base: [String: Any] = ["project": "team", "session": "api"]
        for n in [0, -1, 31, Int.max, true, NSNull(), "2", 2.5, ["a"], ["a":1]] as [Any] {
            XCTAssertThrowsError(try CoordinatorTool.conversation.validate(base.merging(["limit": n]) { $1 }))
        }
        for n in 1...30 { XCTAssertNoThrow(try CoordinatorTool.conversation.validate(base.merging(["limit": n]) { $1 })) }
        XCTAssertThrowsError(try CoordinatorTool.prompt.validate(base.merging(["prompt": String(repeating: "a", count: 32769)]) { $1 }))
        XCTAssertThrowsError(try CoordinatorTool.create.validate(["project":"p", "name":"t", "provider":"shell"]))
        XCTAssertThrowsError(try CoordinatorTool.wait.validate(["job": "id", "timeout": 31]))
        XCTAssertThrowsError(try CoordinatorTool.manage.validate(["project": "x", "action": "approve"]))
    }

    func testCredentialsExcludedFromSavedAndLaunchConfigurations() throws {
        let secret = "only-in-the-child-environment"
        let env = ["OMUX_TOKEN": secret]
        let server = SharedMCPServer(name: "coordinator", target: "/omux", arguments: ["mcp"], sessionEnvironment: env)
        for data in [try JSONEncoder().encode(server), try JSONSerialization.data(withJSONObject: server.codex),
                     try JSONSerialization.data(withJSONObject: server.claude)] {
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(secret))
        }
        XCTAssertNil(try JSONDecoder().decode(SharedMCPServer.self, from: JSONEncoder().encode(server)).sessionEnvironment)
        XCTAssertEqual(server.codex["env_vars"] as? [String], ["OMUX_TOKEN"])
        XCTAssertEqual((try server.gemini(environment: [:])["env"] as? [[String:String]])?.first?["value"], secret)
        let http = SharedMCPServer(name: "external", transport: .http, target: "https://example.invalid/mcp",
                                   tokenVariable: "OMUX_TOKEN", agents: [.codex], allProjects: true)
        XCTAssertNotNil(http.problem)
    }

    func testStdioDiscoveryAndUnauthorisedCalls() throws {
        let products = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        let binary = products.appendingPathComponent("omux-cli")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: binary.path), "Build omux-cli alongside the app")
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = binary
        process.arguments = ["mcp"]
        process.environment = [:]
        process.standardInput = input
        process.standardOutput = output
        let requests = """
        {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}
        {"jsonrpc":"2.0","method":"notifications/initialized"}
        {"jsonrpc":"2.0","id":2,"method":"server/discover"}
        {"jsonrpc":"2.0","id":3,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28"}}}
        {"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"list_projects"}}
        {"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"grant_access"}}
        {"jsonrpc":"2.0","id":6,"method":"ping"}
        """
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: Data((requests + "\n").utf8))
        try input.fileHandleForWriting.close()
        let data = try XCTUnwrap(output.fileHandleForReading.readToEnd())
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        typealias JSON = [String: Any]
        let replies = try data.split(separator: 10).map { try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0)) as? JSON) }
        XCTAssertEqual(replies.compactMap { $0["id"] as? Int }, Array(1...6))
        guard replies.count == 6 else { return }
        XCTAssertEqual((replies[0]["result"] as? JSON)?["protocolVersion"] as? String, "2025-11-25")
        for reply in replies[1...2] {
            let result = try XCTUnwrap(reply["result"] as? JSON)
            XCTAssertEqual(result["cacheScope"] as? String, "private")
            XCTAssertNotNil(result["ttlMs"] as? Int)
        }
        let tools = try XCTUnwrap((replies[2]["result"] as? JSON)?["tools"] as? [JSON])
        XCTAssertEqual(tools.compactMap { $0["name"] as? String }, CoordinatorTool.allCases.map(\.rawValue))
        XCTAssertEqual((replies[3]["result"] as? JSON)?["isError"] as? Bool, true)
        XCTAssertEqual((replies[4]["error"] as? JSON)?["code"] as? Int, -32602)
    }
}
