import XCTest
@testable import omux
@testable import OmuxCore

final class SessionGlanceTests: XCTestCase {
    private func user(_ text: String, _ time: String = "2026-12-30T10:00:00.000Z") -> [String: Any] {
        ["type": "user", "timestamp": time, "message": ["role": "user", "content": text]]
    }

    private func reply(_ text: String, _ time: String = "2026-12-30T10:01:00.000Z") -> [String: Any] {
        ["type": "assistant", "timestamp": time, "message": ["role": "assistant", "content": [["type": "text", "text": text]]]]
    }

    private func step(_ id: String, _ name: String, _ input: [String: Any]) -> [String: Any] {
        ["type": "assistant", "timestamp": "2026-12-30T10:02:00.000Z", "message": ["role": "assistant", "content": [["type": "tool_use", "id": id, "name": name, "input": input]]]]
    }

    private func result(_ id: String, failed: Bool = false) -> [String: Any] {
        ["type": "user", "timestamp": "2026-12-30T10:03:00.000Z", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": id, "content": "ok", "is_error": failed]]]]
    }

    private func glance(_ records: [[String: Any]]) -> SessionGlance {
        var builder = SessionGlance.Builder()
        for record in records { builder.take(record) }
        return builder.glance
    }

    func testTheLatestTurnCounts() {
        let edit: [String: Any] = ["file_path": "/p/search/index.ts", "old_string": "a\nb\nc", "new_string": "a\nB\nc\nd"]
        let now = glance([user("fix the total"), reply("Done."), user("make search faster"), step("1", "Edit", edit), result("1"),
                          step("2", "Edit", edit), result("2", failed: true), step("3", "Bash", ["command": "npm test", "description": "Run the tests"])])
        XCTAssertEqual(now.asked, "make search faster")
        XCTAssertNil(now.said, "What was said to the message before isn't said to this one")
        XCTAssertEqual(now.doing, "Run the tests")
        XCTAssertEqual([now.added, now.removed, now.files], [2, 1, 1], "An edit that failed changed nothing")
    }

    func testStepsSayWhereItStands() {
        let todos: [String: Any] = ["todos": [["content": "a", "status": "completed"], ["content": "b", "status": "in_progress"], ["content": "c", "status": "pending"]]]
        let now = glance([user("go"), step("t", "TodoWrite", todos), step("1", "Read", ["file_path": "/p/a.swift"])])
        XCTAssertEqual(now.progress, "Reading a.swift, step 2 of 3")
        XCTAssertNil(glance([user("go")]).progress)
    }

    func testAnAgentsOwnAgentsArentTheSession() {
        var inner = reply("I looked at 40 files.")
        inner["isSidechain"] = true
        XCTAssertEqual(glance([user("go"), reply("Started a search."), inner]).said, "Started a search.")
    }

    func testAskedAfterACommandOfItsOwn() {
        // /model answers by itself and is no turn; a skill is one.
        let model: [String: Any] = ["type": "user", "message": ["role": "user", "content": "<command-name>/model</command-name>\n<command-args>opus</command-args>"]]
        let output: [String: Any] = ["type": "user", "message": ["role": "user", "content": "<local-command-stdout>Set model to opus</local-command-stdout>"]]
        XCTAssertEqual(glance([user("fix it"), reply("Fixed."), model, output]).said, "Fixed.")
        let skill: [String: Any] = ["type": "user", "message": ["role": "user", "content": "<command-name>/review</command-name>\n<command-args></command-args>"]]
        let after = glance([user("fix it"), reply("Fixed."), skill, reply("Two things to look at.")])
        XCTAssertEqual(after.asked, "/review")
        XCTAssertEqual(after.said, "Two things to look at.")
    }

    func testTheGist() {
        XCTAssertEqual(SessionGlance.gist("The **discount** was taken off twice. Fixed in `cart.ts`, tests pass.\n\nMore about that."),
                       "The discount was taken off twice. Fixed in cart.ts, tests pass.")
        XCTAssertEqual(SessionGlance.gist("There are two login pages.\n\nShall I keep the old one?"), "Shall I keep the old one?")
        XCTAssertEqual(SessionGlance.gist("## Summary\n\nI changed three things:\n\n- the price\n- the [header](https://a.b/c)\n- the tests\n"),
                       "I changed three things: the price, the header, the tests")
        XCTAssertEqual(SessionGlance.gist("```swift\nlet a = 1\n```\n| a | b |\n|---|---|\nIt works *now*."), "It works now.")
        XCTAssertEqual(SessionGlance.gist("2 * 3 * 4 stays, and so does snake_case_name."), "2 * 3 * 4 stays, and so does snake_case_name.")
        XCTAssertNil(SessionGlance.gist("```\nonly code\n```"))
        let long = SessionGlance.gist(String(repeating: "word ", count: 200))!
        XCTAssertTrue(long.count <= 282 && long.hasSuffix("word…"), long)
    }

    func testReadsOnFromWhereItStopped() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("glance-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        func lines(_ records: [[String: Any]]) throws -> Data {
            try records.reduce(into: Data()) { $0 += try JSONSerialization.data(withJSONObject: $1) + Data([10]) }
        }
        // The message stands far before the end: a long step follows it.
        let long = step("1", "Bash", ["command": String(repeating: "x", count: 9000)])
        try lines([user("the first"), reply("One."), user("the second"), long]).write(to: url)
        let reader = GlanceReader(url, reach: [1000, 5000, 100_000])
        XCTAssertEqual(reader.read()?.asked, "the second")
        let file = try FileHandle(forWritingTo: url)
        try file.seekToEnd()
        try file.write(contentsOf: lines([result("1"), reply("Two.")]))
        try file.close()
        XCTAssertEqual(reader.read()?.said, "Two.")
        XCTAssertNil(reader.read()?.doing)
        // Another conversation in its place.
        try lines([user("anew")]).write(to: url)
        XCTAssertEqual(reader.read()?.asked, "anew")
        XCTAssertNil(reader.read()?.said)
    }

    func testChangedLinesOfAPatch() {
        var row = ToolRow(id: "1", name: "Edit", detail: "a.swift")
        row.path = "/p/a.swift"
        row.unified = "--- a/a.swift\n+++ b/a.swift\n@@ -1,2 +1,3 @@\n a\n-b\n+c\n+d\n"
        let edit = SessionGlance.edit(row)
        XCTAssertEqual(edit?.added, 2)
        XCTAssertEqual(edit?.removed, 1)
    }
}

@MainActor
final class HomeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func ago(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3600) }

    func testWhatWaitsStandsAtTheBoxTheLongestLast() {
        let old = HomeOrder.Session(id: UUID(), at: ago(3), needs: true), late = HomeOrder.Session(id: UUID(), at: ago(1), needs: true)
        let done = HomeOrder.Session(id: UUID(), at: ago(0.1)), working = HomeOrder.Session(id: UUID(), at: ago(2), live: true)
        let (ids, new) = HomeOrder.arrange([old, done, late, working], seen: ago(1.5), now: now)
        XCTAssertEqual(ids, [working.id, done.id, late.id, old.id])
        XCTAssertEqual(new, done.id, "The line stands before the first that is new")
    }

    func testNoLineOverTheFirst() {
        let one = HomeOrder.Session(id: UUID(), at: ago(1)), two = HomeOrder.Session(id: UUID(), at: ago(0.5))
        XCTAssertNil(HomeOrder.arrange([one, two], seen: ago(5), now: now).firstNew)
        XCTAssertNil(HomeOrder.arrange([one, two], seen: ago(0.1), now: now).firstNew)
        XCTAssertNil(HomeOrder.arrange([one, two], seen: nil, now: now).firstNew)
    }

    func testAQuietWeekendStillShowsTheLastOnes() {
        let sessions = (0..<9).map { HomeOrder.Session(id: UUID(), at: ago(100 + Double($0))) }
        XCTAssertEqual(HomeOrder.arrange(sessions, seen: nil, now: now).ids, sessions.prefix(4).reversed().map(\.id))
    }

    func testABusyDayShowsTheLatestAndEverythingAtWork() {
        let done = (0..<30).map { HomeOrder.Session(id: UUID(), at: ago(Double($0) / 10)) }
        let early = HomeOrder.Session(id: UUID(), at: ago(20), live: true)
        let ids = HomeOrder.arrange(done + [early], seen: nil, now: now).ids
        XCTAssertEqual(ids.count, 14)
        XCTAssertEqual(ids.first, early.id)
        XCTAssertEqual(ids.last, done[0].id)
    }

    func testOldToDosAreStillThere() throws {
        let old = #"[{"id":"6F1B6C1E-4C0B-4F0E-9C39-0B9C5F6A7D11","text":"Write the email","done":true,"created":788000000,"sentTo":"6F1B6C1E-4C0B-4F0E-9C39-0B9C5F6A7D12","sentAt":788000100},{"id":"6F1B6C1E-4C0B-4F0E-9C39-0B9C5F6A7D13","text":"Pay","done":false,"created":788000000}]"#
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "home-tests-\(UUID().uuidString)"))
        defaults.set(Data(old.utf8), forKey: HomeTasks.key)
        let tasks = HomeTasks(defaults: defaults)
        XCTAssertEqual(tasks.shown.map(\.text), ["Pay", "Write the email"])
        let project = UUID()
        tasks.add("  New one ", project: project)
        XCTAssertNil(tasks.add("   "))
        XCTAssertEqual(HomeTasks(defaults: defaults).shown.map(\.text), ["Pay", "New one", "Write the email"])
        XCTAssertEqual(HomeTasks(defaults: defaults).list.last?.project, project)
    }

    func testATaskIsDoneWithItsSession() {
        let tasks = HomeTasks(), session = UUID()
        let id = tasks.add("Speed up search")!, other = tasks.add("Something else")!
        tasks.given(id, to: session, in: UUID())
        tasks.finish(of: session)
        XCTAssertEqual(tasks.list.first { $0.id == id }?.done, true)
        XCTAssertEqual(tasks.list.first { $0.id == other }?.done, false)
        tasks.rewrite(other, "  ")
        XCTAssertEqual(tasks.list.count, 1, "An emptied one is gone")
    }

    func testAimingWithAnAtSign() {
        XCTAssertEqual(HomeTarget.token(in: "@sh"), "sh")
        XCTAssertEqual(HomeTarget.token(in: "look at this @"), "")
        XCTAssertNil(HomeTarget.token(in: "me@example"))
        XCTAssertNil(HomeTarget.token(in: "@src/index.ts"), "A file of the project, not a project")
        XCTAssertNil(HomeTarget.token(in: "@shop fix it"))
        let shop = TabGroup(name: "shop", tabs: [TabItem(name: "Fix checkout", command: "claude"), TabItem(name: "Shell", command: "")])
        let web = TabGroup(name: "big website", tabs: [])
        XCTAssertEqual(HomeTarget.matching("sh", in: [shop, web], sessions: true).map(\.name), ["shop"], "A plain shell takes no messages")
        XCTAssertEqual(HomeTarget.matching("web", in: [shop, web], sessions: true).map(\.name), ["big website"])
        XCTAssertEqual(HomeTarget.matching("fix", in: [shop, web], sessions: true).map(\.project), ["shop"])
        XCTAssertEqual(HomeTarget.matching("fix", in: [shop, web], sessions: false), [])
        XCTAssertEqual(HomeTarget.matching("", in: [shop, web], sessions: true).map(\.name), ["shop", "big website"])
        XCTAssertEqual(HomeTarget.spelled(in: "@Shop ", groups: [shop, web])?.rest, "")
        XCTAssertNil(HomeTarget.spelled(in: "@sho ", groups: [shop, web]))
        XCTAssertEqual(HomeTarget.without("sh", "faster please @sh"), "faster please ")
    }

    func testWhatAnEntrySays() {
        var glance = SessionGlance()
        glance.said = "Fixed."
        var rt = TabRuntime()
        rt.agentConnected = true
        rt.statusState = .done
        XCTAssertEqual(HomeLine(rt, glance: glance, sent: nil).text, "Fixed.")
        rt.statusState = .working
        glance.said = nil; glance.doing = "Editing a.ts"
        XCTAssertEqual(HomeLine(rt, glance: glance, sent: nil).text, "Editing a.ts")
        rt.statusState = .blocked
        XCTAssertEqual(HomeLine(rt, glance: glance, sent: nil).tone, .asks)
        XCTAssertEqual(HomeLine(TabRuntime(), glance: nil, sent: .init(text: "go")).text, "Starting…")
        XCTAssertEqual(HomeLine(TabRuntime(), glance: nil, sent: .init(text: "go", underway: false, failed: true)).tone, .failed)
    }

    func testItsOwnMessageIsKnownAgain() {
        XCTAssertTrue(HomeFeed.same("search takes two seconds, make it faster", "search takes two\nseconds, make it faster"))
        XCTAssertFalse(HomeFeed.same("something else entirely, please", "search takes two seconds, make it faster"))
    }

    func testBranchNames() {
        XCTAssertEqual(HomeDraft.branch(for: "Speed up search", taken: []), "speed-up-search")
        XCTAssertEqual(HomeDraft.branch(for: "Speed up search", taken: ["speed-up-search", "speed-up-search-2"]), "speed-up-search-3")
    }

    func testTimes() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let noon = Date(timeIntervalSince1970: 1_798_632_000)
        XCTAssertEqual(HomeTime.label(noon.addingTimeInterval(-26 * 3600), now: noon, calendar: calendar), "Yesterday")
        XCTAssertNotEqual(HomeTime.label(noon.addingTimeInterval(-3600), now: noon, calendar: calendar), "Yesterday")
    }

    func testTheHeaderHasAListForEveryState() {
        let group = TabGroup(name: "shop", tabs: ["Asks", "Works", "Failed", "Rests"].map { TabItem(name: $0, command: "claude") })
        let store = Store(testing: [group]), feed = HomeFeed(), ids = group.tabs.map(\.id)
        store.update(ids[0]) { $0.statusState = .blocked }
        store.update(ids[1]) { $0.statusState = .working }
        for id in ids[2...] { feed.sending(.init(text: "go", underway: false), to: id) }
        store.update(ids[2]) { $0.statusState = .error }
        let listing = feed.listing(in: store)
        XCTAssertEqual(Set(listing.ids(.all)), Set(ids))
        XCTAssertEqual(listing.ids(.needs), [ids[0]])
        XCTAssertEqual(listing.ids(.working), [ids[1]])
        XCTAssertEqual(listing.ids(.new), [ids[2]])

        defer { HomeState.shared.shows = .all }
        XCTAssertTrue(feed.lists(ids[1], in: store))
        HomeState.shared.shows = .needs
        XCTAssertFalse(feed.lists(ids[1], in: store), "What Home leaves out now is still announced")
        feed.sending(.init(text: "go"), to: ids[1])
        XCTAssertEqual(HomeState.shared.shows, .all, "A message is seen where it went")
    }

    func testLeavingHomeWithASelection() {
        let group = TabGroup(name: "shop", tabs: [TabItem(name: "One", command: "claude")])
        let store = Store(testing: [group])
        store.selectedTabID = group.tabs[0].id
        HomeState.shared.open(in: store)
        XCTAssertTrue(HomeState.shared.shown)
        XCTAssertNil(store.selectedTabID, "Nothing under it can be typed into or closed")
        HomeState.shared.shows = .working
        store.selectedTabID = group.tabs[0].id
        XCTAssertFalse(HomeState.shared.shown)
        XCTAssertEqual(HomeState.shared.shows, .all, "Home is complete again the next time")
        HomeState.shared.open(in: store)
        store.switchProject(group)
        XCTAssertFalse(HomeState.shared.shown)
    }
}
