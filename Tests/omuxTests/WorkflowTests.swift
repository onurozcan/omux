import XCTest
@testable import omux
import OmuxCore

final class WorkflowTests: XCTestCase {
    @MainActor
    func testRemovingAWorkflowKeepsOtherSelectionsAndFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Workflows.json")
        let hub = FlowHub(file: file), home = HomeState()
        let first = Flow.starter(project: UUID(), root: folder.path)
        let next = Flow.starter(project: first.project, root: first.root)
        let other = Flow.starter(project: UUID(), root: first.root)
        hub.flows = [first, next, other]
        hub.selected = next.id
        hub.selectedStep = next.steps[0].id
        home.workflow = [first.project: first.id, other.project: other.id]
        home.step = other.steps[0].id
        let editor = hub.binding(for: first)
        let output = folder.appendingPathComponent("output.txt")
        try "saved".write(to: output, atomically: true, encoding: .utf8)

        hub.remove(first.id, home: home)
        editor.wrappedValue.name = "Late edit"
        XCTAssertEqual(hub.selected, next.id)
        XCTAssertEqual(hub.selectedStep, next.steps[0].id)
        XCTAssertEqual(home.workflow, [other.project: other.id])
        XCTAssertEqual(home.step, other.steps[0].id)
        XCTAssertEqual(hub.flows, [next, other])
        XCTAssertEqual(FlowHub(file: file).flows, [next, other])
        XCTAssertEqual(try String(contentsOf: output, encoding: .utf8), "saved")
    }

    @MainActor
    func testRemovalChecksCurrentTasksAndClearsOnlyRemovedSelection() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let hub = FlowHub(file: folder.appendingPathComponent("Workflows.json")), home = HomeState()
        let flow = Flow.starter(project: UUID(), root: folder.path)
        let fallback = Flow(name: "Next", project: flow.project, root: flow.root)
        hub.add(fallback)
        hub.add(flow)
        hub.selectedStep = flow.steps[1].id
        home.workflow[flow.project] = flow.id
        home.step = hub.selectedStep
        XCTAssertTrue(flow.canRemove)
        for phase in [FlowPhase.queued, .running] {
            hub.edit(flow.steps[1].id) { $0.phase = phase }
            hub.remove(flow.id, home: home)
            XCTAssertEqual(hub.flows.map(\.id), [fallback.id, flow.id])
            XCTAssertEqual(hub.selected, flow.id)
            XCTAssertEqual(home.step, flow.steps[1].id)
        }
        hub.edit(flow.steps[1].id) { $0.phase = .done }
        hub.remove(flow.id, home: home)
        XCTAssertEqual(hub.selected, fallback.id)
        XCTAssertNil(hub.selectedStep)
        XCTAssertNil(home.workflow[flow.project])
        XCTAssertNil(home.step)
        hub.remove(fallback.id, home: home)
        XCTAssertTrue(hub.flows.isEmpty)
        XCTAssertNil(hub.selected)
    }

    func testDAG() {
        var f = Flow.starter(project: UUID(), root: "/tmp")
        XCTAssertEqual(f.layers()?.map(\.count), [1,1,2])
        f.steps[0].after = [f.steps[3].id]
        XCTAssertNil(f.layers())
        XCTAssertNil(f.template(project: UUID(), root: "/tmp"))
        f.steps[0].after = [UUID()]
        XCTAssertNil(f.layers())
    }
    func testScheduleAndFailure() {
        var f = Flow.starter(project: UUID(), root: "/tmp")
        let now = Date()
        f.steps[1].phase = .queued
        f.steps[0].phase = .failed
        XCTAssertFalse(f.ready(f.steps[1], now: now))
        f.steps[0].phase = .review
        f.steps[1].date = now.addingTimeInterval(10)
        XCTAssertFalse(f.ready(f.steps[1], now: now))
        XCTAssertTrue(f.ready(f.steps[1], now: now.addingTimeInterval(11)))
        f.steps[0].output = "Prior findings"
        XCTAssertTrue(f.context(f.steps[1]).contains("Prior findings"))
    }
    func testTemplate() throws {
        var f = Flow.starter(project: UUID(), root: "/private")
        f.steps[0].path = "/private"
        f.steps[0].output = "secret"
        f.steps[0].phase = .queued
        f.steps[0].date = Date()
        let clean = try XCTUnwrap(f.template(project: UUID(), root: ""))
        XCTAssertNotEqual(clean.steps[0].id, f.steps[0].id)
        XCTAssertEqual(clean.steps[1].after, [clean.steps[0].id])
        XCTAssertEqual(clean.steps[0].phase, .backlog)
        XCTAssertNil(clean.steps[0].path)
        XCTAssertNil(clean.steps[0].date)
        XCTAssertEqual(clean.steps[0].output, "")
        XCTAssertEqual(try JSONDecoder().decode(Flow.self, from: JSONEncoder().encode(clean)), clean)
    }
    func testProviders() {
        for agent in FlowAgent.allCases {
            let args = agent.arguments(model: "model", readOnly: false, prompt: "hello world")
            XCTAssertEqual(args.first, agent.rawValue.lowercased())
            XCTAssertTrue(args.contains("model"))
            XCTAssertEqual(args.contains("hello world"), !agent.native)
        }
        XCTAssertTrue(FlowAgent.codex.arguments(model: "", readOnly: true, prompt: "").contains("read-only"))
        XCTAssertTrue(FlowAgent.claude.arguments(model: "", readOnly: true, prompt: "").contains("Read,Grep,Glob"))
    }
    func testSummaryAndCost() {
        let s = FlowStep(name: "demo", prompt: "", output: "OMUX SUMMARY: ok", inputCount: 100)
        XCTAssertEqual(s.summary, "ok")
        XCTAssertEqual(s.cost(input: 4, outputRate: 0), 0.0001, accuracy: 0.000001)
    }
    func testFailureLeadsWithItsReason() {
        // What Codex prints when it is out of usage: the prompt echoed, start-up logs, the reason last.
        let printed = "Finish with OMUX SUMMARY followed by a short summary of results.\n2026-12-18T09:41:29Z ERROR rmcp::transport::worker: worker quit\nhook: SessionStart\nERROR: You've hit your usage limit.\nERROR: You've hit your usage limit.\n\n"
        let text = FlowRunner.failure(status: 1, error: printed, out: "")
        XCTAssertTrue(text.hasPrefix("Exit 1: ERROR: You've hit your usage limit.\n\n"), text)
        XCTAssertTrue(text.contains("rmcp::transport"))
        XCTAssertEqual(FlowStep(name: "demo", prompt: "", phase: .failed, output: text).summary, "Exit 1: ERROR: You've hit your usage limit.")
        // No line that names an error: the result's last line, else the last thing said.
        XCTAssertTrue(FlowRunner.failure(status: 1, error: "warning: slow start\n", out: "Credit balance is too low\n").hasPrefix("Exit 1: Credit balance is too low\n\n"))
        XCTAssertTrue(FlowRunner.failure(status: 7, error: "test-error\n", out: "").hasPrefix("Exit 7: test-error\n\n"))
        XCTAssertTrue(FlowRunner.failure(status: 2, error: "", out: "").hasPrefix("Exit 2\n\n"))
        XCTAssertTrue(FlowRunner.failure(status: 0, error: "", out: " \n").hasPrefix("Exit 0: the command printed no result\n\n"))
    }
    func testRecoverAndOverlap() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let repo = tmp.appendingPathComponent("repo")
        try fm.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        func git(_ args: String...) throws {
            let r = Git.run(args, in: repo.path)
            XCTAssertTrue(r.ok, r.message)
        }
        try git("init", "-q")
        try git("config", "user.name", "Test")
        try git("config", "user.email", "test@example.invalid")
        let file = repo.appendingPathComponent("sample")
        try "base\n".write(to: file, atomically: true, encoding: .utf8)
        try git("add", "sample")
        try git("commit", "-qm", "initial")
        let base = Git.run(["rev-parse","HEAD"], in: repo.path).message
        try "saved\n".write(to: file, atomically: true, encoding: .utf8)
        let ref = FlowTools.checkpoint(repo.path)
        XCTAssertTrue(ref.ok, ref.text)
        try "current\n".write(to: file, atomically: true, encoding: .utf8)
        let recovery = FlowTools.restore(ref.text, in: repo.path)
        XCTAssertTrue(recovery.ok, recovery.text)
        XCTAssertEqual(try String(contentsOfFile: recovery.text + "/sample", encoding: .utf8), "saved\n")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "current\n")
        let warnings = FlowTools.overlaps([.init(name: "one", dir: repo.path, base: base), .init(name: "two", dir: recovery.text, base: base)])
        XCTAssertEqual(warnings.count, 1)
        XCTAssertTrue(warnings.first?.contains("sample") == true)
    }
}

extension WorkflowTests {
    func testInlineReview() {
        XCTAssertEqual(FlowTools.findings("- File.swift:31 — Missing validation")["File.swift:31"], "File.swift:31 — Missing validation")
    }
    func testRunnerHandoffAndFailure() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        for name in ["codex", "claude", "opencode", "gemini"] {
            let file = tmp.appendingPathComponent(name)
            let script = name == "claude" ? "echo test-error >&2; exit 7" : name == "codex" ? "/bin/cat" : "echo \"$@\""
            try ("#!/bin/sh\n" + script + "\n").write(to: file, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        }
        var f = Flow.starter(project: UUID(), root: tmp.path)
        f.steps[0].output = "Reference $(exit 99)"
        for agent in FlowAgent.allCases {
            var s = f.steps[1]
            s.agent = agent
            let r = FlowRunner.run(s, input: f.context(s), in: tmp.path, searchPath: tmp.path)
            XCTAssertEqual(r.ok, agent != .claude)
            XCTAssertTrue(r.text.contains(agent == .claude ? "test-error" : "Reference $(exit 99)"), r.text)
        }
    }
}

extension WorkflowTests {
    func testCanvasFitsAndCentersTeam() throws {
        let flow = Flow.starter(project: UUID(), root: "/tmp")
        let layers = try XCTUnwrap(flow.layers())
        for width in [450, 698, 885, 1200] {
            let graph = FlowGraph(layers: layers, viewport: CGSize(width: width, height: 620))
            XCTAssertEqual(graph.points.count, 4)
            if width >= 698 { XCTAssertEqual(graph.size.width, CGFloat(width)) }
            for point in graph.points.values {
                XCTAssertGreaterThanOrEqual(point.x - graph.cardWidth / 2, 15)
                XCTAssertLessThanOrEqual(point.x + graph.cardWidth / 2, graph.size.width - 15)
            }
            let first = try XCTUnwrap(graph.points[flow.steps[0].id])
            let last = try XCTUnwrap(graph.points[flow.steps[3].id])
            XCTAssertEqual(first.x + last.x, graph.size.width, accuracy: 0.01)
            XCTAssertEqual(first.y, 310)
        }
    }
}

extension WorkflowTests {
    func testCanvasLinksAndPositionsSurviveReopen() throws {
        var f = Flow.starter(project: UUID(), root: "/tmp")
        let a = f.steps[0].id, b = f.steps[1].id
        XCTAssertNotNil(f.connect(b, to: a, enabled: true))
        XCTAssertEqual(f.steps[0].after, [])
        XCTAssertNil(f.connect(a, to: b, enabled: false))
        XCTAssertNil(f.connect(b, to: a, enabled: true))
        let graph = FlowGraph(layers: try XCTUnwrap(f.layers()), viewport: CGSize(width: 700, height: 600))
        f.steps[0].position = graph.shifted(a, moving: a, by: CGSize(width: 850, height: 72))
        let restored = try JSONDecoder().decode(Flow.self, from: JSONEncoder().encode(f))
        XCTAssertEqual(restored, f)
        let next = FlowGraph(layers: try XCTUnwrap(restored.layers()), viewport: CGSize(width: 700, height: 600))
        XCTAssertEqual(next.points[a], f.steps[0].position)
        XCTAssertGreaterThan(next.size.width, 850)
        f.steps[0].phase = .queued
        XCTAssertNotNil(f.connect(b, to: a, enabled: false))
    }

    func testBoardOrderAndTransitions() {
        var f = Flow.starter(project: UUID(), root: "/tmp")
        let a = f.steps[0].id, b = f.steps[1].id
        XCTAssertNil(f.moveCard(b, to: .backlog, before: a))
        XCTAssertEqual(f.steps.first?.id, b)
        XCTAssertNil(f.moveCard(b, to: .running))
        XCTAssertEqual(f.step(b)?.phase, .queued)
        XCTAssertFalse(f.ready(f.step(b)!, now: Date()))
        XCTAssertNotNil(f.moveCard(b, to: .done))
        XCTAssertNil(f.moveCard(b, to: .backlog))
        f.steps[0].phase = .running
        XCTAssertNotNil(f.moveCard(a, to: .backlog))
        f.steps[0].phase = .review
        XCTAssertNil(f.moveCard(a, to: .done))
        XCTAssertNil(f.moveCard(a, to: .review))
    }
}

extension WorkflowTests {
    func testDropHitTesting() {
        XCTAssertNil(Flow.dropTarget(CGPoint(x: -1, y: 88), width: 156))
        XCTAssertEqual(Flow.dropTarget(CGPoint(x: 34, y: 60), width: 156)?.row, 0)
        XCTAssertEqual(Flow.dropTarget(CGPoint(x: 175, y: 150), width: 156)?.phase, .queued)
        XCTAssertEqual(Flow.dropTarget(CGPoint(x: 175, y: 150), width: 156)?.row, 1)
        XCTAssertNil(Flow.dropTarget(CGPoint(x: 1111, y: 88), width: 156))
    }
}

extension WorkflowTests {
    func testCameraTransformAndFitNegativeSpace() throws {
        var camera = GraphCamera()
        camera.pan = CGSize(width: -83, height: 47)
        let anchor = CGPoint(x: 500, y: 200)
        let world = camera.world(anchor)
        camera.zoom(1.5, at: anchor)
        XCTAssertEqual(camera.screen(world), anchor)
        var f = Flow.starter(project: UUID(), root: "/tmp")
        f.steps[0].position = CGPoint(x: -1050, y: -440)
        let viewport = CGSize(width: 620, height: 420)
        let graph = FlowGraph(layers: try XCTUnwrap(f.layers()), viewport: viewport)
        camera.fit(graph, viewport: viewport)
        for point in graph.points.values {
            XCTAssertTrue(CGRect(origin: .zero, size: viewport).contains(camera.screen(point)))
        }
    }

    func testUndoRedoDoesNotReplayExecution() throws {
        let f = Flow.starter(project: UUID(), root: "/tmp")
        var edited = f
        edited.steps[0].position = CGPoint(x: 88, y: 99)
        var history = FlowHistoryStack()
        history.record(f, edited)
        XCTAssertEqual(history.restore(edited, redo: false), f)
        history.record(edited, f)
        XCTAssertEqual(history.restore(f, redo: true), edited)
        history.record(f, edited)
        var queued = edited
        queued.steps[0].phase = .queued
        history.record(edited, queued)
        XCTAssertNil(history.restore(queued, redo: false))
    }

    func testVisibleWaitingReasons() {
        var f = Flow.starter(project: UUID(), root: "/tmp")
        f.steps[1].phase = .queued
        XCTAssertEqual(f.waitingReason(f.steps[1], busy: []), "Waiting for Architect")
        f.steps[0].phase = .failed
        XCTAssertEqual(f.waitingReason(f.steps[1], busy: []), "Retry Architect")
        f.steps[0].phase = .done
        f.steps[1].isolated = false
        XCTAssertEqual(f.waitingReason(f.steps[1], busy: ["/tmp"]), "Workspace in use")
        f.steps[1].date = .distantFuture
        XCTAssertTrue(f.waitingReason(f.steps[1], busy: [])!.hasPrefix("Scheduled"))
    }
}

extension WorkflowTests {
    func testLiveOutputBeforeCompletion() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "echo running; read answer; echo finished"]
        let pipe = Pipe()
        p.standardInput = pipe
        let result = ChildProcess.run(p, timeout: 4) { chunk in
            if String(decoding: chunk, as: UTF8.self).contains("running") {
                try? pipe.fileHandleForWriting.write(contentsOf: Data("ok\n".utf8))
            }
        }
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(String(decoding: result.out, as: UTF8.self), "running\nfinished\n")
    }
}
