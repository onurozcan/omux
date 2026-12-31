import XCTest
@testable import omux

final class PermissionScopeTests: XCTestCase {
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
        XCTAssertNil(ClaudePermissionMenu.once(["❯ Allow always", "  Deny"]))
        XCTAssertNil(ClaudePermissionMenu.once(["❯ 1. Allow all edits", "2. No"]))
        XCTAssertEqual(ClaudePermissionMenu.once(["1. Yes", "❯ 2. " + option]), "1")
        XCTAssertEqual(ClaudePermissionMenu.once(["❯ Yes", "No"]), "\r")
        XCTAssertEqual(ClaudePermissionMenu.once(["Yes", "❯ No"]), "\u{1b}[A\r")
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
