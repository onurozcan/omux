import XCTest
@testable import omux

final class HeadquartersTests: XCTestCase {
    @MainActor
    func testHQSendRequiresLiveInputEvenWithStaleStatus() {
        var codex = TabRuntime(provider: .codex, agentConnected: true, agentConnectedAt: .distantPast,
                               tuiReady: true, statusState: .done)
        func check(_ rt: TabRuntime, foreground: Bool, seconds: TimeInterval = 0,
                   launching: Bool = false, prompt: Bool = false, dialog: Bool = false) -> HQDelivery.Readiness {
            HQDelivery.readiness(rt, launching: launching, foreground: foreground, prompt: prompt, dialog: dialog, elapsed: seconds)
        }
        XCTAssertEqual(check(codex, foreground: false, prompt: true), .wait)
        XCTAssertEqual(check(codex, foreground: false, seconds: 4, launching: true), .wait)
        guard case .failed = check(codex, foreground: false, seconds: 4) else { return XCTFail("Idle shell") }
        XCTAssertEqual(check(codex, foreground: true), .send)
        guard case .failed = check(codex, foreground: true, dialog: true) else { return XCTFail("Dialog") }
        codex.tuiReady = false
        XCTAssertEqual(check(codex, foreground: true, seconds: 12), .wait)
        XCTAssertEqual(check(codex, foreground: true, prompt: true), .send)
        guard case .failed = check(codex, foreground: true, seconds: 25) else { return XCTFail("Startup timeout") }
        codex.exited = true
        guard case .failed = check(codex, foreground: true, prompt: true) else { return XCTFail("Exited") }
        let claude = TabRuntime(provider: .claude, statusState: .idle)
        XCTAssertEqual(check(claude, foreground: false), .wait)
        XCTAssertEqual(check(claude, foreground: true), .send)
        let failed = TabRuntime(provider: .codex, statusState: .error, statusDetail: "Connection closed")
        XCTAssertEqual(check(failed, foreground: false), .failed("Connection closed"))
    }

    @MainActor
    func testHQDeliveryMatchesOnlyTheUnconfirmedMessage() throws {
        let model = SessionTranscript(tab: TabItem(name: "HQ"), provider: .claude,
                                      claudeFile: { nil }, codexThread: { nil })
        model.echo("Previous", queued: true)
        model.echo("Next", queued: false)
        let time = try XCTUnwrap(model.blocks.last?.time)
        XCTAssertEqual(HQDelivery.pendingEcho(time, in: model), 1)
        model.dismissEcho(1)
        XCTAssertNil(HQDelivery.pendingEcho(time, in: model))
        XCTAssertEqual(model.blocks.filter(\.isWaiting).map(\.text), ["Previous"])
        model.echo("Confirmed", queued: false)
        let confirmed = try XCTUnwrap(model.blocks.last?.time)
        model.ingest([["type": "user", "message": ["role": "user", "content": "Confirmed"]]])
        XCTAssertNil(HQDelivery.pendingEcho(confirmed, in: model))
        XCTAssertTrue(model.blocks.contains { $0.text == "Confirmed" && $0.pending == nil })
    }

    func testSelectAllAppliesOnlyToCurrentLocalProjectsInTheDraft() throws {
        let hq = Headquarters(agent: .codex)
        let saved = try XCTUnwrap(CoordinatorAccess(tab: hq.tab, group: hq.group))
        var draft = saved
        var studio = TabGroup(name: "Studio", directory: "/tmp")
        let docs = TabGroup(name: "Docs", directory: "/")
        var remote = TabGroup(name: "Remote", directory: "/tmp")
        remote.host = "example.invalid"
        let projects = [studio, remote, docs, TabGroup(name: "No folder"), TabGroup(name: "Relative", directory: "docs")]
        let all = CoordinatorAccess.Selection(projects, filter: "  ")
        XCTAssertFalse(all.filtered)
        XCTAssertEqual(all.projects, [studio, docs])
        all.apply(.control, to: &draft)
        XCTAssertEqual(draft.grants.count, 2)
        XCTAssertEqual(draft.mode(studio), .control)
        XCTAssertEqual(draft.mode(docs), .control)
        XCTAssertFalse(draft.resume)
        XCTAssertTrue(saved.grants.isEmpty)
        XCTAssertEqual(draft.mode(TabGroup(name: "Future", directory: "/tmp")), .off)
        draft.set(.read, for: docs)
        XCTAssertEqual(draft.mode(docs), .read)
        XCTAssertEqual(draft.mode(studio), .control)
        studio.directory = "/"
        XCTAssertEqual(draft.mode(studio), .off)
        draft.set(.control, for: TabGroup(name: "Closed", directory: "/tmp"))
        all.apply(.off, to: &draft)
        XCTAssertEqual(draft, saved)
    }

    func testSelectAllMatchesPreservesHiddenProjectAccess() throws {
        let hq = Headquarters(agent: .claude)
        var draft = try XCTUnwrap(CoordinatorAccess(tab: hq.tab, group: hq.group))
        let projects = [TabGroup(name: "API server", directory: "/tmp"),
                        TabGroup(name: "Studio", directory: "/"),
                        TabGroup(name: "Public api", directory: "/Users")]
        CoordinatorAccess.Selection(projects, filter: "").apply(.read, to: &draft)
        let matches = CoordinatorAccess.Selection(projects, filter: " api ")
        XCTAssertTrue(matches.filtered)
        XCTAssertEqual(matches.total, 3)
        XCTAssertEqual(matches.projects, [projects[0], projects[2]])
        matches.apply(.control, to: &draft)
        XCTAssertEqual(projects.map { draft.mode($0) }, [.control, .read, .control])
        let unchanged = draft
        CoordinatorAccess.Selection(projects, filter: "missing").apply(.off, to: &draft)
        XCTAssertEqual(draft, unchanged)
        matches.apply(.off, to: &draft)
        XCTAssertEqual(projects.map { draft.mode($0) }, [.off, .read, .off])
    }

    func testSeparateConversationSurvivesRestoreWithoutProjectOrGrant() throws {
        let project = TabGroup(name: "Project", directory: "/tmp", tabs: [TabItem(name: "Test")])
        var hq = Headquarters(agent: .codex)
        hq.tab.codexThreadID = "saved-thread"
        let data = try JSONEncoder().encode(Workspace(groups: [project], headquarters: hq))
        let loaded = try JSONDecoder().decode(Workspace.self, from: data)
        XCTAssertEqual(loaded.groups, [project])
        let restored = try XCTUnwrap(loaded.headquarters)
        XCTAssertEqual(restored.id, hq.id)
        XCTAssertEqual(restored.tab, hq.tab)
        XCTAssertEqual(restored.group.sessionView, "transcript")
        let permissions = try XCTUnwrap(CoordinatorAccess(tab: restored.tab, group: restored.group))
        XCTAssertTrue(permissions.matches(hq.tab, in: hq.group))
        XCTAssertEqual(permissions.mode(project), .off)
    }

    func testHQCannotReuseProjectTabOrInheritLaunchOptions() throws {
        var hq = Headquarters(agent: .claude)
        let project = TabGroup(name: "Project", tabs: [hq.tab])
        XCTAssertFalse(hq.valid(in: [project]))
        XCTAssertFalse(Headquarters(agent: .shell).valid(in: []))
        hq.tab.command = "claude --dangerously-skip-permissions"
        XCTAssertFalse(hq.valid(in: []))
        hq.tab.command = "claude"
        hq.tab.directory = "/tmp"
        let data = try JSONEncoder().encode(Workspace(groups: [], headquarters: hq))
        XCTAssertNil(try JSONDecoder().decode(Workspace.self, from: data).headquarters)
    }

    func testHQRequiresAPrivateDirectory() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = root.appendingPathComponent("HQ")
        defer { try? fm.removeItem(at: root) }
        try Headquarters.prepareDirectory(at: dir)
        let link = root.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: dir)
        XCTAssertThrowsError(try Headquarters.prepareDirectory(at: link))
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        XCTAssertThrowsError(try Headquarters.prepareDirectory(at: dir))
    }

    @MainActor
    func testOneWorkflowDestinationRemembersSeparateProjectViews() throws {
        XCTAssertEqual(WorkspacePage.tools, [.workflows, .notes, .activity])
        XCTAssertFalse(WorkspacePage.activity.global)
        XCTAssertEqual(WorkspacePage.activity.destination, .activity)
        XCTAssertTrue(WorkspacePage.hq.global)
        XCTAssertEqual(WorkspacePage.board.destination, .workflows)
        XCTAssertEqual(WorkspacePage.canvas.destination, .workflows)
        let key = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let home = HomeState(defaults: defaults)
        let first = UUID(), second = UUID(), a = UUID(), b = UUID()
        home.workflows.visit(.canvas, project: first, flow: a)
        home.workflows.visit(.board, project: second, flow: b)
        home.workflows.visit(.workflows, project: first, flow: nil)
        let reopened = HomeState(defaults: defaults)
        XCTAssertEqual(reopened.workflows.view(in: first), .canvas)
        XCTAssertEqual(reopened.workflows.view(in: second), .board)
        XCTAssertEqual(reopened.workflow, [first: a, second: b])
        reopened.workflows.visit(.board, project: first, flow: nil)
        XCTAssertEqual(reopened.workflow[first], a)
        XCTAssertEqual(reopened.workflows.view(in: first), .board)
    }

    func testScopeMustBeOfferedByTheExactRequest() throws {
        func codex(_ offered: [Any]?) throws -> CodexApproval {
            var params: [String: Any] = ["threadId": "thread", "turnId": "turn", "command": "pwd"]
            params["availableDecisions"] = offered
            return try XCTUnwrap(CodexApproval(message: ["id": 1, "method": "item/commandExecution/requestApproval", "params": params]))
        }
        let simple = try codex(nil)
        XCTAssertEqual(simple.decision(.allow), "accept")
        XCTAssertEqual(simple.decision(.deny), "decline")
        XCTAssertNil(simple.decision(.other("acceptForSession")))
        XCTAssertNotEqual(simple, try codex(nil), "A restarted agent may reuse request numbers.")
        let limited = try codex(["decline", ["acceptWithExecpolicyAmendment": [:]]])
        XCTAssertFalse(PermissionRequest.codex(limited).allowsOnce)
        XCTAssertEqual(limited.decision(.deny), "decline")
        let session = try codex(["accept", "acceptForSession", "decline"])
        XCTAssertEqual(session.decision(.other("acceptForSession")), "acceptForSession")
        XCTAssertNil(session.decision(.other("unknown")))
        XCTAssertEqual(PermissionRequest.codex(session).additional.count, 1)
        let gemini = GeminiApproval(request: "id", params: ["options": [
            ["optionId": "all", "name": "Always allow", "kind": "allow_always"],
            ["optionId": "no", "name": "No", "kind": "reject_once"]
        ]])
        XCTAssertFalse(PermissionRequest.gemini(gemini).allowsOnce)
        XCTAssertEqual(PermissionRequest.gemini(gemini).additional.first?.id, "all")
        XCTAssertEqual(PermissionRequest.gemini(gemini).denial, "Deny")
    }

    func testClaudeOptionTwoMayDenyOrSetALastingRule() {
        let option = "Yes, allow all edits during this session"
        XCTAssertEqual(ClaudePermissionMenu.additional(["1. Yes", " ❯ 2. " + option]).first?.title, option)
        XCTAssertNil(ClaudePermissionMenu.additional(["2. " + option, "1. Yes", "2. No"]).first?.title)
        XCTAssertNil(ClaudePermissionMenu.additional(["2. No, don't ask again"]).first?.title)
        XCTAssertNil(ClaudePermissionMenu.additional(["2. Yes, keep planning"]).first?.title)
        XCTAssertNil(Store.allowKeys(for: ["❯ Allow always", "  Deny"]))
        XCTAssertNil(Store.allowKeys(for: ["❯ 1. Allow all edits", "2. No"]))
        XCTAssertEqual(Store.allowKeys(for: ["1. Yes", "❯ 2. " + option]), "1")
        XCTAssertEqual(Store.allowKeys(for: ["❯ Yes", "No"]), "\r")
        XCTAssertEqual(Store.allowKeys(for: ["Yes", "❯ No"]), "\u{1b}[A\r")
    }

    func testAmbiguousGeminiChoicesRetainEveryID() {
        let approval = GeminiApproval(request: "test", params: ["options": [
            ["optionId": "a", "name": "Allow path A", "kind": "allow_once"],
            ["optionId": "b", "name": "Allow path B", "kind": "allow_once"],
            ["optionId": "c", "name": "Reject", "kind": "reject_once"]
        ]])
        XCTAssertFalse(PermissionRequest.gemini(approval).allowsOnce)
        XCTAssertEqual(PermissionRequest.gemini(approval).additional.map(\.id), ["a", "b"])
        XCTAssertEqual(approval.single("reject_once")?.id, "c")
    }
}
