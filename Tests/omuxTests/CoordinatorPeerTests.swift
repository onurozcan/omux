import XCTest
import OmuxCLIProtocol
@testable import omux

final class CoordinatorPeerTests: XCTestCase {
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
        let bundled = SharedMCPServer(name: "coordinator", target: "/omux", arguments: ["mcp"], sessionEnvironment: env)
        _ = try catalog.claudeArgument(tab: id, group: group, servers: [ordinary, bundled])
        let data = try Data(contentsOf: dir.appendingPathComponent("MCP-\(getpid())-\(id.uuidString).json"))
        let config = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: [String: [String: Any]]])
        let servers = try XCTUnwrap(config["mcpServers"])
        let coordinator = try XCTUnwrap(servers[bundled.identifier])
        XCTAssertNil(coordinator["env"])
        XCTAssertEqual(servers[ordinary.identifier]?["env"] as? [String: String], env.mapValues { _ in "" })
        for value in env.values { XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(value)) }
    }

    @MainActor
    func testHQNeverInheritsSharedProjectServers() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let catalog = SharedMCP(directory: dir, key: .ephemeral())
        let hq = Headquarters(agent: .claude)
        let all = SharedMCPServer(name: "shared", target: "example", agents: [.claude], allProjects: true)
        try catalog.save(all)
        XCTAssertTrue(catalog.projectServers(for: .claude, group: hq.group, headquarters: hq).isEmpty)
        let ordinary = TabGroup(name: "HQ", directory: "/project")
        XCTAssertEqual(catalog.projectServers(for: .claude, group: ordinary, headquarters: hq), [all])
    }

    func testOnlyTheMatchingAgentOrShellCanLaunchTheCoordinator() {
        typealias Info = CoordinatorPeer.ProcessInfo
        let tree: [pid_t: Info] = [
            101: Info(parent: 100, name: "codex"), 102: Info(parent: 100, name: "node"),
            103: Info(parent: 102, name: "codex"), 104: Info(parent: 103, name: "node"),
            105: Info(parent: 103, name: "helper"), 106: Info(parent: 102, name: "node"),
            107: Info(parent: 106, name: "node")
        ]
        let inspect = { (id: pid_t) in tree[id] }
        XCTAssertTrue(CLIScope.coordinatorParent(101, provider: .codex, launcher: 100, process: inspect))
        XCTAssertTrue(CLIScope.coordinatorParent(103, provider: .codex, launcher: 100, process: inspect))
        XCTAssertFalse(CLIScope.coordinatorParent(104, provider: .codex, launcher: 100, process: inspect))
        XCTAssertFalse(CLIScope.coordinatorParent(105, provider: .codex, launcher: 100, process: inspect))
        XCTAssertFalse(CLIScope.coordinatorParent(103, provider: .codex, launcher: 199, process: inspect))
        XCTAssertTrue(CLIScope.coordinatorParent(102, provider: .gemini, launcher: 102, process: inspect))
        XCTAssertTrue(CLIScope.coordinatorParent(106, provider: .gemini, launcher: 102, process: inspect))
        XCTAssertFalse(CLIScope.coordinatorParent(107, provider: .gemini, launcher: 102, process: inspect))
        XCTAssertTrue(CLIScope.coordinatorParent(100, provider: .claude, launcher: 100))
        XCTAssertFalse(CLIScope.coordinatorParent(101, provider: .claude, launcher: 100))
        XCTAssertFalse(CLIScope.coordinatorParent(100, provider: .claude, launcher: nil))
        XCTAssertTrue(CLIScope.coordinatorParent(100, provider: .shell, launcher: 100))
        XCTAssertFalse(CLIScope.coordinatorParent(100, provider: .shell, launcher: 101))
    }

    private func invoke(_ line: String, environment: [String: String] = [:]) async throws -> [[String: Any]] {
        let binary = cli
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: binary.path), "Build omux-cli alongside the app")
        return try await Task.detached {
            let tool = Process(), input = Pipe(), output = Pipe()
            tool.executableURL = binary
            tool.arguments = ["mcp"]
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

    #if DEBUG
    @MainActor
    func testBundledMCPToolNeedsBothVerifiedImageAndSessionParent() async throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: cli.path), "Build omux-cli alongside the app")
        let peer = try XCTUnwrap(CoordinatorPeer(executable: cli))
        let other = try XCTUnwrap(CoordinatorPeer(executable: URL(fileURLWithPath: "/usr/bin/true")))
        let allowed = UUID()
        let call = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_projects"}}"#
        for (expected, id, accepted) in [(peer, allowed, true), (peer, UUID(), false), (other, allowed, false)] {
            let server = CommandServer(testPeer: expected) { parent, tab in parent == getpid() && tab == allowed }
            var handled = false
            server.handler = { request in
                handled = true
                XCTAssertEqual(request.command, "coordinate")
                var response = CLIResponse(ok: true)
                response.result = #"{"projects":[]}"#
                return response
            }
            server.start()
            defer { server.stop() }
            let env = ["OMUX_SOCKET": try XCTUnwrap(server.socketPath), "OMUX_TAB_ID": id.uuidString,
                       "OMUX_TOKEN": server.token(for: id.uuidString)]
            let replies = try await invoke(call, environment: env)
            let result = try XCTUnwrap(replies.first?["result"] as? [String: Any])
            XCTAssertEqual(handled, accepted)
            XCTAssertEqual(result["isError"] as? Bool ?? false, !accepted)
        }
    }
    #endif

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
}
