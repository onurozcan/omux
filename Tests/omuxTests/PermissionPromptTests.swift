import SwiftUI
import XCTest
@testable import omux
@testable import OmuxCore

final class PermissionPromptTests: XCTestCase {
    private func runtime(_ message: String?, provider: SessionProvider? = .claude) -> TabRuntime {
        var rt = TabRuntime()
        rt.provider = provider
        rt.statusState = .blocked
        rt.statusKind = "permission"
        rt.statusDetail = message
        return rt
    }

    /// Allow/Deny answer tool prompts; Claude Code reports other dialogs as "permission" too,
    /// and their first option isn't a plain yes.
    func testOnlyToolPromptsGetAllowAndDeny() {
        XCTAssertTrue(runtime("approve Write: /tmp/x.txt").awaitsPermission)
        XCTAssertTrue(runtime("approve Bash: ls -la").awaitsPermission)
        XCTAssertTrue(runtime("approve mcp__github__create_issue: x").awaitsPermission)
        XCTAssertTrue(runtime("approve omux-tools - start_session (MCP)").awaitsPermission)
        XCTAssertTrue(runtime("approve claude.ai Google Drive - search_files (MCP): report").awaitsPermission)
        XCTAssertFalse(runtime("approve message from a - b (MCP)").awaitsPermission)
        XCTAssertTrue(runtime(nil).awaitsPermission)
        // Claude Code's generic label, used when it has no description for the call.
        XCTAssertTrue(runtime("permission prompt").awaitsPermission)
        XCTAssertFalse(runtime("awaiting input").awaitsPermission)
        XCTAssertFalse(runtime("awaiting input: build-bot").awaitsPermission)
        XCTAssertFalse(runtime("approve plan").awaitsPermission)
        XCTAssertFalse(runtime("approve message from build-bot").awaitsPermission)
        XCTAssertTrue(runtime("Approve file changes in Codex", provider: .codex).awaitsPermission)
    }

    @MainActor
    func testSidebarReviewFitsTheSessionNameLine() {
        _ = NSApplication.shared
        for session in ["Studio", String(repeating: "Long session ", count: 30)] {
            let chip = SidebarPermissionReview(session: session) { XCTFail("Measuring cannot choose an action") }
            let size = NSHostingView(rootView: chip).fittingSize
            XCTAssertEqual(size.height, 18, accuracy: 0.5)
            XCTAssertGreaterThan(size.width, 40)
            XCTAssertLessThanOrEqual(size.width, 64)
        }
    }

    func testPermissionReviewShowsFullContextAndDistinguishesRepeatedRequests() throws {
        let path = String(repeating: "folder/", count: 75) + "report.md"
        let tool: [String: Any] = ["title": "Read report", "rawInput": ["file_path": path]]
        func prompt() -> PermissionRequest {
            .gemini(GeminiApproval(request: 1, params: ["toolCall": tool]))
        }
        let first = prompt()
        XCTAssertEqual(first.reviewText, "Read report\n" + path)
        XCTAssertNotEqual(first.reviewID, prompt().reviewID)
        let params = ["threadId": "thread", "turnId": "turn", "command": "pwd", "reason": "Check folder"]
        let message: [String: Any] = ["id": 1, "method": "item/commandExecution/requestApproval", "params": params]
        let approval = PermissionRequest.codex(try XCTUnwrap(CodexApproval(message: message)))
        XCTAssertEqual(approval.reviewText, "Check folder\npwd")
        XCTAssertNotEqual(approval.reviewID, PermissionRequest.codex(try XCTUnwrap(CodexApproval(message: message))).reviewID)
        let snapshot = PermissionSnapshot(terminal: ObjectIdentifier(self), generation: 1, stamp: Date())
        let plain = PermissionRequest.claude(detail: "Read report", snapshot: snapshot, once: nil, extended: [])
        let loaded = PermissionRequest.claude(detail: "Read report", snapshot: snapshot, once: "y", extended: [("2", "For this session")])
        XCTAssertEqual(plain.reviewID, loaded.reviewID, "Loading the available choices keeps the same request")
    }
}
