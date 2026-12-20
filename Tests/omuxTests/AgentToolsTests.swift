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

    func testMCPInventoryRetainsOnlyPreviouslyOfferedManagementActions() {
        let row = AgentConfig.Row(name: "db", detail: "stdio", note: "user", actions: ["remove"], arg: "user")
        let local = AgentConfig.Overview(title: "Servers", summary: "", rows: [row], command: "/mcp", form: "mcp")
        let result = HarnessCatalog.servers([
            ["name": "db", "runtimeStatus": "connected", "tools": ["query": [:]]],
            ["name": "provided", "runtimeStatus": "failed", "actions": ["remove"], "httpUrl": "hidden"]
        ], local: local)
        XCTAssertEqual(result.rows[0].state, "on")
        XCTAssertEqual(result.rows[0].actions, ["remove"])
        XCTAssertEqual(result.rows[1].state, "off")
        XCTAssertTrue(result.rows[1].actions.isEmpty)
        XCTAssertFalse(result.rows[1].detail.contains("hidden"))
    }

    @MainActor
    func testCodexMCPRespectsTheScopeOfTheInstalledCLI() throws {
        let root = try fixture(), home = root.appendingPathComponent(".codex"), project = root.appendingPathComponent("project")
        try write("[mcp_servers.db]\ncommand = \"db\"", home.appendingPathComponent("config.toml"))
        try write("[mcp_servers.db]\nurl = \"https://example.invalid/?token=private\"", project.appendingPathComponent(".codex/config.toml"))
        let info = try XCTUnwrap(AgentConfig.codexOverview(for: "mcp", project: project.path, codexHome: home.path))
        XCTAssertEqual(info.rows.map(\.note), ["project"])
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
