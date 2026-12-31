import XCTest
@testable import OmuxCore
@testable import omux

/// The list of Claude Code's MCP servers: each is there once, says how it really is, and offers
/// what helps.
final class ClaudeServersTests: XCTestCase {
    typealias Health = AgentConfig.Health
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("omux-servers-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func write(_ object: [String: Any], _ path: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: object).write(to: url)
    }

    private func row(_ name: String, in overview: AgentConfig.Overview) throws -> AgentConfig.Row {
        try XCTUnwrap(overview.rows.first { $0.name == name }, name)
    }

    // MARK: What the CLI says

    private let said = """
    Checking MCP server health…

    claude.ai Google Drive: https://drivemcp.googleapis.com/mcp/v1 - ✔ Connected
    plugin:cloudflare:cloudflare: https://mcp.cloudflare.com/mcp (HTTP) - ! Needs authentication
    meta-ads: https://mcp.facebook.com/ads (HTTP) - ✘ Failed to connect — Server rejected the configured Authorization header (HTTP 401). Check that the token is valid
    search: http://127.0.0.1:9/mcp (HTTP) - ✘ Failed to connect — ECONNREFUSED: Unable to connect. Is the computer able to access the url?
    xcode: xcrun mcpbridge - ✔ Connected
    docs: npx docs-mcp - ⏸ Pending approval (run `claude` here and approve when asked)
    old: https://old.example/mcp (HTTP) - ⊘ Disabled for this project (re-enable via /mcp)
    maps:  (HTTP) - - Not configured
    notes: run notes - - Not checked (folder not trusted; run `claude` here)
    """

    func testEveryLineOfTheCLIsListIsRead() {
        let health = AgentConfig.parseMCPHealth(said)
        XCTAssertEqual(health.count, 9)
        XCTAssertEqual(health["claude.ai Google Drive"], Health(.connected, target: "https://drivemcp.googleapis.com/mcp/v1"))
        XCTAssertEqual(health["plugin:cloudflare:cloudflare"], Health(.signIn, target: "https://mcp.cloudflare.com/mcp"))
        XCTAssertEqual(health["meta-ads"]?.state, .refused)
        XCTAssertEqual(health["search"]?.words, "Not connected: nothing answers there")
        XCTAssertEqual(health["xcode"]?.target, "xcrun mcpbridge")
        XCTAssertEqual(health["docs"]?.state, .waits)
        XCTAssertEqual(health["old"]?.state, .off)
        XCTAssertEqual(health["maps"]?.words, "No address set")
        XCTAssertEqual(health["notes"]?.state, .unknown)
    }

    func testTheFirstButtonIsWhatHelps() throws {
        let list = AgentConfig.mcp(project: "/nonexistent/project", health: AgentConfig.parseMCPHealth(said), running: true, home: root.path)
        XCTAssertEqual(try row("plugin:cloudflare:cloudflare", in: list).actions, ["login", "disable"])
        XCTAssertEqual(try row("meta-ads", in: list).actions, ["retry", "disable"])
        XCTAssertTrue(try row("meta-ads", in: list).advice.contains("add it again"))
        XCTAssertEqual(try row("claude.ai Google Drive", in: list).actions, ["reconnect", "logout", "disable"])
        XCTAssertEqual(try row("xcode", in: list).actions, ["reconnect", "disable"], "a command has no sign-in")
        XCTAssertEqual(try row("docs", in: list).actions, ["restart"], "Claude Code asks when it starts")
        XCTAssertEqual(try row("old", in: list).actions, ["enable"])
        XCTAssertEqual(try row("maps", in: list).actions, [])
        XCTAssertEqual(list.rows.prefix(2).map(\.name).sorted(), ["docs", "plugin:cloudflare:cloudflare"], "what waits for the user comes first")
        XCTAssertEqual(list.summary, "2 connected · 1 needs sign-in · 1 waits for your OK · 2 not connected · 2 off")
        // Without a running session nothing can be switched in it.
        let resting = AgentConfig.mcp(project: "/nonexistent/project", health: AgentConfig.parseMCPHealth(said), home: root.path)
        XCTAssertEqual(try row("old", in: resting).actions, [])
        XCTAssertEqual(try row("plugin:cloudflare:cloudflare", in: resting).actions, ["login"])
    }

    // MARK: The settings

    /// Claude Code 2.1.358 writes the "no" into the project's own settings. It was shown as one that doesn't
    /// connect, with a "Try again" that can't help.
    func testAProjectsServerThatWasTurnedDownCanBeAskedAboutAgain() throws {
        let project = try settings(), home = root.appendingPathComponent("home").path
        try write(["mcpServers": ["db": ["command": "run"], "banned": ["command": "run"]]], "app/.mcp.json")
        try write(["disabledMcpjsonServers": ["db"]], "app/.claude/settings.local.json")
        try write(["disabledMcpjsonServers": ["banned"]], "app/.claude/settings.json")
        let list = AgentConfig.mcp(project: project, health: AgentConfig.parseMCPHealth("mine: run - ✔ Connected"), running: true, home: home)
        let db = try row("db", in: list), banned = try row("banned", in: list)
        XCTAssertEqual([db.state, db.status], ["off", "Off: you said no"])
        XCTAssertEqual(db.actions, ["reconsider", "remove"])
        XCTAssertEqual([banned.state, banned.status], ["off", "Off in the settings"], "asking again changes nothing there")
        XCTAssertEqual(banned.actions, ["remove"])
    }

    private func settings() throws -> String {
        let project = root.appendingPathComponent("app").path, plugin = root.appendingPathComponent("tools").path
        func servers(_ names: String...) -> [String: Any] { Dictionary(uniqueKeysWithValues: names.map { ($0, ["command": "run"]) }) }
        try write(["mcpServers": servers("mine", "paused"), "projects": [project: ["disabledMcpServers": ["paused", "plugin:tools:mail"], "disabledMcpjsonServers": ["refused"]]]], "home/.claude.json")
        try write(["mcpServers": servers("refused")], "app/.mcp.json")
        try write(["mcpServers": servers("files", "mail")], "tools/.mcp.json")
        try write(["plugins": ["tools@market": [["scope": "user", "installPath": plugin]]]], "home/.claude/plugins/installed_plugins.json")
        return project
    }

    /// A plugin's server stood in the list twice, and one that was refused or switched off counted as connected.
    func testEachServerIsListedOnceWithItsRealState() throws {
        let project = try settings(), home = root.appendingPathComponent("home").path
        func shown(_ overview: AgentConfig.Overview) -> Set<String> { Set(overview.rows.map { "\($0.name) [\($0.state)] \($0.status) · \($0.note)" }) }
        let configured = AgentConfig.mcp(project: project, home: home)
        XCTAssertEqual(shown(configured), ["mine []  · All projects", "paused [off] Off · All projects", "refused [off] Off: you said no · .mcp.json",
                                           "plugin:tools:files []  · Plugin", "plugin:tools:mail [off] Off · Plugin"], "nothing is called connected before anyone asked")
        XCTAssertEqual(configured.summary, "5 set up")
        let health = AgentConfig.parseMCPHealth("""
        mine: run - ✔ Connected
        paused: run - ⊘ Disabled for this project (re-enable via /mcp)
        plugin:tools:files: run - ✘ Failed to connect
        plugin:tools:mail: run - ⊘ Disabled for this project (re-enable via /mcp)
        """)
        let checked = AgentConfig.mcp(project: project, health: health, running: true, home: home)
        XCTAssertEqual(shown(checked), ["mine [on] Connected · All projects", "paused [off] Off · All projects", "refused [off] Off: you said no · .mcp.json",
                                        "plugin:tools:files [bad] Not connected · Plugin", "plugin:tools:mail [off] Off · Plugin"])
        XCTAssertEqual(checked.summary, "1 connected · 1 not connected · 3 off")
        // One the user refused has a way back: Claude Code asks again when it starts.
        XCTAssertEqual(try row("refused", in: checked).actions, ["reconsider", "remove"])
        XCTAssertEqual(try row("mine", in: checked).actions, ["reconnect", "disable", "remove"])
        XCTAssertEqual(try row("plugin:tools:files", in: checked).actions, ["retry", "disable"], "a plugin's server goes with the plugin")
        // The check said nothing: nothing is called connected.
        XCTAssertEqual(AgentConfig.mcp(project: project, health: [:], home: home), configured)
    }

    /// Signed in elsewhere, a server is there for the next session and not for this one.
    func testAServerThisSessionDoesNotHaveYetSaysSo() throws {
        let project = try settings(), home = root.appendingPathComponent("home").path
        let health = ["mine": Health(.connected), "claude.ai Mail": Health(.connected, target: "https://mail.example/mcp")]
        let known = ["mine": Health(.signIn), "claude_ai_Mail": Health(.connected, tools: 12)]
        let running = AgentConfig.mcp(project: project, health: health, known: known, running: true, home: home)
        XCTAssertEqual(try row("mine", in: running).status, "Not in this session yet")
        XCTAssertEqual(try row("mine", in: running).actions.first, "reconnect")
        XCTAssertEqual(try row("claude.ai Mail", in: running).status, "Connected · 12 tools")
        XCTAssertEqual(try row("mine", in: AgentConfig.mcp(project: project, health: health, known: known, home: home)).status, "Connected", "the next start has it")
    }

    func testServersFromOmuxShowWhatTheSessionKnows() throws {
        let project = try settings(), home = root.appendingPathComponent("home").path
        let shared = [AgentConfig.SharedServer(name: "omux-shop", kind: "HTTP", signsIn: true),
                      .init(name: "omux-tools", kind: "stdio", signsIn: false)]
        let list = AgentConfig.mcp(project: project, known: ["omux-shop": Health(.signIn)], running: true, shared: shared, home: home)
        let shop = try row("omux-shop", in: list)
        XCTAssertEqual([shop.status, shop.note, shop.detail, shop.arg], ["Needs sign-in", "Shared", "HTTP", AgentConfig.SharedServer.arg])
        XCTAssertEqual(shop.actions, ["login", "disable"], "omux takes them away in its own settings")
        XCTAssertEqual(try row("omux-tools", in: list).status, "Not used yet")
    }

    // MARK: Keys stay out of sight

    /// A shared server that wants a sign-in had no button for it before the first message.
    func testServersFromOmuxAreAskedAboutToo() throws {
        let project = try settings(), home = root.appendingPathComponent("home").path
        func list(_ health: Health?, known: [String: Health] = [:], joined: Bool? = true) -> AgentConfig.Row {
            AgentConfig.mcp(project: project, known: known, running: true,
                            shared: [.init(name: "omux-shop", kind: "HTTP", signsIn: true, joined: joined, health: health)], home: home)
                .rows.first { $0.name == "omux-shop" }!
        }
        XCTAssertEqual(list(Health(.signIn)).actions, ["login", "disable"])
        XCTAssertEqual(list(Health(.signIn)).status, "Needs sign-in")
        XCTAssertEqual(list(Health(.connected), known: ["omux-shop": Health(.connected, tools: 4)]).status, "Connected · 4 tools")
        // Signed in meanwhile, but not here.
        XCTAssertEqual(list(Health(.connected), known: ["omux-shop": Health(.signIn)]).actions.first, "reconnect")
        // Shared while the session ran: it can't be connected in it, only signed in to.
        XCTAssertEqual(list(Health(.connected), joined: false).status, "Joins after a restart")
        XCTAssertEqual(list(Health(.connected), joined: false).actions, ["restart"])
        XCTAssertEqual(list(nil, joined: false).actions, ["restart"])
        XCTAssertEqual(list(Health(.signIn), joined: false).actions.first, "login")
        XCTAssertEqual(list(nil, joined: nil).status, "Not used yet")

        let answer: (String) -> String = { "omux-shop:\n  Scope: Local config (private to you in this project)\n  Status: \($0)\n  Type: http\n  URL: https://shop.example/mcp\n" }
        XCTAssertEqual(AgentConfig.parseMCPStatus(answer("✔ Connected"), target: "x"), Health(.connected, target: "x"))
        XCTAssertEqual(AgentConfig.parseMCPStatus(answer("! Needs authentication"))?.state, .signIn)
        XCTAssertEqual(AgentConfig.parseMCPStatus(answer("✘ Failed to connect\n  Issue: ECONNREFUSED: Unable to connect."))?.words, "Not connected: nothing answers there")
        XCTAssertNil(AgentConfig.parseMCPStatus("No MCP server found with name: omux-shop"))
    }

    func testAddressesAreShownWithoutKeys() {
        XCTAssertEqual(AgentConfig.safe("https://me:secret@api.example/mcp?token=abc#x"), "https://api.example/mcp")
        // Some services have the key in the path.
        XCTAssertEqual(AgentConfig.safe("https://mcp.example/api/s/NjQ3MTg2NzE6YjBjN2QxZDk4ZTE3==/mcp"), "https://mcp.example/api/s/•••/mcp")
        XCTAssertEqual(AgentConfig.safe("npx mcp-remote https://hooks.example/8f14e45f-ceea-467f-a1d2-3b4c5d6e7f80/sse"), "npx mcp-remote https://hooks.example/•••/sse")
        XCTAssertEqual(AgentConfig.safe("bridge --url=https://me:pw@x.example/sse?key=1 MCP_URL=https://x.example/?t=2"), "bridge --url=https://x.example/sse MCP_URL=https://x.example/")
        XCTAssertEqual(AgentConfig.safe("https://d1a2b3c4e5f6g7h8i9j0k1l2m3.cloudfront.example/mcp/v2"), "https://d1a2b3c4e5f6g7h8i9j0k1l2m3.cloudfront.example/mcp/v2")
        XCTAssertEqual(AgentConfig.safe("npx -y shop-mcp@1.2 --api-key sk123 --port 80"), "npx -y shop-mcp@1.2 --api-key ••• --port 80")
        XCTAssertEqual(AgentConfig.safe("run --token=abc API_KEY=xyz file.js"), "run --token=••• API_KEY=••• file.js")
        XCTAssertEqual(AgentConfig.safe("run sk4f8a9b2c7d6e5f4a3b2c1d0e9f"), "run •••")
        XCTAssertEqual(AgentConfig.safe("/usr/local/bin/server-with-a-long-name-2 /Users/me/project"), "/usr/local/bin/server-with-a-long-name-2 /Users/me/project")
        XCTAssertEqual(AgentConfig.safe("npx mcp-remote https://x.example/sse?key=1"), "npx mcp-remote https://x.example/sse")
    }

    // MARK: What the session knows

    func testTheRecordOfASessionSaysHowItsServersAre() throws {
        func line(_ news: [String: Any], sidechain: Bool = false, at: String) throws -> String {
            let head = #"{"parentUuid":"0b0b","isSidechain":\#(sidechain),"attachment":"#, body = try JSONSerialization.data(withJSONObject: news.merging(["type": "deferred_tools_delta"]) { $1 }, options: .sortedKeys)
            // Claude Code writes the kind first.
            let text = String(decoding: body, as: UTF8.self).replacingOccurrences(of: #","type":"deferred_tools_delta""#, with: "").replacingOccurrences(of: "{", with: #"{"type":"deferred_tools_delta","#, options: [], range: nil)
            return head + text.replacingOccurrences(of: #"[{"type":"deferred_tools_delta","#, with: "[{") + #","type":"attachment","timestamp":"\#(at)"}"#
        }
        let filler = #"{"type":"user","message":{"role":"user","content":"\#(String(repeating: "about \\\"deferred_tools_delta\\\" ", count: 60_000))"}}"#
        let text = try [
            line(["addedNames": ["Read", "mcp__orders__list", "mcp__orders__find", "mcp__crm__authenticate", "mcp__crm__complete_authentication"], "pendingMcpServers": ["slow"]], at: "2026-12-01T10:00:00.000Z"),
            filler,
            line(["addedNames": ["mcp__helper__x"]], sidechain: true, at: "2026-12-01T10:01:00.000Z"),
            line(["addedNames": ["mcp__crm__contacts"], "removedNames": ["mcp__crm__authenticate", "mcp__crm__complete_authentication", "mcp__orders__find"],
                  "failedMcpServers": [["name": "meta ads", "errorCode": "AUTH_HEADER_REJECTED", "error": "no"]]], at: "2026-12-01T10:02:00.000Z"),
        ].joined(separator: "\n") + "\n"
        let file = root.appendingPathComponent("record.jsonl")
        try text.write(to: file, atomically: true, encoding: .utf8)
        let (known, at) = AgentConfig.servers(inRecord: file)
        XCTAssertEqual(known, ["orders": Health(.connected, tools: 1), "crm": Health(.connected, tools: 1), "meta_ads": Health(.refused, reason: "no")])
        XCTAssertEqual(at.map { Int($0.timeIntervalSince1970) }, 1_796_119_320)
        XCTAssertEqual(AgentConfig.servers(inRecord: root.appendingPathComponent("none")).known, [:])
    }

    func testAnswersOfTheMCPCommandAreFound() throws {
        let rest = ["❯ /mcp reconnect calendar", "  ⎿  calendar needs sign-in. Use /mcp to sign in.", "", "────", "❯ ", "────"]
        XCTAssertEqual(AgentConfig.answers(about: "calendar", on: rest), ["calendar needs sign-in. Use /mcp to sign in."])
        XCTAssertEqual(AgentConfig.answers(about: "calendar", on: ["✳ Reconnecting calendar…", "  calendar", "❯ /mcp reconnect calendar"]), [])
        XCTAssertEqual(AgentConfig.answers(about: "orders", on: rest), [], "another server's")
        XCTAssertEqual(AgentConfig.answers(about: "orders", on: ["                         Turned on MCP server \"orders\""]).count, 1)
        XCTAssertEqual(["Reconnected to x", "x needs sign-in. Use /mcp to sign in.", "Couldn't reconnect to x", "Turned off MCP server \"x\"", "MCP server \"x\" not found"]
            .map { AgentConfig.health(fromAnswer: $0)?.state }, [.connected, .signIn, .failed, .off, .failed])
        XCTAssertNil(AgentConfig.health(fromAnswer: "Turned on MCP server \"x\""), "how it is then only the next look says")
        let file = root.appendingPathComponent("record.jsonl"), old = #"{"type":"system","subtype":"local_command","content":"<local-command-stdout>Reconnected to calendar</local-command-stdout>"}"# + "\n"
        try (old + old.replacingOccurrences(of: "Reconnected to calendar", with: "calendar needs sign-in. Use /mcp to sign in.")).write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(AgentConfig.answers(about: "calendar", in: file, from: UInt64(old.utf8.count)), ["calendar needs sign-in. Use /mcp to sign in."])
    }

    // MARK: Signing in

    func testTheSignInPageIsFoundInWhatTheCommandPrints() {
        let link = "https://auth.example/authorize?client_id=1&scope=orders"
        let output = AgentConfig.plain("^D\u{08}\u{08}Starting authentication for calendar…\r\n\u{1b}[2mIf the browser didn't open, visit:\u{1b}[22m\r\n\u{1b}]8;;\(link)\u{07}\(link)\u{1b}]8;;\u{07}\r\nWaiting for authorization… (^C to cancel)\r\n")
        XCTAssertEqual(AgentConfig.signInPage(in: output)?.absoluteString, link)
        XCTAssertNil(AgentConfig.signInPage(in: "visit:\nhttps://auth.example/autho"), "still being printed")
        XCTAssertNil(AgentConfig.signInPage(in: "Starting authentication for https://x.example …\n"))
        XCTAssertEqual(AgentConfig.signInProblem(in: "Starting…\nCouldn't complete authentication for \"crm\": SDK auth failed: OAuth error: access_denied - No\n", server: "crm"), "Access wasn’t allowed on the sign-in page.")
        XCTAssertEqual(AgentConfig.signInProblem(in: "", server: "crm"), "It stopped without a reason.")
    }

    /// The command runs in a terminal of its own, tells as it goes, and leaves nothing behind when it is ended.
    func testASignInCommandTellsAsItGoes() async throws {
        let bin = root.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let tool = bin.appendingPathComponent("claude")
        try "#!/bin/sh\nprintf 'visit:\\nhttps://auth.example/a\\n'\nif [ \"$1\" = ok ]; then sleep 0.3; echo 'Authenticated'; exit 0; fi\nsleep 60\n".write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        let page = expectation(description: "the page"), end = expectation(description: "the end")
        page.assertForOverFulfill = false
        let process = AgentConfig.start(["ok"], tool: "claude", project: root.path, path: bin.path + ":/usr/bin:/bin") { if AgentConfig.signInPage(in: $0) != nil { page.fulfill() } }
            done: { ok, output in XCTAssertTrue(ok); XCTAssertTrue(output.contains("Authenticated"), output); end.fulfill() }
        XCTAssertNotNil(process)
        await fulfillment(of: [page, end], timeout: 10, enforceOrder: true)
    }

    // MARK: Skills, commands and hooks

    func testDescriptionsOverSeveralLinesAreRead() throws {
        func value(_ text: String, _ key: String = "description") throws -> String? {
            let file = root.appendingPathComponent("SKILL.md")
            try text.write(to: file, atomically: true, encoding: .utf8)
            return AgentConfig.frontmatter(file.path, key: key)
        }
        XCTAssertEqual(try value("---\nname: ship\ndescription: >-\n  Ships the box\n  to the shop.\nuser-invocable: false\n---\nBody"), "Ships the box to the shop.")
        XCTAssertEqual(try value("---\ndescription: |\n  One\n\n  Two\n---\n"), "One Two")
        XCTAssertEqual(try value("---\ndescription: \"Say \\\"hi\\\"\"\n---\n"), "Say \"hi\"")
        XCTAssertEqual(try value("---\ndescription: 'It''s here'\n---\n"), "It's here")
        XCTAssertEqual(try value("---\r\ndescription: Plain words\r\n---\r\n"), "Plain words")
        XCTAssertNil(try value("description: not at the top\n"))
        XCTAssertNil(try value("---\nname: x\n---\ndescription: in the text\n"))
    }

    func testEveryKindOfHookSaysWhatItDoes() {
        let rows = AgentConfig.hooks(in: ["hooks": ["Stop": [["hooks": [
            ["type": "command", "command": "say done"], ["type": "prompt", "prompt": "Is it finished?"], ["type": "http", "url": "https://x.example/hook?key=1"],
            ["type": "command", "command": "node", "args": ["notify.js", "--token", "abc"]]
        ]]], "PreToolUse": [["matcher": "Bash", "hooks": [["type": "command", "command": "check"]]], ["matcher": "*", "hooks": [["type": "command", "command": "all"]]]]]], source: "user")
        XCTAssertEqual(rows.map(\.name), ["PreToolUse · Bash", "PreToolUse", "Stop", "Stop", "Stop", "Stop"])
        XCTAssertEqual(rows.map(\.detail), ["check", "all", "say done", "Asks: Is it finished?", "Calls https://x.example/hook", "node notify.js --token •••"])
        XCTAssertEqual(AgentConfig.hookCount(rows), "6 hooks on 2 events")
    }
}
