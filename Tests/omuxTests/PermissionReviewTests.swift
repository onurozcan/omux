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
