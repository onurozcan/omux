import XCTest
import OmuxCore
@testable import omux

final class SharedMCPTests: XCTestCase {
    private let key = SettingsSigningKey.ephemeral()

    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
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
        let library = SharedMCP(directory: url, key: key)
        var server = SharedMCPServer(name: "tasks", target: "node", arguments: ["a file.js", "--local"],
                                     agents: [.claude, .gemini], projects: [group.id])
        try library.save(server)
        let reloaded = SharedMCP(directory: url, key: key)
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
        XCTAssertTrue(SharedMCP(directory: url, key: key).granted(to: .gemini, in: group).isEmpty)
        try reloaded.remove(server.id)
        XCTAssertTrue(SharedMCP(directory: url, key: key).servers.isEmpty)
    }

    @MainActor
    func testNativeLaunchPayloadsAndClaudeRevocation() throws {
        let dir = try folder(), id = UUID()
        let group = TabGroup(name: "App")
        let library = SharedMCP(directory: dir, key: key)
        let server = SharedMCPServer(name: "files", target: "/usr/bin/example", arguments: ["a b", "--read-only"],
                                     agents: [.claude, .codex, .gemini], projects: [group.id])
        try library.save(server)
        let flag = try XCTUnwrap(library.claudeArgument(tab: id, group: group))
        XCTAssertTrue(flag.hasPrefix("--mcp-config "))
        XCTAssertFalse(flag.contains("example"))
        let url = dir.appendingPathComponent("MCP-\(getpid())-\(id.uuidString).json")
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
        let library = SharedMCP(directory: dir, key: key)
        try library.save(server)
        server.id = UUID()
        XCTAssertThrowsError(try library.save(server))
        try Data("invalid".utf8).write(to: file)
        let broken = SharedMCP(directory: dir, key: key)
        XCTAssertNotNil(broken.issue)
        XCTAssertThrowsError(try broken.save(server))
        XCTAssertEqual(try Data(contentsOf: file), Data("invalid".utf8))
    }

    @MainActor
    func testUnsignedLegacyServersNeedIndividualReview() throws {
        let legacy = try folder(), dir = legacy.appendingPathComponent("MCP")
        let source = legacy.appendingPathComponent("SharedMCP.json")
        let server = SharedMCPServer(name: "docs", target: "docs", agents: [.claude], allProjects: true)
        let bytes = try JSONEncoder().encode([server])
        try bytes.write(to: source)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: source.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: legacy.path)
        let catalog = SharedMCP(directory: dir, legacyDirectory: legacy, key: key)
        let group = TabGroup(name: "Studio")
        XCTAssertTrue(catalog.granted(to: .claude, in: group).isEmpty)
        XCTAssertThrowsError(try catalog.save(server))
        try catalog.recoverDisabled()
        XCTAssertEqual(try Data(contentsOf: source), bytes)
        let saved = SharedMCP(directory: dir, legacyDirectory: legacy, key: key)
        var draft = try XCTUnwrap(saved.servers.first)
        XCTAssertFalse(draft.enabled)
        XCTAssertEqual(draft.needsReview, true)
        draft.enabled = true
        XCTAssertFalse(draft.allows(.claude, group: group))
        draft.needsReview = nil
        try saved.save(draft)
        XCTAssertEqual(saved.granted(to: .claude, in: group), [server])
    }

    @MainActor
    func testChangedCatalogCannotGrantAccessAndRecoveryKeepsOriginal() throws {
        let dir = try folder(), group = TabGroup(name: "App")
        let file = dir.appendingPathComponent("SharedMCP.json")
        let server = SharedMCPServer(name: "docs", target: "docs", agents: [.claude], allProjects: true)
        try SharedMCP(directory: dir, key: key).save(server)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var changed = server
        changed.target = "another-tool"
        object["payload"] = try JSONEncoder().encode([changed]).base64EncodedString()
        let changedBytes = try JSONSerialization.data(withJSONObject: object)
        try changedBytes.write(to: file)
        let invalid = SharedMCP(directory: dir, key: key)
        XCTAssertTrue(invalid.granted(to: .claude, in: group).isEmpty)
        XCTAssertNotNil(invalid.issue)
        XCTAssertThrowsError(try invalid.save(server))
        try invalid.recoverDisabled()
        XCTAssertTrue(SharedMCP(directory: dir, key: key).granted(to: .claude, in: group).isEmpty)
        let backup = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasPrefix("SharedMCP.json.unverified-") })
        XCTAssertEqual(try Data(contentsOf: backup), changedBytes)
    }

    @MainActor
    func testInsecureLegacyCatalogCannotBeImported() throws {
        let legacy = try folder(), dir = legacy.appendingPathComponent("MCP")
        let source = legacy.appendingPathComponent("SharedMCP.json")
        let server = SharedMCPServer(name: "docs", target: "docs", agents: [.claude], allProjects: true)
        let original = try JSONEncoder().encode([server])
        try original.write(to: source)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: source.path)
        let catalog = SharedMCP(directory: dir, legacyDirectory: legacy, key: key)
        XCTAssertEqual(catalog.drafts, [])
        XCTAssertTrue(catalog.servers.isEmpty)
        try catalog.recoverDisabled()
        XCTAssertEqual(try Data(contentsOf: source), original)
        XCTAssertNil(SharedMCP(directory: dir, legacyDirectory: legacy, key: key).issue)
    }

    @MainActor
    func testAuthenticatedFileChecksKeyLocationPermissionsAndLinks() throws {
        let folder = try folder(), url = folder.appendingPathComponent("private/access.json")
        let file = AuthenticatedSettingsFile(url, key: key)
        let contents = Data("settings".utf8)
        XCTAssertNil(try file.read())
        try file.write(contents)
        XCTAssertEqual(try file.read(), contents)
        XCTAssertThrowsError(try AuthenticatedSettingsFile(url, key: .ephemeral()).read())
        let copy = url.deletingLastPathComponent().appendingPathComponent("copy.json")
        let other = AuthenticatedSettingsFile(copy, key: key)
        let fm = FileManager.default
        try fm.copyItem(at: url, to: copy)
        XCTAssertThrowsError(try other.read())
        try fm.removeItem(at: copy)
        try fm.createSymbolicLink(at: copy, withDestinationURL: url)
        XCTAssertThrowsError(try other.read())
        XCTAssertThrowsError(try other.write(contents))
        try fm.removeItem(at: copy)
        try fm.linkItem(at: url, to: copy)
        XCTAssertThrowsError(try file.read())
        XCTAssertThrowsError(try file.write(contents))
        try fm.removeItem(at: copy)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        XCTAssertThrowsError(try file.read())
        XCTAssertThrowsError(try file.write(contents))
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.deletingLastPathComponent().path)
        XCTAssertThrowsError(try file.read())
        XCTAssertThrowsError(try file.write(contents))
    }

    func testRawInterpolationRejectedAndClaudeRequiresExportedToken() throws {
        var server = SharedMCPServer(name: "files", target: "files", agents: [.claude], allProjects: true)
        let placeholder = "$" + "{TEST_TOKEN}"
        server.arguments = [placeholder]
        XCTAssertNotNil(server.problem)
        server.arguments = []
        server.target = placeholder
        XCTAssertNotNil(server.problem)
        server.transport = .http
        server.target = "https://example.org/" + placeholder
        XCTAssertNotNil(server.problem)
        server.target = "https://example.org/mcp"
        server.tokenVariable = "OMUX_TOKEN"
        XCTAssertNotNil(server.problem)
        server.tokenVariable = "TEST_TOKEN"
        XCTAssertNil(server.problem)
        let guarded = SharedMCPServer.guardClaudeTokens("echo ready", servers: [server])
        XCTAssertFalse(guarded.contains("sample-secret"))
        for value in [nil, "", "sample-secret", "invalid\nvalue"] as [String?] {
            let child = Process()
            child.executableURL = URL(fileURLWithPath: "/bin/sh")
            child.arguments = ["-c", guarded]
            child.environment = value.map { ["TEST_TOKEN": $0] } ?? [:]
            let result = ChildProcess.run(child, timeout: 3)
            XCTAssertEqual(result.status == 0, value == "sample-secret")
            XCTAssertEqual(String(decoding: result.out, as: UTF8.self).contains("ready"), value == "sample-secret")
        }
    }

    @MainActor
    func testLaunchCleanupLeavesLiveOwnerAlone() throws {
        let dir = try folder()
        let files = FileManager.default
        let dead = dir.appendingPathComponent("MCP-2147483647-\(UUID().uuidString).json")
        let live = dir.appendingPathComponent("MCP-\(getpid())-\(UUID().uuidString).json")
        for file in [dead, live] {
            try PrivateSettingsFile(url: file).write { Data("{}".utf8) }
        }
        _ = SharedMCP(directory: dir, key: key)
        XCTAssertFalse(files.fileExists(atPath: dead.path))
        XCTAssertTrue(files.fileExists(atPath: live.path))
    }
}
