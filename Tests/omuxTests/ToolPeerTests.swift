import XCTest
import OmuxCLIProtocol
@testable import omux

final class ToolPeerTests: XCTestCase {
    private var cli: URL {
        Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("omux-cli")
    }

    @MainActor
    func testClaudeOverridesSessionVariablesForOrdinaryServersOnly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let catalog = SharedMCP(directory: dir, key: .ephemeral())
        let id = UUID(), group = TabGroup(name: "Studio")
        let ordinary = SharedMCPServer(name: "example", target: "example", agents: [.claude], allProjects: true)
        let env = ["OMUX_TOKEN": "fixture-secret", "OMUX_SOCKET": "fixture-socket", "OMUX_TAB_ID": "fixture-id"]
        let bundled = SharedMCPServer(name: "tools", target: "/omux", arguments: SharedMCPServer.toolArguments, sessionEnvironment: env)
        _ = try catalog.claudeArgument(tab: id, group: group, servers: [ordinary, bundled])
        let data = try Data(contentsOf: dir.appendingPathComponent("MCP-\(getpid())-\(id.uuidString).json"))
        let config = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: [String: [String: Any]]])
        let servers = try XCTUnwrap(config["mcpServers"])
        let own = try XCTUnwrap(servers[bundled.identifier])
        XCTAssertNil(own["env"])
        XCTAssertEqual(servers[ordinary.identifier]?["env"] as? [String: String], env.mapValues { _ in "" })
        for value in env.values { XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(value)) }
    }

    func testOnlyTheMatchingAgentOrShellCanLaunchTheTools() {
        typealias Info = ToolPeer.ProcessInfo
        let tree: [pid_t: Info] = [
            101: Info(parent: 100, name: "codex"), 102: Info(parent: 100, name: "node"),
            103: Info(parent: 102, name: "codex"), 104: Info(parent: 103, name: "node"),
            105: Info(parent: 103, name: "helper"), 106: Info(parent: 102, name: "node"),
            107: Info(parent: 106, name: "node")
        ]
        let inspect = { (id: pid_t) in tree[id] }
        XCTAssertTrue(CLIScope.agentParent(101, provider: .codex, launcher: 100, process: inspect))
        XCTAssertTrue(CLIScope.agentParent(103, provider: .codex, launcher: 100, process: inspect))
        XCTAssertFalse(CLIScope.agentParent(104, provider: .codex, launcher: 100, process: inspect))
        XCTAssertFalse(CLIScope.agentParent(105, provider: .codex, launcher: 100, process: inspect))
        XCTAssertFalse(CLIScope.agentParent(103, provider: .codex, launcher: 199, process: inspect))
        XCTAssertTrue(CLIScope.agentParent(102, provider: .gemini, launcher: 102, process: inspect))
        XCTAssertTrue(CLIScope.agentParent(106, provider: .gemini, launcher: 102, process: inspect))
        XCTAssertFalse(CLIScope.agentParent(107, provider: .gemini, launcher: 102, process: inspect))
        XCTAssertTrue(CLIScope.agentParent(100, provider: .claude, launcher: 100))
        XCTAssertFalse(CLIScope.agentParent(101, provider: .claude, launcher: 100))
        XCTAssertFalse(CLIScope.agentParent(100, provider: .claude, launcher: nil))
        XCTAssertTrue(CLIScope.agentParent(100, provider: .shell, launcher: 100))
        XCTAssertFalse(CLIScope.agentParent(100, provider: .shell, launcher: 101))
    }

    private func invoke(_ line: String, environment: [String: String] = [:]) async throws -> [[String: Any]] {
        let binary = cli
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: binary.path), "Build omux-cli alongside the app")
        return try await Task.detached {
            let tool = Process(), input = Pipe(), output = Pipe()
            tool.executableURL = binary
            tool.arguments = SharedMCPServer.toolArguments
            tool.environment = environment
            tool.standardInput = input
            tool.standardOutput = output
            try tool.run()
            try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
            try input.fileHandleForWriting.close()
            let data = try XCTUnwrap(output.fileHandleForReading.readToEnd())
            tool.waitUntilExit()
            XCTAssertEqual(tool.terminationStatus, 0)
            return try data.split(separator: 10).map { try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0)) as? [String: Any]) }
        }.value
    }

    func testOversizedFrameAndBooleanIDsPreserveNextRequest() async throws {
        let requests = [
            String(repeating: " ", count: 256 * 1024) + #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#,
            #"{"jsonrpc":"2.0","id":true,"method":"ping"}"#,
            #"{"jsonrpc":"2.0","id":"next","method":"ping"}"#
        ]
        let replies = try await invoke(requests.joined(separator: "\n"))
        XCTAssertEqual(replies.count, 3)
        guard replies.count == 3 else { return }
        XCTAssertEqual((replies[0]["error"] as? [String: Any])?["code"] as? Int, -32700)
        XCTAssertEqual((replies[1]["error"] as? [String: Any])?["code"] as? Int, -32600)
        XCTAssertTrue(replies[1]["id"] is NSNull)
        XCTAssertEqual(replies[2]["id"] as? String, "next")
        XCTAssertNotNil(replies[2]["result"])
    }

    func testCredentialsExcludedFromSavedAndLaunchConfigurations() throws {
        let secret = "only-in-the-child-environment"
        let env = ["OMUX_TOKEN": secret]
        let server = SharedMCPServer(name: "tools", target: "/omux", arguments: SharedMCPServer.toolArguments, sessionEnvironment: env)
        for data in [try JSONEncoder().encode(server), try JSONSerialization.data(withJSONObject: server.codex),
                     try JSONSerialization.data(withJSONObject: server.claude)] {
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(secret))
        }
        XCTAssertNil(try JSONDecoder().decode(SharedMCPServer.self, from: JSONEncoder().encode(server)).sessionEnvironment)
        XCTAssertEqual(server.codex["env_vars"] as? [String], ["OMUX_TOKEN"])
        XCTAssertEqual((try server.gemini(environment: [:])["env"] as? [[String:String]])?.first?["value"], secret)
        let http = SharedMCPServer(name: "external", transport: .http, target: "https://example.invalid/mcp",
                                   tokenVariable: "OMUX_TOKEN", agents: [.codex], allProjects: true)
        XCTAssertNotNil(http.problem)
    }

    func testDiscoveryAndCallsWithoutASession() async throws {
        let requests = """
        {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}
        {"jsonrpc":"2.0","method":"notifications/initialized"}
        {"jsonrpc":"2.0","id":2,"method":"server/discover"}
        {"jsonrpc":"2.0","id":3,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28"}}}
        {"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"list_sessions"}}
        {"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"list_projects"}}
        {"jsonrpc":"2.0","id":6,"method":"ping"}
        """
        let replies = try await invoke(requests)
        typealias JSON = [String: Any]
        XCTAssertEqual(replies.compactMap { $0["id"] as? Int }, Array(1...6))
        guard replies.count == 6 else { return }
        XCTAssertEqual((replies[0]["result"] as? JSON)?["protocolVersion"] as? String, "2025-11-25")
        for reply in replies[1...2] {
            let result = try XCTUnwrap(reply["result"] as? JSON)
            XCTAssertEqual(result["cacheScope"] as? String, "private")
            XCTAssertNotNil(result["ttlMs"] as? Int)
        }
        let tools = try XCTUnwrap((replies[2]["result"] as? JSON)?["tools"] as? [JSON])
        XCTAssertEqual(tools.compactMap { $0["name"] as? String }, SessionTool.allCases.map(\.rawValue))
        XCTAssertEqual((replies[3]["result"] as? JSON)?["isError"] as? Bool, true)
        XCTAssertEqual((replies[4]["error"] as? JSON)?["code"] as? Int, -32602)
    }
}
