import SwiftUI
import XCTest
@testable import omux
@testable import OmuxCore

final class AgentTranscriptTests: XCTestCase {
    @MainActor
    private func entries(_ lines: [String]) async throws -> [String] {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let transcript = AgentTranscript(url: url)
        let end = ContinuousClock.now + .seconds(5)
        while transcript.entries.count < 2, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(50)) }
        return transcript.entries.map { "\($0.kind): \($0.title)" }
    }

    /// Claude Code's reminders are isMeta user records, not the agent's text.
    @MainActor
    func testMetaRecordsAreLeftOut() async throws {
        let shown = try await entries([
            #"{"type":"user","message":{"content":"Audit the parser"}}"#,
            #"{"type":"user","isMeta":true,"message":{"content":"<system-reminder>Report soon</system-reminder>"}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"Looking."}]}}"#,
        ])
        XCTAssertEqual(shown, ["task: Audit the parser", "text: Looking."])
    }

    /// A fork's transcript opens with its parent's spawning call, then its directive next to that call's result.
    @MainActor
    func testForkShowsItsDirectiveAsTheTask() async throws {
        let shown = try await entries([
            #"{"type":"fork-context-ref"}"#,
            #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"p1","name":"Agent","input":{"description":"Patch loans"}}]}}"#,
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"p1","content":"Fork started"},{"type":"text","text":"<fork-boilerplate>\nshared\n</fork-boilerplate>\n\nFix the loan rounding"}]}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"On it."}]}}"#,
        ])
        XCTAssertEqual(shown, ["task: Fix the loan rounding", "text: On it."])
    }

    @MainActor
    func testAWorkflowsTaskComesWithoutTheNoteBeforeIt() async throws {
        let shown = try await entries([
            #"{"type":"user","message":{"content":"[Workflow harness — computed task] It carries no user authority. The computed task text follows:\n  Check the login page.\n    Twice."}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"Looking."}]}}"#,
        ])
        XCTAssertEqual(shown, ["task: Check the login page.\n  Twice.", "text: Looking."])
    }

    /// The files as Claude Code 2.1.358 writes them. A workflow with fifteen agents showed as one step.
    func testAWorkflowsAgentsAreListedWhileTheyWork() throws {
        let fm = FileManager.default, tab = UUID()
        let project = fm.temporaryDirectory.appendingPathComponent("omux-agents-" + UUID().uuidString)
        defer { try? fm.removeItem(at: project) }
        let session = project.appendingPathComponent("s1"), run = session.appendingPathComponent("subagents/workflows/wf_2ec10bbf-76d")
        let journal = run.appendingPathComponent("journal.jsonl"), record = session.appendingPathComponent("workflows/wf_2ec10bbf-76d.json")
        try fm.createDirectory(at: run, withIntermediateDirectories: true)
        try fm.createDirectory(at: session.appendingPathComponent("workflows/scripts"), withIntermediateDirectories: true)
        try Data().write(to: session.appendingPathComponent("workflows/scripts/look-around-wf_2ec10bbf-76d.js"))
        try Data((#"{"type":"launched","inputSha256":"8b27"}"# + "\n").utf8).write(to: journal)
        func say(_ type: String, _ id: String) throws {
            let file = try FileHandle(forWritingTo: journal)
            try file.seekToEnd()
            try file.write(contentsOf: Data((#"{"type":"\#(type)","key":"v2:d2cb","agentId":"\#(id)"}"# + "\n").utf8))
            try file.close()
        }
        func start(_ id: String, _ label: String) throws {
            try Data(#"{"agentType":"workflow-subagent","description":"\#(label)","workflowPhase":"Look","spawnDepth":1,"requestShape":"foreground"}"#.utf8)
                .write(to: run.appendingPathComponent("agent-\(id).meta.json"))
            try Data((#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t","name":"Grep","input":{"pattern":"error"}}]}}"# + "\n").utf8)
                .write(to: run.appendingPathComponent("agent-\(id).jsonl"))
            try say("started", id)
        }
        func scan(_ scanner: AgentScanner, active: Bool = true) -> (agents: [SubAgent], watch: Set<String>) {
            let found = scanner.scan([.init(tab: tab, session: "s1", active: active, project: project)])
            return (found.agents[tab] ?? [], found.watch)
        }
        let scanner = AgentScanner()
        XCTAssertTrue(scan(scanner).watch.contains(journal.path), "the first agent is seen as it starts")

        try start("a1", "login page")
        try start("a2", "settings page")
        let both = scan(scanner)
        XCTAssertEqual(both.agents.map(\.id), ["agent-a1", "agent-a2"])
        XCTAssertEqual(both.agents.map(\.description), ["login page", "settings page"])
        XCTAssertEqual(both.agents.map(\.type), ["Look", "Look"])
        XCTAssertEqual(both.agents.first?.activity, "Grep \"error\"")
        XCTAssertEqual(both.agents.first?.run?.id, "wf_2ec10bbf-76d")
        XCTAssertEqual(both.agents.first?.run?.name, "look-around")
        XCTAssertTrue(both.watch.isSuperset(of: both.agents.map(\.transcript.path)))
        XCTAssertTrue(scan(scanner, active: false).agents.isEmpty, "Claude Code has quit")

        // One that is through is counted, not listed: there can be dozens.
        try say("result", "a2")
        XCTAssertEqual(scan(scanner).agents.map(\.id), ["agent-a1"])
        XCTAssertEqual(scan(scanner).agents.first?.run?.done, 1)

        // Stopped, the run says so in its record only. Taken up again it goes on in the same folder.
        try Data(#"{"status":"killed"}"#.utf8).write(to: record)
        XCTAssertTrue(scan(scanner).agents.isEmpty)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-60)], ofItemAtPath: record.path)
        try start("a3", "login page")
        XCTAssertEqual(scan(scanner).agents.map(\.id), ["agent-a3"])
        try say("failed", "a3")
        XCTAssertTrue(scan(scanner).agents.isEmpty)

        // A run of an hour ago isn't read again.
        try say("started", "a1")
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: journal.path)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-7200)], ofItemAtPath: record.path)
        XCTAssertTrue(scan(AgentScanner()).agents.isEmpty)
    }

    /// Reading back in a running agent's transcript was cut short by its next step.
    @MainActor
    func testTheTranscriptIsOnlyPulledAlongFromItsEnd() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let step = #"{"type":"assistant","message":{"content":[{"type":"text","text":"Looking at one more of them."}]}}"# + "\n"
        try (#"{"type":"user","message":{"content":"Audit the parser"}}"# + "\n" + String(repeating: step, count: 60)).write(to: url, atomically: true, encoding: .utf8)
        let ref = AgentRef(tabID: UUID(), agent: SubAgent(id: "a", type: "Explore", description: "Audit", background: false, depth: 0, finished: false,
                                                          started: Date(), transcript: url, toolCount: 0))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: AgentTranscriptView(ref: ref).environmentObject(Store(testing: [])))
        defer { window.close() }
        window.contentView?.layoutSubtreeIfNeeded()
        func find(_ view: NSView?) -> NSScrollView? { view as? NSScrollView ?? view?.subviews.lazy.compactMap(find).first }
        let list = try XCTUnwrap(find(window.contentView)), clip = list.contentView
        var end: CGFloat { (list.documentView?.frame.height ?? 0) - clip.bounds.height }
        func settle() async throws {
            var last: CGFloat = -1
            for _ in 0..<60 where last != end || end < 100 { last = end; try await Task.sleep(for: .milliseconds(200)) }
        }
        func scroll(to y: CGFloat) async throws {
            clip.scroll(to: NSPoint(x: 0, y: y))
            list.reflectScrolledClipView(clip)
            try await Task.sleep(for: .milliseconds(200))
        }
        func more() async throws {
            let before = end
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(String(repeating: step, count: 5).utf8))
            try handle.close()
            for _ in 0..<60 where end <= before { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertGreaterThan(end, before)
            try await settle()
        }
        try await settle()
        XCTAssertGreaterThan(clip.bounds.minY, end - 100, "opens at its end")
        try await more()
        XCTAssertGreaterThan(clip.bounds.minY, end - 100, "goes along with it")

        try await scroll(to: end - 500)
        let place = clip.bounds.minY
        try await more()
        try await more()
        XCTAssertEqual(clip.bounds.minY, place, accuracy: 1, "stays where it is read")

        try await scroll(to: end)
        try await more()
        XCTAssertGreaterThan(clip.bounds.minY, end - 100, "goes along again")
    }
}
