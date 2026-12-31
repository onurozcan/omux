import XCTest
import OmuxCore
@testable import omux

final class AgentToolsTests: XCTestCase {
    private func fixture() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func write(_ text: String, _ path: URL) throws {
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: path, atomically: true, encoding: .utf8)
    }

    func testSlashCommandsAndSkillsRespectProviderSyntax() {
        XCTAssertEqual(AgentSection.command("/plugin "), .plugins)
        XCTAssertEqual(AgentSection.command("/MCP"), .mcp)
        XCTAssertNil(AgentSection.command("please /skills"))
        XCTAssertNil(AgentSection.command("/skills run"))
        XCTAssertNil(AgentSection.command("/permissions allow"))
        XCTAssertNil(AgentSection.command("/plugins\nkeep my text"))
        XCTAssertEqual(HarnessCatalog.skillToken("tools:check", provider: .claude), "/tools:check")
        XCTAssertEqual(HarnessCatalog.skillToken("review", provider: .codex), "$review")
        XCTAssertNil(HarnessCatalog.skillToken("first\nsecond", provider: .claude))
        XCTAssertNil(HarnessCatalog.skillToken("first\n", provider: .claude))
        XCTAssertNil(HarnessCatalog.skillToken("review", provider: .shell))
    }

    func testCodexLiveInventoryHonorsSkillFlagsAndInstallation() throws {
        let roots: [[String: Any]] = [
            ["cwd": "/two", "skills": [["name": "unrelated"]]],
            ["cwd": "/one", "skills": [["name": "tests", "enabled": false], ["name": "lint", "enabled": true]]]
        ]
        let inventory = try XCTUnwrap(HarnessCatalog.skills(["data": roots], project: "/one"))
        XCTAssertNil(HarnessCatalog.skills(["data": [roots[0]]], project: "/one"))
        XCTAssertEqual(inventory.rows.map(\.name), ["tests", "lint"])
        XCTAssertEqual(inventory.rows.map(\.state), ["off", "on"])
        let plugins: [[String: Any]] = [["name": "team", "plugins": [
            ["name": "lint", "installed": true, "enabled": true], ["name": "other", "installed": false]
        ]]]
        let rows = try XCTUnwrap(HarnessCatalog.plugins(["marketplaces": plugins])).rows
        XCTAssertEqual(rows.map(\.name), ["lint"])
        XCTAssertEqual(rows[0].detail, "team")
        XCTAssertTrue(rows[0].actions.isEmpty)
        XCTAssertNil(HarnessCatalog.plugins([:]))
    }

    /// Each of Codex's servers says how it is, and offers what helps there. What it reports can't
    /// add a button that changes the settings.
    func testCodexServersSayHowTheyAreAndOfferWhatHelps() throws {
        let row = AgentConfig.Row(name: "db", detail: "stdio", note: "user", actions: ["remove"], arg: "user")
        let local = AgentConfig.Overview(title: "Servers", summary: "", rows: [row], command: "/mcp", form: "mcp")
        let result = HarnessCatalog.servers([
            ["name": "db", "runtimeStatus": "connected", "authStatus": "unsupported", "tools": ["query": [:]]],
            ["name": "provided", "runtimeStatus": "failed", "toolsError": "connect ECONNREFUSED 127.0.0.1:9", "actions": ["remove"], "httpUrl": "hidden"],
            ["name": "mail", "runtimeStatus": "authenticationRequired", "authStatus": "notLoggedIn"],
            ["name": "crm", "runtimeStatus": "connected", "authStatus": "oAuth", "tools": ["a": [:], "b": [:]]],
            ["name": "later", "runtimeStatus": "starting", "authStatus": "unknown"],
            ["name": "open", "runtimeStatus": "connected", "authStatus": "notLoggedIn", "tools": ["find": [:]]],
        ], local: local)
        XCTAssertEqual(result.rows.map(\.name), ["mail", "provided", "db", "crm", "later", "open"], "what needs the user comes first")
        XCTAssertEqual(result.rows.map(\.state), ["ask", "bad", "on", "on", "", "on"])
        XCTAssertEqual(result.rows.map(\.status), ["Needs sign-in", "Not connected: nothing answers there", "Connected · 1 tool", "Connected · 2 tools", "", "Connected · 1 tool"])
        XCTAssertEqual(result.rows.map(\.actions), [["login"], ["retry"], ["disable", "remove"], ["logout"], [], ["login"]])
        XCTAssertEqual(result.summary, "3 connected · 1 needs sign-in · 1 not connected")
        XCTAssertEqual(HarnessCatalog.servers([["name": "db", "runtimeStatus": "disabled"]], local: local).rows[0].actions, ["enable", "remove"])
        let unreachable = "MCP startup failed: handshaking with MCP server failed: Send message error Transport [x] error: Client error: error sending request for url (http://127.0.0.1:9/mcp), when send initialize request"
        XCTAssertEqual(AgentConfig.failure(unreachable).words, "Not connected: nothing answers there")
        XCTAssertEqual(AgentConfig.failure("MCP startup failed: handshaking with MCP server failed: connection closed: initialize response").reason, "it stopped right away")
        XCTAssertEqual(AgentConfig.failure("MCP startup failed: handshaking with MCP server failed: unexpected content type").reason, "unexpected content type")
        XCTAssertFalse(result.rows.contains { $0.detail.contains("hidden") })
    }

    func testOnlyWhatHelpsNowStandsInTheRow() {
        func first(_ state: String, _ actions: String...) -> String? { ToolVerb.first(of: .init(name: "a", detail: "", note: "", state: state, actions: actions)) }
        XCTAssertEqual(first("ask", "login", "remove"), "login")
        XCTAssertEqual(first("", "login", "remove"), "login", "a stopped session's server nobody signed in to")
        XCTAssertEqual(first("off", "enable", "remove"), "enable")
        XCTAssertNil(first("on", "login"), "it works without")
        XCTAssertNil(first("", "logout", "remove"))
        XCTAssertNil(first("off", "remove"))
    }

    /// It stood there without a word or a button.
    func testAServerSharedWhileCodexRunsJoinsAfterARestart() throws {
        func shared(_ name: String) -> SharedMCPServer { .init(name: name, transport: .http, target: "https://example.org/mcp", agents: [.codex], allProjects: true) }
        let local = HarnessCatalog.withShared(.init(title: "MCP", summary: "", rows: [], command: "/mcp"), servers: [shared("late"), shared("crm")])
        let running = HarnessCatalog.servers([["name": "omux-crm", "runtimeStatus": "authenticationRequired", "authStatus": "notLoggedIn"]], local: local)
        XCTAssertEqual(running.rows.map(\.name), ["omux-late", "omux-crm"])
        XCTAssertEqual(running.rows.map(\.status), ["Joins after a restart", "Needs sign-in"])
        XCTAssertEqual(running.rows.map(\.actions), [["restart"], ["login"]])
        XCTAssertEqual(HarnessCatalog.resting(local).rows.map(\.status), ["Joins when the session starts", "Joins when the session starts"])
    }

    /// Without a session every one was green, and "Sign in" stood at those that were signed in.
    func testAStoppedCodexSessionSaysWhoIsSignedIn() throws {
        let root = try fixture(), home = root.appendingPathComponent(".codex")
        try write("""
        [mcp_servers.calendar]
        url = "https://calendar.example/mcp"
        [mcp_servers.crm]
        url = "https://crm.example/mcp"
        [mcp_servers.desk]
        command = "desk"
        [mcp_servers.resting]
        url = "https://resting.example/mcp"
        enabled = false
        """, home.appendingPathComponent("config.toml"))
        let local = try XCTUnwrap(AgentConfig.codexOverview(for: "mcp", project: root.appendingPathComponent("project").path, codexHome: home.path))
        XCTAssertEqual(local.rows.map(\.state), ["", "", "", "off"], "nobody has asked them")
        // Codex 0.180.
        let said = """
        WARNING: proceeding, even though we could not update PATH
        [
          {"name": "calendar", "enabled": true, "transport": {"type": "streamable_http"}, "auth_status": "not_logged_in"},
          {"name": "crm", "enabled": true, "transport": {"type": "streamable_http"}, "auth_status": "o_auth"},
          {"name": "desk", "enabled": true, "transport": {"type": "stdio"}, "auth_status": "unsupported"},
          {"name": "resting", "enabled": false, "transport": {"type": "streamable_http"}, "auth_status": "unsupported"}
        ]
        """
        let resting = HarnessCatalog.resting(local, try XCTUnwrap(AgentConfig.codexServers(in: said)))
        XCTAssertEqual(resting.rows.map(\.status), ["Not signed in", "Signed in", "", "Off"])
        XCTAssertEqual(resting.rows.map(\.actions), [["login", "remove"], ["logout", "remove"], ["remove"], ["remove"]])
        XCTAssertEqual(resting.rows.map(\.state), ["", "", "", "off"])
        XCTAssertNil(AgentConfig.codexServers(in: "error: unexpected argument '--json' found"))
    }

    /// Codex doesn't run a hook that is new or was changed until it is trusted.
    func testCodexHooksSayWhetherTheyRun() throws {
        func hook(_ command: String, _ trust: String, enabled: Bool = true) -> [String: Any] {
            ["eventName": "preToolUse", "matcher": "Bash", "handlerType": "command", "command": command, "source": "user", "enabled": enabled, "trustStatus": trust]
        }
        let info = try XCTUnwrap(HarnessCatalog.hooks(["data": [["cwd": "/p", "hooks": [
            hook("check.sh --token abc", "trusted"), hook("new.sh", "untrusted"), hook("old.sh", "modified"), hook("off.sh", "trusted", enabled: false)
        ]]]]))
        XCTAssertEqual(info.rows.map(\.state), ["on", "ask", "ask", "off"])
        XCTAssertEqual(info.rows[0].name, "PreToolUse · Bash")
        XCTAssertEqual(info.rows[0].note, "All projects")
        XCTAssertEqual(info.rows[0].detail, "check.sh --token •••")
        XCTAssertEqual(info.rows[1].status, "Doesn’t run until you trust it")
        XCTAssertEqual(info.summary, "4 hooks on 1 event · 2 not trusted yet")
        XCTAssertNil(HarnessCatalog.hooks([:]))
    }

    @MainActor
    func testCodexMCPRespectsTheScopeOfTheInstalledCLI() throws {
        let root = try fixture(), home = root.appendingPathComponent(".codex"), project = root.appendingPathComponent("project")
        try write("[mcp_servers.db]\ncommand = \"db\"", home.appendingPathComponent("config.toml"))
        try write("[mcp_servers.db]\nurl = \"https://example.invalid/?token=private\"", project.appendingPathComponent(".codex/config.toml"))
        let info = try XCTUnwrap(AgentConfig.codexOverview(for: "mcp", project: project.path, codexHome: home.path))
        XCTAssertEqual(info.rows.map(\.note), ["This project"])
        XCTAssertEqual(info.rows.map(\.detail), ["https://example.invalid/"])
        XCTAssertTrue(info.rows[0].actions.isEmpty)
        XCTAssertFalse(info.rows[0].detail.contains("private"))
        func canAdd(_ transport: String, _ scope: String) -> Bool {
            TranscriptPanel.offers(info, action: "mcp-add", message: ["fields": ["transport": transport, "scope": scope]])
        }
        XCTAssertTrue(canAdd("http", "user"))
        XCTAssertTrue(canAdd("stdio", "user"))
        XCTAssertFalse(canAdd("sse", "user"))
        XCTAssertFalse(canAdd("http", "project"))
    }

    func testOfflineCodexInventoryUsesProjectScopeAndEnabledPlugins() throws {
        let root = try fixture(), home = root.appendingPathComponent(".codex"), project = root.appendingPathComponent("project")
        try write("""
        [plugins."docs@team"]
        enabled = true
        [plugins."hidden@team"]
        enabled = true
        [mcp_servers.db]
        command = "db"
        [mcp_servers.db.env]
        NAME = "local"
        """, home.appendingPathComponent("config.toml"))
        try write("[plugins.\"hidden@team\"]\nenabled = false", project.appendingPathComponent(".codex/config.toml"))
        for name in ["docs", "hidden"] {
            try write("# Sample", home.appendingPathComponent("plugins/cache/team/\(name)/1.0/skills/index/SKILL.md"))
        }
        try write("# Local", project.appendingPathComponent(".agents/skills/test/SKILL.md"))
        try write("""
        name = "reviewer"
        description = "Review code"
        """, project.appendingPathComponent(".codex/agents/review.toml"))
        func rows(_ command: String) -> [AgentConfig.Row] {
            AgentConfig.codexOverview(for: command, project: project.path, codexHome: home.path)?.rows ?? []
        }
        XCTAssertEqual(rows("skills").map(\.name), ["test", "docs:index"])
        XCTAssertEqual(rows("plugins").map(\.state), ["on", "off"])
        XCTAssertEqual(rows("mcp").map(\.name), ["db"])
        XCTAssertEqual(rows("agents").map(\.name), ["reviewer"])
    }

    func testClaudeDisabledPluginsAreExcludedFromCommandSuggestions() throws {
        let root = try fixture(), dir = root.appendingPathComponent("project")
        let registry = root.appendingPathComponent(".claude/plugins/installed_plugins.json")
        try write("{\"plugins\":{\"docs@team\":[{\"scope\":\"user\",\"installPath\":\"\(root.path)/docs\"}]}}", registry)
        try write("# Local", root.appendingPathComponent("docs/skills/index/SKILL.md"))
        try write("{\"enabledPlugins\":{\"docs@team\":true}}", root.appendingPathComponent(".claude/settings.json"))
        XCTAssertEqual(CommandIndex.pluginCommands(project: dir.path, registry: registry.path).map(\.name), ["docs:index"])
        try write("{\"enabledPlugins\":{\"docs@team\":false}}", dir.appendingPathComponent(".claude/settings.local.json"))
        XCTAssertTrue(CommandIndex.pluginCommands(project: dir.path, registry: registry.path).isEmpty)
    }
}
