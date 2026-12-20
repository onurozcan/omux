import XCTest
import OmuxCore
@testable import omux

final class SharedMCPTests: XCTestCase {
    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    @MainActor
    func testOnlyGrantedLocalProjectsReceiveTools() throws {
        let url = try folder()
        let group = TabGroup(name: "App", directory: "/project")
        let other = TabGroup(name: "App", directory: "/project")
        var remote = group
        remote.host = "example.invalid"
        let library = SharedMCP(directory: url)
        var server = SharedMCPServer(name: "tasks", target: "node", arguments: ["a file.js", "--local"],
                                     agents: [.claude, .gemini], projects: [group.id])
        try library.save(server)
        let reloaded = SharedMCP(directory: url)
        XCTAssertEqual(reloaded.granted(to: .claude, in: group), [server])
        XCTAssertEqual(reloaded.granted(to: .gemini, in: group), [server])
        XCTAssertTrue(reloaded.granted(to: .codex, in: group).isEmpty)
        XCTAssertTrue(reloaded.granted(to: .claude, in: other).isEmpty)
        XCTAssertTrue(reloaded.granted(to: .claude, in: remote).isEmpty)
        XCTAssertTrue(reloaded.granted(to: .shell, in: group).isEmpty)
        server.allProjects = true
        try reloaded.save(server)
        XCTAssertEqual(reloaded.granted(to: .gemini, in: other), [server])
        XCTAssertTrue(reloaded.granted(to: .gemini, in: remote).isEmpty)
        server.enabled = false
        try reloaded.save(server)
        XCTAssertTrue(SharedMCP(directory: url).granted(to: .gemini, in: group).isEmpty)
        try reloaded.remove(server.id)
        XCTAssertTrue(SharedMCP(directory: url).servers.isEmpty)
    }

    @MainActor
    func testNativeLaunchPayloadsAndClaudeRevocation() throws {
        let dir = try folder(), id = UUID()
        let group = TabGroup(name: "App")
        let library = SharedMCP(directory: dir)
        let server = SharedMCPServer(name: "files", target: "/usr/bin/example", arguments: ["a b", "--read-only"],
                                     agents: [.claude, .codex, .gemini], projects: [group.id])
        try library.save(server)
        let flag = try XCTUnwrap(library.claudeArgument(tab: id, group: group))
        XCTAssertTrue(flag.hasPrefix("--mcp-config "))
        XCTAssertFalse(flag.contains("example"))
        let url = dir.appendingPathComponent("MCP-\(id.uuidString).json")
        let obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: [String: [String: Any]]])
        XCTAssertEqual(obj["mcpServers"]?["omux-files"]?["args"] as? [String], server.arguments)
        let config = SharedMCPServer.codexConfig([server], effort: "high")
        XCTAssertEqual(config["model_reasoning_effort"] as? String, "high")
        let command = try XCTUnwrap(config["mcp_servers.omux-files"] as? [String: Any])
        XCTAssertEqual(command["args"] as? [String], server.arguments)
        let gemini = try server.gemini(environment: [:])
        XCTAssertEqual(gemini["args"] as? [String], server.arguments)
        XCTAssertEqual(gemini["name"] as? String, "omux-files")
        XCTAssertNotNil(gemini["env"])
        try library.remove(server.id)
        XCTAssertNil(try library.claudeArgument(tab: id, group: group))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    @MainActor
    func testHTTPSecretsStayOutOfStorageAndChat() throws {
        let server = SharedMCPServer(name: "tracker", transport: .http, target: "https://example.org/mcp",
                                     tokenVariable: "TRACKER_TOKEN", agents: [.codex, .gemini], allProjects: true)
        let secret = "example-token-1234"
        XCTAssertNil(server.problem)
        let gemini = try server.gemini(environment: ["TRACKER_TOKEN": secret])
        XCTAssertEqual((gemini["headers"] as? [[String: String]])?.first?["value"], "Bearer " + secret)
        XCTAssertThrowsError(try server.gemini(environment: [:]))
        XCTAssertEqual(server.codex["bearer_token_env_var"] as? String, "TRACKER_TOKEN")
        XCTAssertEqual((server.claude["headers"] as? [String: String])?["Authorization"], "Bearer $" + "{TRACKER_TOKEN}")
        let info = HarnessCatalog.withShared(.init(title: "MCP", summary: "", rows: [], command: "/mcp"), servers: [server])
        XCTAssertEqual(info.rows.map(\.name), ["omux-tracker"])
        XCTAssertEqual(info.rows.first?.actions, [])
        let text = String(decoding: try JSONEncoder().encode(info), as: UTF8.self)
        XCTAssertFalse(text.contains("TRACKER_TOKEN"))
        XCTAssertFalse(text.contains("example.org"))
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(server), as: UTF8.self).contains(secret))
    }

    @MainActor
    func testInvalidGrantAndBrokenFileAreRejected() throws {
        var server = SharedMCPServer(name: "example", transport: .http, target: "https://example.org", agents: [.claude])
        XCTAssertNotNil(server.problem)
        server.allProjects = true
        for url in ["http://example.org", "https://key@example.org", "https://example.org?token=key", "file:///tmp/file"] {
            server.target = url
            XCTAssertNotNil(server.problem)
        }
        server.target = "http://127.0.0.1:7000/mcp"
        XCTAssertNil(server.problem)
        let dir = try folder(), file = dir.appendingPathComponent("SharedMCP.json")
        let library = SharedMCP(directory: dir)
        try library.save(server)
        server.id = UUID()
        XCTAssertThrowsError(try library.save(server))
        try Data("invalid".utf8).write(to: file)
        let broken = SharedMCP(directory: dir)
        XCTAssertNotNil(broken.issue)
        XCTAssertThrowsError(try broken.save(server))
        XCTAssertEqual(try Data(contentsOf: file), Data("invalid".utf8))
    }
}
