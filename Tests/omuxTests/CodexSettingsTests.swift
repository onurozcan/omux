import XCTest
@testable import omux
@testable import OmuxCore

final class CodexSettingsTests: XCTestCase {
    private func settings(_ sandbox: String, _ policy: Any, _ reviewer: String = "user", profile: String? = nil) -> CodexSettings? {
        var raw: [String: Any] = ["model": "m", "approvalPolicy": policy, "approvalsReviewer": reviewer, "sandboxPolicy": ["type": sandbox]]
        if let profile { raw["activePermissionProfile"] = ["id": profile] }
        return CodexSettings(raw)
    }

    func testThePermissionPresets() {
        XCTAssertEqual(settings("readOnly", "on-request")?.permission, .readOnly)
        XCTAssertEqual(settings("workspaceWrite", "on-request", profile: ":workspace")?.permission, .ask)
        XCTAssertEqual(settings("workspaceWrite", "on-request", "auto_review")?.permission, .review)
        XCTAssertEqual(settings("dangerFullAccess", "never")?.permission, .full)
    }

    /// Anything else is never shown as a preset: least of all one that asks more than it does.
    func testOtherCombinationsAreCustom() {
        XCTAssertEqual(settings("workspaceWrite", "never")?.permission, .custom)
        XCTAssertEqual(settings("dangerFullAccess", "on-request")?.permission, .custom)
        XCTAssertEqual(settings("workspaceWrite", ["granular": [:] as [String: Any]])?.permission, .custom)
        XCTAssertEqual(settings("workspaceWrite", "on-request", profile: "my-profile")?.permission, .custom)
        XCTAssertNil(CodexSettings.Permission.custom.update)
        XCTAssertFalse(CodexSettings.Permission.choices.contains(.custom))
    }

    /// thread/resume answers with other names than thread/settings/updated uses.
    func testBothShapesAreRead() {
        let resumed = CodexSettings(["model": "m", "reasoningEffort": "high", "approvalPolicy": "on-request", "approvalsReviewer": "user",
                                     "sandbox": ["type": "readOnly"], "collaborationMode": ["mode": "plan"]])
        let updated = CodexSettings(["model": "m", "effort": "high", "approvalPolicy": "on-request", "approvalsReviewer": "user",
                                     "sandboxPolicy": ["type": "readOnly"], "collaborationMode": ["mode": "plan"]])
        XCTAssertNotNil(resumed)
        XCTAssertEqual(resumed, updated)
        XCTAssertEqual(resumed?.plan, true)
    }

    /// Opt-in: the installed Codex with a temporary CODEX_HOME. No model is reached and no
    /// user conversations are read. OMUX_CODEX_INTEGRATION=1 swift test --filter CodexSettingsTests
    @MainActor
    func testARunningThreadTakesEachChoiceAndAStoppedOneIsFoundAgain() async throws {
        guard ProcessInfo.processInfo.environment["OMUX_CODEX_INTEGRATION"] == "1" else {
            throw XCTSkip("Set OMUX_CODEX_INTEGRATION=1 to test the installed Codex CLI")
        }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try """
        model_provider = "omux_test"
        model = "gpt-6.1-sol"
        [model_providers.omux_test]
        name = "Local test"
        base_url = "http://127.0.0.1:1/v1"
        wire_api = "responses"
        requires_openai_auth = false
        supports_websockets = false
        """.write(to: home.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        let previous = ProcessInfo.processInfo.environment["CODEX_HOME"]
        setenv("CODEX_HOME", home.path, 1)
        let manager = CodexManager()
        defer {
            manager.shutdown()
            if let previous { setenv("CODEX_HOME", previous, 1) } else { unsetenv("CODEX_HOME") }
            try? FileManager.default.removeItem(at: home)
        }
        let tab = UUID()
        let started = try await manager.prepare(tabID: tab, threadID: nil, cwd: home.path, name: "Session", continuing: true)
        XCTAssertNotNil(manager.settings[tab])

        func set(_ change: [String: Any], until done: (CodexSettings) -> Bool) async throws {
            try await manager.update(tab, change)
            for _ in 0..<200 where manager.settings[tab].map(done) != true { try await Task.sleep(for: .milliseconds(25)) }
            XCTAssertEqual(manager.settings[tab].map(done), true, "\(change) gave \(String(describing: manager.settings[tab]))")
        }
        for choice in CodexSettings.Permission.choices.reversed() {
            try await set(try XCTUnwrap(choice.update)) { $0.permission == choice }
        }
        try await set(["effort": "high"]) { $0.effort == "high" }
        try await set(try XCTUnwrap(manager.settings[tab]).planUpdate(true)) { $0.plan && $0.effort == "high" }
        try await set(try XCTUnwrap(manager.settings[tab]).planUpdate(false)) { !$0.plan && $0.permission == .readOnly }

        // Codex lists a conversation once it has a prompt. This one goes to a port nothing answers on.
        _ = try await manager.connection(for: tab).request("turn/start", params: ["threadId": started.threadID, "input": [["type": "text", "text": "hello"]]])
        func prompts() async throws -> Int { try await manager.transcriptPage(threadID: started.threadID, tabID: tab).items.filter { $0["type"] as? String == "userMessage" }.count }
        for _ in 0..<200 { if try await prompts() == 1 { break }; try await Task.sleep(for: .milliseconds(25)) }

        // Stopped: still readable, and the folder's next session goes on from it unless it's taken.
        manager.close(tab)
        XCTAssertNil(manager.settings[tab])
        let kept = try await prompts()
        XCTAssertEqual(kept, 1)
        let other = UUID(), third = UUID()
        let fresh = try await manager.prepare(tabID: other, threadID: nil, cwd: home.path, name: "Session", continuing: true, taken: [started.threadID])
        XCTAssertNotEqual(fresh.threadID, started.threadID)
        let continued = try await manager.prepare(tabID: third, threadID: nil, cwd: home.path, name: "Session", continuing: true, taken: [fresh.threadID])
        XCTAssertEqual(continued.threadID, started.threadID)

        // A session whose saved conversation Codex doesn't have starts all the same, on the folder's.
        manager.close(third)
        let lost = try await manager.prepare(tabID: tab, threadID: "01a285d8-9bad-7e12-8598-93aacabdfef3", cwd: home.path, name: "Session", taken: [fresh.threadID])
        XCTAssertEqual(lost.threadID, started.threadID)
    }
}
