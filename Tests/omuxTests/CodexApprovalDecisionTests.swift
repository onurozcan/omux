import XCTest
@testable import omux

final class CodexApprovalDecisionTests: XCTestCase {
    private func approval(_ fields: [String: Any], file: Bool = false) throws -> CodexApproval {
        var params = fields
        params["threadId"] = "thread"
        params["turnId"] = "turn"
        let method = file ? "item/fileChange/requestApproval" : "item/commandExecution/requestApproval"
        return try XCTUnwrap(CodexApproval(message: ["method": method, "id": 1, "params": params]))
    }

    func testEachOfferedRuleRoundTripsExactlyAndInOrder() throws {
        let prefix = ["git", "log", "--format=%aN %s"]
        let rules: [[String: Any]] = [
            ["acceptWithExecpolicyAmendment": ["execpolicy_amendment": prefix]],
            ["applyNetworkPolicyAmendment": ["network_policy_amendment": ["host": "example.org", "action": "allow"]]],
            ["applyNetworkPolicyAmendment": ["network_policy_amendment": ["host": "example.org", "action": "deny"]]]
        ]
        let request = try approval(["availableDecisions": rules])
        XCTAssertNil(request.result(.allow))
        XCTAssertNil(request.result(.deny))
        XCTAssertNil(request.result(.other("acceptForSession")))
        XCTAssertFalse(request.needsTerminalOptions)
        let options = request.additional
        XCTAssertEqual(Set(options.map(\.id)).count, rules.count)
        XCTAssertEqual(options.map(\.title), ["Always allow commands starting with git log \"--format=%aN %s\"",
                                              "Always allow connections to example.org", "Always block connections to example.org"])
        for (option, rule) in zip(options, rules) {
            let response = try XCTUnwrap(request.result(.other(option.id)))
            XCTAssertEqual(response as NSDictionary, ["decision": rule] as NSDictionary)
        }
    }

    /// One whole script for a login shell is not the start of anything.
    func testARuleForAWholeScriptSaysSo() throws {
        let request = try approval(["availableDecisions": [["acceptWithExecpolicyAmendment": ["execpolicy_amendment": ["/bin/zsh", "-lc", "npm test"]]]]])
        XCTAssertEqual(request.additional.map(\.title), ["Always allow \"npm test\""])
    }

    func testCancelIsIndependentOfDeclineAndCannotGrant() throws {
        let request = try approval(["availableDecisions": ["cancel", "acceptForSession", "cancel"]])
        XCTAssertEqual(request.additional.map(\.id), ["cancel", "acceptForSession"])
        XCTAssertEqual(request.result(.other("cancel"))?["decision"] as? String, "cancel")
        XCTAssertNil(request.result(.deny))
        XCTAssertNil(request.result(.allow))
        XCTAssertNil(request.result(.other("accept")))
        XCTAssertNil(request.result(.other("rule-0")))
        XCTAssertFalse(request.needsTerminalOptions)
    }

    func testExplicitListTakesPrecedenceOverProposalsAndDefaultChoices() throws {
        let proposals: [String: Any] = [
            "proposedExecpolicyAmendment": ["git", "status"],
            "proposedNetworkPolicyAmendments": [["host": "example.org", "action": "allow"]]
        ]
        let fallback = try approval(proposals)
        XCTAssertEqual(fallback.additional.count, 2)
        XCTAssertEqual(fallback.decision(.allow), "accept")
        XCTAssertNil(fallback.decision(.other("acceptForSession")))
        for list: Any in [[], ["decline"], "invalid"] as [Any] {
            var params = proposals
            params["availableDecisions"] = list
            let request = try approval(params)
            XCTAssertTrue(request.additional.isEmpty)
            XCTAssertNil(request.result(.allow))
            for option in fallback.additional {
                XCTAssertNil(request.result(.other(option.id)))
            }
        }
    }

    func testUnknownOrMalformedOptionsStayInTheTerminal() throws {
        let options: [Any] = [
            "decline", "unknown",
            ["acceptWithExecpolicyAmendment": ["execpolicy_amendment": []]],
            ["acceptWithExecpolicyAmendment": ["execpolicy_amendment": ["git"], "other": "unsupported"]],
            ["applyNetworkPolicyAmendment": ["network_policy_amendment": ["host": "example.org", "action": "unknown"]]]
        ]
        let request = try approval(["availableDecisions": options])
        XCTAssertTrue(request.needsTerminalOptions)
        XCTAssertEqual(request.decision(.deny), "decline")
        XCTAssertTrue(request.additional.isEmpty)
        XCTAssertNil(request.result(.other("unknown")))
    }

    func testFileRequestsHaveSessionAndCancelButNoCommandRules() throws {
        let file = try approval([:], file: true)
        XCTAssertEqual(file.additional.map(\.id), ["acceptForSession", "cancel"])
        XCTAssertFalse(file.needsTerminalOptions)
        let rules = [["acceptWithExecpolicyAmendment": ["execpolicy_amendment": ["git"]]]]
        let restricted = try approval(["availableDecisions": rules], file: true)
        XCTAssertTrue(restricted.needsTerminalOptions)
        XCTAssertTrue(restricted.additional.isEmpty)
        XCTAssertNil(restricted.result(.allow))
    }
}
