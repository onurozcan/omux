import WebKit
import XCTest
import OmuxCLIProtocol
@testable import omux

final class SessionToolTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("tools-" + UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("project/sub"), withIntermediateDirectories: true)
        try Data("<title>Hi</title>".utf8).write(to: root.appendingPathComponent("project/index.html"))
        try Data("text".utf8).write(to: root.appendingPathComponent("project/sub/a.txt"))
        try Data("secret".utf8).write(to: root.appendingPathComponent("outside.html"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("project/link.html"), withDestinationURL: root.appendingPathComponent("outside.html"))
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func page(_ text: String) throws -> String {
        let project = root.appendingPathComponent("project").path
        return try SessionToolRules.page(text, folder: project, within: [project]).absoluteString
    }

    func testAgentsOpenOnlyLocalPagesAndTheProjectsFiles() throws {
        XCTAssertEqual(try page("localhost:3000/login?a=1"), "http://localhost:3000/login?a=1")
        XCTAssertEqual(try page("http://127.0.0.1:8080"), "http://127.0.0.1:8080")
        XCTAssertEqual(try page("https://[::1]:8443/"), "https://[::1]:8443/")
        XCTAssertEqual(try page("http://shop.localhost:3000/"), "http://shop.localhost:3000/")
        XCTAssertEqual(try page("LOCALHOST"), "http://LOCALHOST")
        XCTAssertTrue(try page("index.html").hasSuffix("/project/index.html"))
        XCTAssertTrue(try page("file://" + root.appendingPathComponent("project/index.html").path).hasSuffix("/project/index.html"))
        for refused in ["https://example.com", "example.com", "http://localhost.example.com", "http://localhost@example.com", "http://user@localhost",
                        "http://127.0.0.1.example.com", "javascript://localhost/%0aalert(1)", "data:text/html,hi", "javascript:alert(1)", "ftp://localhost/",
                        "http://192.168.1.1", "about:blank", "../outside.html", "link.html", "sub/a.txt", "missing.html",
                        "file:///etc/hosts", root.appendingPathComponent("outside.html").path, "file://" + root.appendingPathComponent("outside.html").path] {
            XCTAssertThrowsError(try page(refused), refused)
        }
    }

    func testAPageOfTheWebIsNeverReadable() {
        let roots = [root.appendingPathComponent("project").path]
        XCTAssertTrue(SessionToolRules.readable(URL(string: "http://localhost:3000/a"), within: roots))
        XCTAssertTrue(SessionToolRules.readable(root.appendingPathComponent("project/index.html"), within: roots))
        XCTAssertFalse(SessionToolRules.readable(root.appendingPathComponent("outside.html"), within: roots))
        XCTAssertFalse(SessionToolRules.readable(URL(string: "https://mail.example.com/"), within: roots))
        XCTAssertFalse(SessionToolRules.readable(URL(string: "about:blank"), within: roots))
        XCTAssertFalse(SessionToolRules.readable(nil, within: roots))
    }

    func testFilesStayInsideTheProject() throws {
        let project = root.appendingPathComponent("project").path
        XCTAssertEqual(try SessionToolRules.file("a.txt", folder: project + "/sub", within: [project]).path, project + "/sub/a.txt")
        for refused in ["../outside.html", "link.html", "sub", "nothing", "/etc/hosts", "~/.zshrc"] {
            XCTAssertThrowsError(try SessionToolRules.file(refused, folder: project, within: [project]), refused)
        }
        XCTAssertThrowsError(try SessionToolRules.file(project + "/sub/a.txt", folder: project, within: []))
    }

    func testAnAnswerFromBeforeTheMessageIsNotTheEnd() {
        let now = Date()
        XCTAssertFalse(SessionToolRules.settled("idle", sent: now.addingTimeInterval(-1), worked: false, now: now))
        XCTAssertFalse(SessionToolRules.settled("done", sent: now.addingTimeInterval(-1), worked: false, now: now))
        XCTAssertTrue(SessionToolRules.settled("done", sent: now.addingTimeInterval(-1), worked: true, now: now))
        XCTAssertTrue(SessionToolRules.settled("idle", sent: now.addingTimeInterval(-20), worked: false, now: now))
        XCTAssertFalse(SessionToolRules.settled("working", sent: nil, worked: true, now: now))
        XCTAssertTrue(SessionToolRules.settled("blocked", sent: now, worked: false, now: now))
        XCTAssertTrue(SessionToolRules.settled("stopped", sent: now, worked: false, now: now))
    }

    func testMessagesSayWhichSessionTheyAreFrom() {
        XCTAssertEqual(SessionToolRules.signed("Do it", from: "Fix\u{1B} login"), "From the session “Fix login” in this project:\n\nDo it")
        XCTAssertEqual(SessionToolRules.plain("a\u{1B}[31m\r\nb\u{202E}\n"), "a[31m\nb")
    }

    func testToolsCheckTheirArgumentsAndSayWhatTheyDo() throws {
        XCTAssertEqual(SessionTool.allCases.filter { !$0.runsFreely }, [.start, .message])
        for tool in SessionTool.allCases {
            let schema = tool.schema
            XCTAssertEqual(schema["name"] as? String, tool.rawValue)
            let hints = try XCTUnwrap(schema["annotations"] as? [String: Bool])
            // What runs without a question must not claim to be risky, and the other way round.
            XCTAssertEqual(hints["readOnlyHint"] == true || hints["destructiveHint"] == false, tool.runsFreely, tool.rawValue)
            XCTAssertThrowsError(try tool.validate(["surprise": "x"]))
        }
        XCTAssertNoThrow(try SessionTool.notify.validate(["text": String(repeating: "a", count: 4096)]))
        XCTAssertThrowsError(try SessionTool.notify.validate(["text": String(repeating: "a", count: 4097)]))
        XCTAssertThrowsError(try SessionTool.start.validate(["provider": "shell", "name": "a", "prompt": "b"]))
        XCTAssertThrowsError(try SessionTool.wait.validate(["session": "a", "timeout": 46]))
        XCTAssertThrowsError(try SessionTool.openPage.validate([:]))
    }

    @MainActor
    func testOnlyHarmlessToolsAreAllowedAhead() throws {
        let catalog = SharedMCP(directory: root.appendingPathComponent("mcp"), key: .ephemeral())
        let group = TabGroup(name: "Studio")
        let env = ["OMUX_TOKEN": "t", "OMUX_SOCKET": "s", "OMUX_TAB_ID": "i"]
        let tools = SharedMCPServer(name: "tools", target: "/omux", arguments: SharedMCPServer.toolArguments, sessionEnvironment: env)
        let command = try XCTUnwrap(try catalog.claudeArgument(tab: UUID(), group: group, servers: [tools]))
        XCTAssertTrue(command.contains(" --allowedTools="))
        XCTAssertTrue(command.contains("mcp__omux-tools__open_page"))
        XCTAssertFalse(command.contains("start_session"))
        XCTAssertFalse(command.contains("message_session"))
        // A server of the user's own that is started the same way gets nothing allowed.
        let lookalike = SharedMCPServer(name: "tools", target: "/omux", arguments: SharedMCPServer.toolArguments, agents: [.claude], allProjects: true)
        XCTAssertFalse(try XCTUnwrap(try catalog.claudeArgument(tab: UUID(), group: group, servers: [lookalike])).contains("--allowedTools"))
    }

    func testToolsAreOffForProjectsUntilSwitchedOn() throws {
        var group = TabGroup(name: "Studio")
        XCTAssertFalse(group.agentTools)
        group.agentTools = true
        XCTAssertTrue(try JSONDecoder().decode(TabGroup.self, from: JSONEncoder().encode(group)).agentTools)
        XCTAssertFalse(try JSONDecoder().decode(TabGroup.self, from: Data(#"{"name":"Old"}"#.utf8)).agentTools)
    }

    @MainActor
    func testAPageIsReadWithItsScriptErrors() async throws {
        let project = root.appendingPathComponent("project")
        try Data("""
        <title>Shop</title><h1>Cart</h1><p hidden>Not seen</p><img src="gone.png">
        <script>console.error('low stock', new Error('three left')); nowhere();</script>
        """.utf8).write(to: project.appendingPathComponent("shop.html"))
        let browser = BrowserSession(tabID: UUID())
        defer { browser.close() }
        browser.collectErrors()
        browser.load(file: project.appendingPathComponent("shop.html"), within: project)
        try await browser.settle()
        let page = await browser.contents(limit: 3)
        XCTAssertEqual(page["title"] as? String, "Shop")
        XCTAssertEqual(page["text"] as? String, "Car")
        XCTAssertEqual(page["truncated"] as? Bool, true)
        let errors = try XCTUnwrap(page["errors"] as? [String]).joined(separator: "\n")
        XCTAssertTrue(errors.contains("low stock three left"), errors)
        XCTAssertTrue(errors.contains("A script on this page failed"), errors)
        XCTAssertTrue(errors.contains("gone.png"), errors)
        let picture = await browser.picture()
        let image = try XCTUnwrap(picture.flatMap(NSBitmapImageRep.init(data:)))
        XCTAssertGreaterThan(image.pixelsWide, 600)
    }

    func testAPromptIsPlainWordsAndNeverACommand() {
        for text in [" ", "\n/permissions", "!command", "\u{001b}text", "hey\u{0000}", "a\rb", "text\u{7f}", "a\tb"] {
            XCTAssertFalse(SessionToolRules.validPrompt(text))
        }
        XCTAssertTrue(SessionToolRules.validPrompt("Read these files.\nSummarize them."))
    }

    func testAnAmbiguousNameIsRefused() throws {
        let one = TabItem(name: "API"), two = TabItem(name: "api"), three = TabItem(name: "Site")
        XCTAssertThrowsError(try SessionToolRules.resolve("api", in: [one, two, three], name: \.name))
        XCTAssertEqual(try SessionToolRules.resolve("SITE", in: [one, two, three], name: \.name).id, three.id)
        XCTAssertEqual(try SessionToolRules.resolve(two.id.uuidString, in: [one, two, three], name: \.name).id, two.id)
        XCTAssertThrowsError(try SessionToolRules.resolve(UUID().uuidString, in: [one], name: \.name))
        XCTAssertThrowsError(try SessionToolRules.resolve(nil, in: [one], name: \.name))
    }

    @MainActor func testPromptFilterUsesScalarsAndPreservesMultilingualText() {
        for prefix in ["/", "!", "#", ">"] {
            for suffix in ["\u{301}", "\u{fe0f}", "\u{20e3}"] {
                XCTAssertFalse(SessionToolRules.validPrompt(" \n" + prefix + suffix + "text"))
            }
        }
        for separator in ["\u{2028}", "\u{2029}", "\r", "\u{85}"] {
            XCTAssertFalse(SessionToolRules.validPrompt("first" + separator + "second"))
        }
        XCTAssertTrue(SessionToolRules.validPrompt("Re\u{301}sume\u{301}\nİstanbul · 東京"))
    }

    @MainActor func testReadNotesKeepsProjectBoundaryAndSizeBound() throws {
        let group = TabGroup(name: "Studio", directory: root.appendingPathComponent("project").path), path = ProjectNotes.place(for: group).url
        XCTAssertEqual(try SessionToolbox.notes(group)["exists"] as? Bool, false)
        let elsewhere = root.appendingPathComponent("other.md")
        try "private".write(to: elsewhere, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: path, withDestinationURL: elsewhere)
        XCTAssertThrowsError(try SessionToolbox.notes(group))
        try FileManager.default.removeItem(at: path)
        try FileManager.default.linkItem(at: elsewhere, to: path)
        XCTAssertThrowsError(try SessionToolbox.notes(group))
        try FileManager.default.removeItem(at: path)
        try String(repeating: "x", count: 99000).write(to: path, atomically: true, encoding: .utf8)
        let value = try SessionToolbox.notes(group)
        XCTAssertEqual(value["truncated"] as? Bool, true)
        XCTAssertEqual((value["text"] as? String)?.count, 65536)
    }

    @MainActor func testOnlyPublishedConversationMessagesAreShared() {
        let blocks: [ChatBlock] = [.init(id: 0, kind: .user, text: "Prompt"),
                                   .init(id: 1, kind: .thinking, text: "private"),
                                   .init(id: 2, kind: .tools, text: "tool data"),
                                   .init(id: 3, kind: .note, text: "internal"),
                                   .init(id: 4, kind: .assistant, text: "Reply")]
        XCTAssertEqual(SessionToolbox.messages(blocks, limit: 30).compactMap { $0["text"] as? String }, ["Prompt", "Reply"])
        XCTAssertEqual(SessionToolbox.messages(blocks, limit: 1).compactMap { $0["role"] as? String }, ["assistant"])
    }

    #if DEBUG
    /// The real command line tool against the real socket: who may ask, and a slow answer.
    @MainActor
    func testTheToolServerReachesTheAppForItsOwnSessionOnly() async throws {
        let cli = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("omux-cli")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: cli.path), "Build omux-cli alongside the app")
        let peer = try XCTUnwrap(ToolPeer(executable: cli)), allowed = UUID()
        let lines = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#,
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"screenshot_page","arguments":{}}}"#,
            #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"list_projects","arguments":{}}}"#
        ].joined(separator: "\n") + "\n"
        for (id, accepted) in [(allowed, true), (UUID(), false)] {
            let server = CommandServer(testPeer: peer) { parent, tab in parent == getpid() && tab == allowed }
            var handled = 0
            server.toolHandler = { request, tab, reply in
                handled += 1
                XCTAssertEqual(request.target, "screenshot_page")
                XCTAssertEqual(tab, allowed)
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(300))
                    var response = CLIResponse(ok: true)
                    response.result = #"{"image":"aGk=","url":"http://localhost/"}"#
                    reply.send(response)
                }
            }
            server.start()
            defer { server.stop() }
            let env = ["OMUX_SOCKET": try XCTUnwrap(server.socketPath), "OMUX_TAB_ID": id.uuidString, "OMUX_TOKEN": server.token(for: id.uuidString)]
            let data = try await Task.detached {
                let tool = Process(), input = Pipe(), output = Pipe()
                tool.executableURL = cli
                tool.arguments = SharedMCPServer.toolArguments
                tool.environment = env
                tool.standardInput = input
                tool.standardOutput = output
                try tool.run()
                try input.fileHandleForWriting.write(contentsOf: Data(lines.utf8))
                try input.fileHandleForWriting.close()
                let data = try XCTUnwrap(output.fileHandleForReading.readToEnd())
                tool.waitUntilExit()
                return data
            }.value
            typealias JSON = [String: Any]
            var replies: [Int: JSON] = [:]
            for line in data.split(separator: 10) {
                let reply = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(line)) as? JSON)
                replies[try XCTUnwrap(reply["id"] as? Int)] = reply
            }
            XCTAssertEqual(((replies[1]?["result"] as? JSON)?["serverInfo"] as? JSON)?["name"] as? String, "omux")
            XCTAssertEqual(((replies[2]?["result"] as? JSON)?["tools"] as? [JSON])?.count, SessionTool.allCases.count)
            let result = try XCTUnwrap(replies[3]?["result"] as? JSON), content = try XCTUnwrap(result["content"] as? [JSON])
            XCTAssertEqual(handled, accepted ? 1 : 0)
            XCTAssertEqual(result["isError"] as? Bool ?? false, !accepted)
            XCTAssertEqual(content.first?["type"] as? String, accepted ? "image" : "text")
            XCTAssertNotNil(replies[4]?["error"])
        }
    }
    #endif
}
