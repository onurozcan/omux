import OmuxCore
import XCTest
@testable import omux

@MainActor
final class WorkspacePolishTests: XCTestCase {
    func testNoTwoProjectTilesShowTheSameLetters() {
        let letters = ProjectIcons.distinct(["fatura", "FarHarbour", "haftahaftagebelik", "halalstocks", "omux", "acme-web", "AW"])
        XCTAssertEqual(letters["FarHarbour"], "FH")
        XCTAssertEqual(letters["fatura"], "FA")
        XCTAssertEqual(letters["haftahaftagebelik"], "HA")
        XCTAssertEqual(letters["halalstocks"], "HL")
        XCTAssertEqual(letters["acme-web"], "AW")
        XCTAssertEqual(Set(letters.values).count, 6, "AW has no other letters to give")
        XCTAssertEqual(ProjectIcons.distinct(["halalstocks", "haftahaftagebelik"])["halalstocks"], "HL", "whatever their order")
        XCTAssertEqual(ProjectIcons.distinct(["", "一"]), ["": "·", "一": "一"])
    }

    #if DEBUG
    func testTheStripPutsProjectsAtWorkBeforeIdleOnes() {
        var groups = ["old", "pinned", "new", "asleep"].map { TabGroup(name: $0) }
        groups[1].pinned = true
        groups[2].lastActive = Date()
        groups[3].lastActive = Date(); groups[3].forcedIdle = true
        let store = Store(testing: groups)
        XCTAssertEqual(store.stripProjects.busy.map(\.name), ["pinned", "new"])
        XCTAssertEqual(store.stripProjects.idle.map(\.name), ["old", "asleep"])
        XCTAssertEqual(store.stripSection(of: groups[3]).map(\.name), ["old", "asleep"])
        XCTAssertEqual(store.stripSection(of: groups[1]).map(\.name), ["pinned"])
    }

    /// One drag used to hold every project in its place for good.
    func testAnActivatedProjectComesFirstAlsoAfterADrag() {
        let settings = WorkspaceSettings.shared, before = settings.layout
        defer { settings.layout = before }
        settings.layout = WorkspaceLayout()
        var groups = ["pinned", "a", "b", "c"].map { TabGroup(name: $0) }
        for i in groups.indices { groups[i].lastActive = Date() }
        groups[0].pinned = true
        let store = Store(testing: groups)
        func strip() -> [String] { store.stripProjects.busy.map(\.name) }
        store.moveGroup(groups[3].id, onto: groups[1].id)
        XCTAssertEqual(strip(), ["pinned", "c", "a", "b"])
        store.wake(groups[2].id)
        XCTAssertEqual(strip(), ["pinned", "b", "c", "a"])
        store.wake(groups[1].id)
        XCTAssertEqual(strip(), ["pinned", "a", "b", "c"])
        XCTAssertEqual(store.groups.first?.name, "a")
        // First in the list already, and still behind in the dragged order.
        settings.layout.order = groups.map(\.id).reversed()
        store.wake(groups[1].id)
        XCTAssertEqual(strip(), ["pinned", "a", "c", "b"])
        settings.layout.order = []
        store.wake(groups[3].id)
        XCTAssertEqual(strip(), ["pinned", "c", "a", "b"])
        XCTAssertTrue(settings.layout.order.isEmpty)
    }

    func testAnOpenAgentAloneIsntWork() {
        var tab = TabItem(name: "a"), shell = TabItem(name: "s")
        tab.provider = .claude; shell.provider = .shell
        let groups = [TabGroup(name: "agent", tabs: [tab]), TabGroup(name: "shell", tabs: [shell])]
        var open = TabRuntime(), program = TabRuntime()
        open.busy = true; open.provider = .claude; open.statusState = .idle
        program.busy = true
        let resting = Store(testing: groups, runtime: [tab.id: open, shell.id: program])
        XCTAssertEqual(resting.stripProjects.busy.map(\.name), ["shell"], "a program runs in it")
        XCTAssertEqual(resting.stripProjects.idle.map(\.name), ["agent"], "resumed at launch and waiting")
        open.statusState = .working
        let working = Store(testing: groups, runtime: [tab.id: open])
        XCTAssertEqual(working.stripProjects.busy.map(\.name), ["agent"])
    }

    func testCodexSessionsTakeTheirNameFromTheFirstMessage() {
        let tab = TabItem(name: "Session 3"), named = TabItem(name: "Mine")
        let store = Store(testing: [TabGroup(name: "p", tabs: [tab, named])])
        let blocks = [ChatBlock(id: 0, kind: .note, text: "x"), ChatBlock(id: 1, kind: .user, text: "!git status"), ChatBlock(id: 2, kind: .user, text: "fix the header on phones, please")]
        SessionNames.nameCodex(tab.id, from: blocks, in: store)
        SessionNames.nameCodex(named.id, from: blocks, in: store)
        XCTAssertEqual(store.tab(tab.id)?.name, "Fix the header on phones, please")
        XCTAssertEqual(store.tab(named.id)?.name, "Mine")
    }
    #endif

    func testOnlyNamesNobodyChoseGiveWayToClaudesTitle() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent(UUID().uuidString + ".jsonl")
        try """
        {"type":"user","cwd":"/p","message":{"role":"user","content":"change site seo title to Fikku"}}
        {"type":"ai-title","aiTitle":"Site SEO title"}
        """.write(to: file, atomically: true, encoding: .utf8)
        func title(_ name: String, automatic: Bool) -> String? {
            SessionNames.Look(tab: UUID(), conversation: "", name: name, automatic: automatic).title(in: file)
        }
        XCTAssertEqual(title("Session 2", automatic: true), "Site SEO title")
        XCTAssertEqual(title("change site seo title to", automatic: false), "Site SEO title", "omux cut this one itself")
        XCTAssertNil(title("SEO", automatic: false), "the user's own")
        XCTAssertNil(title("Site SEO title", automatic: true), "nothing to change")
    }

    func testTheOldDefaultWidthMovesOnce() throws {
        let name = "test.omux.width"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("full", forKey: Prefs.transcriptWidth)
        Prefs.moveToComfortableWidth(defaults)
        XCTAssertNil(defaults.string(forKey: Prefs.transcriptWidth))
        defaults.set("full", forKey: Prefs.transcriptWidth)
        Prefs.moveToComfortableWidth(defaults)
        XCTAssertEqual(defaults.string(forKey: Prefs.transcriptWidth), "full", "chosen again, it stays")
    }

    /// Six sizes of text with 9 for the smallest symbols and chart labels, and four corners with
    /// 1 to 3 for bars. A size in between makes the app look slightly off without telling why.
    func testTheAppKeepsToOneSetOfSizes() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appendingPathComponent("Sources/omux")
        // Pictures made to be shared have an artboard of their own.
        let apart: Set<String> = ["ShareCard.swift", "StatsReport.swift"]
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" && !apart.contains($0.lastPathComponent) } + [root.appendingPathComponent("Resources/transcript/transcript.css")]
        let rules: [(pattern: String, allowed: Set<String>)] = [
            (#"\.system\(size: ([\d.]+)[,)]"#, ["9", "10", "11", "12", "13", "15", "17", "22", "34"]),
            (#"cornerRadius: ([\d.]+)[,)]"#, ["1", "2", "3", "6", "8", "12", "16"]),
            (#"cornerRadius: [^,()]*\? ([\d.]+) : "#, ["6", "8", "12", "16"]),
            (#"cornerRadius: [^,()]*\? [\d.]+ : ([\d.]+)"#, ["6", "8", "12", "16"]),
            (#"font(?:-size)?: (?:\d+ )?([\d.]+)px"#, ["10", "11", "12", "13", "15"]),
        ]
        var odd: [String] = []
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for rule in rules {
                for match in try NSRegularExpression(pattern: rule.pattern).matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                    let value = String(text[Range(match.range(at: 1), in: text)!])
                    if !rule.allowed.contains(value) { odd.append(file.lastPathComponent + ": " + text[Range(match.range, in: text)!]) }
                }
            }
        }
        XCTAssertEqual(odd, [])
    }

    func testTheSendButtonStopsOnlyWithNothingToSend() {
        XCTAssertTrue(ComposeBox.stops(working: true, empty: true))
        XCTAssertFalse(ComposeBox.stops(working: true, empty: false), "a message typed meanwhile is sent")
        XCTAssertFalse(ComposeBox.stops(working: false, empty: true))
    }
}
