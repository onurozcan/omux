import XCTest
@testable import omux
@testable import OmuxCore

final class SessionProviderTests: XCTestCase {
    func testLegacyWorkspacePreservesClaudeIdentityAndCommand() throws {
        let id = UUID()
        let data = Data("""
        {"command":"claude --model opus","tabs":[{"claudeSessionID":"\(id)","name":"Existing"}]}
        """.utf8)
        let group = try JSONDecoder().decode(TabGroup.self, from: data)
        XCTAssertEqual(group.provider, .claude)
        XCTAssertEqual(group.tabs[0].claudeSessionID, id)
        XCTAssertEqual(group.tabs[0].resolvedProvider(in: group), .claude)
        XCTAssertEqual(group.command, "claude --model opus")
    }

    func testValuesFromANewerVersionDoNotDropTheWorkspace() throws {
        let data = Data("""
        {"groups":[{"name":"Work","command":"codex","provider":"future","tabs":[{"name":"A","provider":"future","color":"future","command":"claude"}]}]}
        """.utf8)
        let group = try XCTUnwrap(JSONDecoder().decode(Workspace.self, from: data).groups.first)
        XCTAssertEqual(group.provider, .codex)
        XCTAssertNil(group.tabs[0].provider)
        XCTAssertEqual(group.tabs[0].resolvedProvider(in: group), .claude)
        XCTAssertEqual(group.tabs[0].color, TabColor.none)
    }

    func testShellOverrideDoesNotInheritProjectAgent() {
        let group = TabGroup(name: "Project")
        let tab = TabItem(name: "Shell", command: "")
        XCTAssertEqual(tab.resolvedProvider(in: group), .shell)
    }

    func testCodexIdentitySurvivesRoundTrip() throws {
        var group = TabGroup(name: "Project")
        group.provider = .codex
        group.command = "codex"
        var tab = TabItem(name: "Codex")
        tab.codexThreadID = "thread-assigned-by-server"
        group.tabs = [tab]
        let restored = try JSONDecoder().decode(TabGroup.self, from: JSONEncoder().encode(group))
        XCTAssertEqual(restored.tabs[0].resolvedProvider(in: restored), .codex)
        XCTAssertEqual(restored.tabs[0].codexThreadID, tab.codexThreadID)
    }

    func testSkipPermissionsIsForClaudeAndYieldsToTheCommandsOwnMode() throws {
        var group = TabGroup(name: "P")
        var tab = TabItem(name: "S")
        XCTAssertFalse(tab.skipsPermissions(in: group))
        group.skipPermissions = true
        XCTAssertTrue(tab.skipsPermissions(in: group))
        tab.command = "claude --permission-mode plan"
        XCTAssertFalse(tab.skipsPermissions(in: group))
        tab.command = "codex"
        XCTAssertFalse(tab.skipsPermissions(in: group))
        let saved = try JSONDecoder().decode(TabGroup.self, from: JSONEncoder().encode(group))
        XCTAssertTrue(saved.skipPermissions)
        XCTAssertFalse(try JSONDecoder().decode(TabGroup.self, from: Data(#"{"name":"Old"}"#.utf8)).skipPermissions)
    }

    func testASessionsModelAndEffortComeBeforeItsProjects() {
        var group = TabGroup(name: "P")
        func flags(_ model: String?, _ effort: String?, command: String = "claude") -> String {
            var tab = TabItem(name: "S")
            tab.model = model; tab.effort = effort
            return Store.claudeFlags(for: command, tab: tab, group: group)
        }
        XCTAssertEqual(flags(nil, nil), "")
        group.model = " opus "; group.effort = "high"
        XCTAssertEqual(flags(nil, nil), " --model 'opus' --effort high", "the project's")
        XCTAssertEqual(flags("sonnet", "low"), " --model 'sonnet' --effort low", "its own")
        for none in ["", "default"] { XCTAssertEqual(flags(none, none), "", "a session can go back to the agent's default") }
        XCTAssertEqual(flags("sonnet", "auto"), " --model 'sonnet'")

        XCTAssertEqual(flags("sonnet", "low", command: "claude --model haiku"), " --effort low", "the command names its own model")
        XCTAssertEqual(flags("sonnet", "low", command: "claude --effort max"), " --model 'sonnet'")
        group.skipPermissions = true
        XCTAssertEqual(flags("sonnet", nil), " --model 'sonnet' --effort high --dangerously-skip-permissions")
    }

    func testANewTerminalStartsWithoutWhatTheLastOneReported() {
        let child = TabRuntime.StatusChild(id: "a", state: .working, kind: nil, message: nil, title: nil)
        var runtime = TabRuntime(provider: .shell, agentConnected: true, agentConnectedAt: Date(), tuiReady: true, title: "old", cwd: "/old",
                                 needsAttention: true, exited: true, statusState: .blocked, statusDetail: "asks", statusKind: "question", statusChildren: [child])
        runtime.started(.claude, in: "~/code/app")
        XCTAssertEqual(runtime, TabRuntime(provider: .claude, cwd: "~/code/app", needsAttention: true),
                       "the folder as it was given: on another machine \"~\" isn't this Mac's home folder")
    }

    func testCustomCommandsRemainCustom() {
        for command in ["env codex", "codex exec task", "npm run dev", "/path/to/wrapper"] {
            XCTAssertEqual(SessionProvider.infer(command: command), .custom)
        }
    }

    func testClaudeStartsANewPinnedConversationInsteadOfContinuingAnotherTab() {
        let id = UUID()
        XCTAssertEqual(SessionProvider.claudeCommand("claude --model opus", sessionID: id, conversationExists: false),
                       "claude --session-id \(id.uuidString.lowercased()) --model opus")
        XCTAssertEqual(SessionProvider.claudeCommand("claude", sessionID: id, conversationExists: true),
                       "claude --resume \(id.uuidString.lowercased())")
    }

    func testExplicitClaudeSessionFlagsArePreserved() {
        for raw in ["claude --resume abc", "claude --resume=abc", "claude --session-id=abc", "claude --continue"] {
            XCTAssertEqual(SessionProvider.claudeCommand(raw, sessionID: UUID(), conversationExists: false), raw)
        }
    }

    func testAgentsDoNotStartOnTheirOwnInTheHomeFolder() {
        let home = "/Users/me"
        for provider in [SessionProvider.claude, .codex] {
            XCTAssertFalse(provider.startsAutomatically(in: "/Users/me", home: home))
            XCTAssertFalse(provider.startsAutomatically(in: "/Users/me/", home: home))
            XCTAssertFalse(provider.startsAutomatically(in: "/Users/me/app/..", home: home))
            XCTAssertTrue(provider.startsAutomatically(in: "/Users/me/app", home: home))
        }
    }

    func testTildeMeansTheHomeFolder() {
        XCTAssertFalse(SessionProvider.claude.startsAutomatically(in: "~"))
        XCTAssertTrue(SessionProvider.claude.startsAutomatically(in: "~/app"))
    }

    func testShellsAndCustomCommandsStillStartInTheHomeFolder() {
        XCTAssertTrue(SessionProvider.shell.startsAutomatically(in: "/Users/me", home: "/Users/me"))
        XCTAssertTrue(SessionProvider.custom.startsAutomatically(in: "/Users/me", home: "/Users/me"))
    }

    /// With no saved conversation, ▶ can pick up the folder's latest one instead of starting fresh.
    func testContinueLatestWhenNothingIsSaved() {
        let id = UUID()
        XCTAssertEqual(SessionProvider.claudeCommand("claude", sessionID: id, conversationExists: false, continueLatest: true), "claude --continue")
        XCTAssertEqual(SessionProvider.claudeCommand("claude --model opus", sessionID: id, conversationExists: false, continueLatest: true), "claude --continue --model opus")
        // A saved conversation is resumed exactly, whatever the setting says.
        XCTAssertEqual(SessionProvider.claudeCommand("claude", sessionID: id, conversationExists: true, continueLatest: true),
                       "claude --resume \(id.uuidString.lowercased())")
        // Flags the user wrote win.
        XCTAssertEqual(SessionProvider.claudeCommand("claude -c", sessionID: id, conversationExists: false, continueLatest: true), "claude -c")
    }

    func testBypassPermissionsIsAddedToClaudeOnly() {
        XCTAssertEqual(SessionProvider.withBypassPermissions("claude --session-id abc"), "claude --session-id abc --permission-mode bypassPermissions")
        XCTAssertEqual(SessionProvider.withBypassPermissions("claude"), "claude --permission-mode bypassPermissions")
        XCTAssertEqual(SessionProvider.withBypassPermissions("codex"), "codex")
        XCTAssertEqual(SessionProvider.withBypassPermissions("claudette --x"), "claudette --x")
    }

    func testBypassPermissionsKeepsACommandsOwnMode() {
        XCTAssertEqual(SessionProvider.withBypassPermissions("claude --permission-mode plan"), "claude --permission-mode plan")
        XCTAssertEqual(SessionProvider.withBypassPermissions("claude --permission-mode=plan"), "claude --permission-mode=plan")
        XCTAssertEqual(SessionProvider.withBypassPermissions("claude --dangerously-skip-permissions"), "claude --dangerously-skip-permissions")
        for (command, mode) in [("claude", nil), ("claude --permission-mode plan", "plan"), ("claude --permission-mode=auto -c", "auto"), ("claude --dangerously-skip-permissions", "bypassPermissions"),
                                ("claude --permission-mode", ""), ("codex --permission-mode plan", nil)] as [(String, String?)] {
            XCTAssertEqual(SessionProvider.permissionMode(in: command), mode, command)
        }
    }

    /// What Claude Code's settings say about asking; the project's own count for more than the user's.
    func testHowClaudeAsksIsReadFromItsSettings() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), own = folder.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (file, mode) in [("settings.json", "plan"), ("settings.local.json", "acceptEdits")] {
            try JSONSerialization.data(withJSONObject: ["permissions": ["defaultMode": mode]]).write(to: own.appendingPathComponent(file))
            XCTAssertEqual(AgentConfig.defaultMode(project: folder.path), mode)
        }
    }

    func testProjectInitialsForRail() {
        XCTAssertEqual(ProjectIcons.initials("omux"), "OM")
        XCTAssertEqual(ProjectIcons.initials("acme-web"), "AW")
        XCTAssertEqual(ProjectIcons.initials("My New Project"), "MN")
        XCTAssertEqual(ProjectIcons.initials("  "), "·")
    }

    func testIconsAPageDeclaresComeLargestFirst() {
        let html = """
        <link rel="stylesheet" href="/a.css"><link rel="icon" href="/favicon.ico">
        <link rel='icon' type="image/png" sizes="96x96" href="img/icon-96.png">
        <LINK REL="apple-touch-icon" HREF="https://cdn.example.com/touch.png">
        <link rel="mask-icon" href="/mask.svg"><link rel="icon" href="data:image/png;base64,AAAA">
        """
        let urls = ProjectIcons.declared(in: html, base: URL(string: "https://example.com/docs/")!).map(\.absoluteString)
        XCTAssertEqual(urls, ["https://cdn.example.com/touch.png", "https://example.com/docs/img/icon-96.png", "https://example.com/favicon.ico"])
    }

    func testProjectIconSurvivesTheWorkspaceRoundTrip() throws {
        var group = TabGroup(name: "Project")
        group.icon = "abc.png"
        let back = try JSONDecoder().decode(TabGroup.self, from: JSONEncoder().encode(group))
        XCTAssertEqual(back.icon, "abc.png")
        XCTAssertNil(try JSONDecoder().decode(TabGroup.self, from: Data(#"{"name":"Old"}"#.utf8)).icon)
    }
}
