import XCTest
@testable import omux

final class CodexElicitationTests: XCTestCase {
    private func form(_ meta: [String: Any]) -> [String: Any] {
        ["threadId": "thread", "turnId": "turn", "serverName": "calendar", "mode": "form",
         "message": "Create this event?", "_meta": meta,
         "requestedSchema": ["type": "object", "properties": [String: Any]()]]
    }

    func testToolApprovalReturnsOnlyTheChosenPersistence() throws {
        let request = try XCTUnwrap(CodexElicitation(params: form([
            "codex_approval_kind": "mcp_tool_call", "tool_name": "create_event",
            "persist": ["session", "always"], "tool_params": ["title": "Planning"]
        ])))
        XCTAssertTrue(request.detail.contains("calendar"))
        XCTAssertTrue(request.detail.contains("create_event"))
        XCTAssertTrue(request.detail.contains("Planning"))
        XCTAssertEqual(request.additional.map(\.id), ["accept", "accept_session", "accept_always", "cancel"])
        for (id, scope) in [("accept_session", "session"), ("accept_always", "always")] {
            let reply = try XCTUnwrap(request.result(.other(id)))
            let expected: [String: Any] = ["action": "accept", "content": NSNull(), "_meta": ["persist": scope]]
            XCTAssertEqual(reply as NSDictionary, expected as NSDictionary)
        }
        let once = try XCTUnwrap(request.result(.other("accept")))
        XCTAssertEqual(once["action"] as? String, "accept")
        XCTAssertTrue(once["content"] is NSNull)
        XCTAssertTrue(once["_meta"] is NSNull)
        let cancel = try XCTUnwrap(request.result(.other("cancel")))
        XCTAssertEqual(cancel["action"] as? String, "cancel")
        XCTAssertEqual(cancel["_meta"] as? [String: String], ["codex_approval_cancellation_reason": "user"])
        XCTAssertNil(request.result(.other("decline")))
    }

    func testOnlyExplicitlyOfferedScopesCanBeSent() throws {
        let meta = ["codex_approval_kind": "mcp_tool_call"]
        let once = try XCTUnwrap(CodexElicitation(params: form(meta)))
        XCTAssertEqual(once.additional.map(\.id), ["accept", "cancel"])
        XCTAssertNil(once.result(.allow))
        XCTAssertNil(once.result(.deny))
        XCTAssertNil(once.result(.other("accept_session")))
        let session = try XCTUnwrap(CodexElicitation(params: form([
            "codex_approval_kind": "mcp_tool_call", "persist": "session"
        ])))
        XCTAssertEqual(session.additional.map(\.id), ["accept", "accept_session", "cancel"])
        XCTAssertNil(session.result(.other("accept_always")))
    }

    func testConsentOffersSeparateDeclineAndCancelActions() throws {
        let request = try XCTUnwrap(CodexElicitation(params: form(["codex_request_type": "approval_request"])))
        XCTAssertEqual(request.additional.map(\.id), ["accept", "decline", "cancel"])
        for id in ["decline", "cancel"] {
            let reply = try XCTUnwrap(request.result(.other(id)))
            XCTAssertEqual(reply["action"] as? String, id)
            XCTAssertTrue(reply["content"] is NSNull)
            XCTAssertTrue(reply["_meta"] is NSNull)
        }
    }

    func testQuestionsSecretsAndUnrecognizedFormsNeverBecomeApprovalButtons() {
        let meta = ["codex_approval_kind": "mcp_tool_call"]
        XCTAssertNil(CodexElicitation(params: form([:])))
        XCTAssertNil(CodexElicitation(params: form(["codex_approval_kind": "tool_suggestion"])))
        XCTAssertNil(CodexElicitation(params: form(["codex_approval_kind": "browser_auth", "codex_request_type": "approval_request"])))
        XCTAssertNil(CodexElicitation(params: form(["codex_approval_kind": "mcp_tool_call", "persist": "unknown"])))
        XCTAssertNil(CodexElicitation(params: form(["codex_approval_kind": "mcp_tool_call", "codex_requires_user_input": true])))
        for mode in ["url", "openai/form", "openaiForm", "openai/userVerification"] {
            var request = form(meta)
            request["mode"] = mode
            XCTAssertNil(CodexElicitation(params: request))
        }
        for schema: [String: Any] in [
            ["type": "object", "properties": ["password": ["type": "string"]]],
            ["type": "object", "properties": ["choice": ["type": "string", "enum": ["allow", "deny"]]]],
            ["type": "object", "properties": [:], "required": ["missing"]]
        ] {
            var request = form(meta)
            request["requestedSchema"] = schema
            XCTAssertNil(CodexElicitation(params: request))
        }
    }
}
