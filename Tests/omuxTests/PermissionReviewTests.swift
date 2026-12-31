import SwiftUI
import XCTest
@testable import omux
import OmuxCore

final class PermissionReviewTests: XCTestCase {
    private func request(_ method: String, fields: [String: Any]) -> [String: Any] {
        var parameters = fields
        parameters["threadId"] = "thread"
        parameters["turnId"] = "turn"
        return ["method": method, "params": parameters, "id": 1]
    }

    func testScopeAndContentsAreBoundToTheDisplayedProfile() throws {
        let grants: [String: Any] = [
            "fileSystem": ["read": ["/tmp/report.txt"], "write": NSNull(),
                           "entries": [["path": ["type": "special", "value": ["kind": "project_roots"]], "access": "write"]]],
            "network": ["enabled": true]
        ]
        let message = request("item/permissions/requestApproval", fields: ["permissions": grants])
        let action = try XCTUnwrap(CodexApproval(message: message))
        let shown = PermissionRequest.codex(action)
        XCTAssertTrue(shown.detail.contains("Network access"))
        XCTAssertTrue(shown.detail.contains("Write project roots"))
        XCTAssertTrue(shown.detail.contains("/tmp/report.txt"))
        XCTAssertFalse(shown.allowsOnce)
        XCTAssertEqual(shown.approval, "Allow this turn")
        XCTAssertEqual(shown.denial, "Deny")
        XCTAssertEqual(shown.additional.map(\.id), ["strict", "session"])
        XCTAssertEqual(action.result(.allow)?["scope"] as? String, "turn")
        XCTAssertEqual(action.result(.other("strict"))?["strictAutoReview"] as? Bool, true)
        XCTAssertEqual(action.result(.other("session"))?["scope"] as? String, "session")
        XCTAssertEqual(action.result(.other("session"))?["permissions"] as? NSDictionary, grants as NSDictionary)
        XCTAssertNil(action.result(.other("acceptForSession")))
        XCTAssertEqual(action.result(.deny)?["permissions"] as? NSDictionary, [:])
        XCTAssertNil(CodexPermissionProfile(["network": ["enabled": true, "unknown": true]]))
        XCTAssertNil(CodexPermissionProfile(["fileSystem": ["entries": [["access": "other"]]]]))
        XCTAssertNil(CodexPermissionProfile([:]))
    }

    /// Turning it down stands first and quiet, going on last and strong, whoever asks.
    func testTheWayAheadIsTheLastButton() throws {
        func buttons(_ request: PermissionRequest) -> [String] {
            PermissionActions(request: request) { _ in }.items.map { "\($0.kind) \($0.title)" }
        }
        func codex(_ method: String, _ fields: [String: Any]) throws -> [String] {
            buttons(.codex(try XCTUnwrap(CodexApproval(message: request(method, fields: fields)))))
        }
        XCTAssertEqual(try codex("item/commandExecution/requestApproval", ["command": "ls", "availableDecisions": ["accept", "acceptForSession", "cancel"]]),
                       ["ghost Cancel turn", "secondary Allow for this session", "primary Allow once"])
        XCTAssertEqual(try codex("item/permissions/requestApproval", ["permissions": ["network": ["enabled": true]]]).last, "primary Allow this turn")
        let ask = try XCTUnwrap(ClaudeRequest(["tool_name": "Bash", "tool_input": ["command": "npm test"], "permission_suggestions": [
            ["type": "addRules", "rules": [["toolName": "Bash", "ruleContent": "npm test:*"]], "behavior": "allow", "destination": "session"]
        ]]))
        let shown = buttons(.claudeCode(ask))
        XCTAssertEqual([shown.first, shown.last], ["ghost Deny", "primary Allow once"])
        XCTAssertEqual(shown.count, 3)
        XCTAssertTrue(shown[1].hasPrefix("secondary "))
    }

    /// An edit names whole passages, of which it often changes one line.
    @MainActor
    func testAnEditShowsWhatChangesAndWhatStandsBesideIt() {
        func shown(_ old: String?, _ new: String?) -> [String] {
            DiffPreview.lines(old: old, new: new).map { line in
                switch line.kind {
                case .removed: "-" + line.text
                case .added: "+" + line.text
                case .same: " " + line.text
                case .gap: "~"
                }
            }
        }
        let passage = (1...9).map { "line \($0)" }
        var changed = passage
        changed[4] = "line five"
        XCTAssertEqual(shown(passage.joined(separator: "\n"), changed.joined(separator: "\n")),
                       ["~", " line 3", " line 4", "-line 5", "+line five", " line 6", " line 7", "~"])
        XCTAssertEqual(shown(nil, "a\nb\n"), ["+a", "+b"], "A line break at the end isn't a line")
        XCTAssertEqual(shown("a\nb", ""), ["-a", "-b"])
        XCTAssertEqual(shown("a", "a\n"), [], "Only the line break at the end changes")
        XCTAssertEqual(shown("a\nb\nc", "a\nx\nb\nc"), [" a", "+x", " b", " c"])
        // Too much to compare line by line: all that goes, then all that comes.
        let before = (0..<600).map { "old \($0)" }.joined(separator: "\n"), after = (0..<600).map { "new \($0)" }.joined(separator: "\n")
        let long = shown(before, after)
        XCTAssertEqual(long.count, 1200)
        XCTAssertEqual([long[0], long[599], long[600]], ["-old 0", "-old 599", "+new 0"])
    }

    func testAFileIsNamedByItsPlaceInTheFolder() {
        XCTAssertEqual(ClaudeRequest.place(of: "/work/app/src/a.swift", in: "/work/app"), "src/a.swift")
        for outside in ["/work/app2/a.swift", "/etc/hosts", "/work/app/../secret", "/work/app/"] {
            XCTAssertEqual(ClaudeRequest.place(of: outside, in: "/work/app"), outside, "Another place is worth noticing")
        }
        XCTAssertEqual(ClaudeRequest.place(of: "/a.txt", in: "/"), "/a.txt")
        XCTAssertEqual(ClaudeRequest.place(of: "/a.txt", in: nil), "/a.txt")
    }

    func testASessionSaysWhatItWaitsForInPlainWords() {
        func line(_ detail: String?, _ kind: String? = nil, _ provider: SessionProvider = .claude) -> String? {
            var rt = TabRuntime(provider: provider)
            (rt.statusState, rt.statusDetail, rt.statusKind) = (.blocked, detail, kind)
            return rt.statusLine()
        }
        XCTAssertEqual(line("approve Bash: npm test"), "Needs you · Bash: npm test")
        XCTAssertEqual(line("permission prompt"), "Needs you")
        XCTAssertEqual(line(nil, "permission", .codex), "Needs you")
        XCTAssertEqual(line("approve ExitPlanMode: 1. Read"), "Plan ready to review")
        XCTAssertEqual(line("Which one?", "question"), "Waiting for your answer")
    }

    @MainActor
    func testBlockedBeforeDetailsAndDuplicateTurnStartedKeepTheApproval() throws {
        let manager = CodexManager(), tab = UUID()
        manager.register(tabID: tab, threadID: "thread")
        var rt = TabRuntime(provider: .codex)
        manager.onStatus = { _, status in
            rt.statusState = status.state
            rt.statusKind = status.kind
            rt.statusDetail = status.detail
        }
        manager.receive(["method": "thread/status/changed", "params": [
            "threadId": "thread", "status": ["type": "active", "activeFlags": ["waitingOnApproval"]]
        ]], owner: tab)
        XCTAssertTrue(rt.awaitsPermission)
        XCTAssertNil(manager.approval(for: tab))
        manager.receive(request("mcpServer/elicitation/request", fields: [
            "serverName": "demo", "message": "Read report?", "mode": "form",
            "requestedSchema": ["type": "object", "properties": [:]],
            "_meta": ["codex_approval_kind": "mcp_tool_call", "persist": ["session", "always"]]
        ]), owner: tab)
        let original = try XCTUnwrap(manager.approval(for: tab))
        XCTAssertTrue(rt.awaitsPermission)
        XCTAssertEqual(original.additional.map(\.id), ["accept", "accept_session", "accept_always", "cancel"])
        XCTAssertEqual(original.result(.other("accept_session"))?["_meta"] as? [String: String], ["persist": "session"])
        manager.receive(["method": "turn/started", "params": ["threadId": "thread", "turn": ["id": "turn"]]], owner: tab)
        XCTAssertEqual(manager.approval(for: tab), original)
        manager.receive(["method": "serverRequest/resolved", "params": ["threadId": "thread", "requestId": 1]], owner: tab)
        XCTAssertFalse(rt.awaitsPermission)
        XCTAssertNil(manager.approval(for: tab))
    }

    @MainActor
    func testStatusOnlyChildApprovalSurfacesAndClearsOnItsParent() {
        let manager = CodexManager(), tab = UUID()
        manager.register(tabID: tab, threadID: "thread")
        var current: CodexStatus?
        manager.onStatus = { _, status in current = status }
        manager.receive(["method": "turn/started", "params": ["threadId": "thread", "turn": ["id": "turn"]]], owner: tab)
        manager.restoreAgents([["id": "child", "parentThreadId": "thread", "status": [
            "type": "active", "activeFlags": ["waitingOnApproval"]
        ]]], owner: tab)
        XCTAssertEqual(current?.kind, "approval")
        manager.receive(["method": "thread/status/changed", "params": [
            "threadId": "child", "status": ["type": "active", "activeFlags": []]
        ]], owner: tab)
        XCTAssertEqual(current?.state, .working)
        XCTAssertNil(current?.kind)
    }

    @MainActor
    func testActionRowsAreCompactAndWrapAllChoices() throws {
        _ = NSApplication.shared
        let message = request("item/fileChange/requestApproval", fields: ["reason": "Edit README.md"])
        let shown = PermissionRequest.codex(try XCTUnwrap(CodexApproval(message: message)))
        let actions = PermissionActions(request: shown) { _ in XCTFail("Measuring cannot answer") }
        func measure(_ width: CGFloat) -> CGSize {
            NSHostingView(rootView: actions.frame(width: width).fixedSize(horizontal: false, vertical: true)).fittingSize
        }
        let wide = measure(560), narrow = measure(165)
        XCTAssertEqual(wide.height, 24, accuracy: 1)
        XCTAssertGreaterThan(narrow.height, wide.height)
        XCTAssertLessThanOrEqual(narrow.height, 112)
    }
}
