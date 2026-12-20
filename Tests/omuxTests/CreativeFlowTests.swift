import XCTest
import AVFoundation
@testable import omux

final class CreativeFlowTests: XCTestCase {
    private func project() throws -> Flow {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return Flow(name: "River", project: UUID(), root: url.path)
    }

    func testCreativePlansAreEditableAndRespectExplicitProviderChoices() throws {
        let group = TabGroup(name: "Project", directory: "/tmp")
        let brief = "A 30-second vertical short drama in 8 episodes"
        let drama = try XCTUnwrap(WorkspacePlan.make("/plan " + brief, in: group))
        XCTAssertEqual(drama.notes, brief)
        XCTAssertEqual(drama.steps.first(where: { $0.node == .loop })?.count, 8)
        XCTAssertEqual(CreativeTemplate.drama.count(in: "30-episode show"), 30)
        XCTAssertEqual(CreativeTemplate.social.count(in: "12 daily posts"), 12)
        XCTAssertEqual(CreativeTemplate.drama.count(in: "14 bölümlük dizi"), 14)
        XCTAssertNil(CreativeTemplate.suggest(for: "Implement marketing campaign API"))
        XCTAssertEqual(WorkspacePlan.make("Marketing workflow", in: group)?.steps.first?.node, .writing)
        XCTAssertEqual(WorkspacePlan.make(brief, in: group, agents: [.codex])?.steps.count, 1)
        XCTAssertEqual(WorkspacePlan.make("/review " + brief, in: group)?.steps.first?.node, .agent)
    }

    func testEveryTemplateCanRunInOrderAndSurvivesExport() throws {
        for template in CreativeTemplate.allCases {
            let plan = template.plan(count: 3)
            var f = try plan.build(brief: template.example, project: UUID(), root: "/tmp", writer: .codex)
            XCTAssertNotNil(f.layers())
            XCTAssertTrue(f.steps.allSatisfy { $0.phase == .backlog && !$0.prompt.isEmpty && $0.useAgentTools != true })
            XCTAssertTrue(f.steps.contains { $0.node == .approval })
            XCTAssertEqual(f.steps.contains { $0.runsAgent }, template != .teaser)
            f.setQueued(true)
            for i in f.steps.indices {
                let step = f.steps[i]
                let count = f.itemCount(step)
                if step.node == .collect { XCTAssertEqual(count, 1) }
                for item in 0..<count {
                    XCTAssertTrue(f.ready(f.steps[i], now: Date()), step.name)
                    let file = step.node.control ? nil : "Outputs/\(i)-\(item).\(step.node.suffix)"
                    f.steps[i].finish(.init(ok: true, text: "OK", artifact: file, total: count))
                }
                if step.node == .approval { f.steps[i].decide(approve: true, feedback: "") }
                XCTAssertTrue(f.steps[i].releasesChildren)
            }
            if template == .drama {
                let voice = try XCTUnwrap(f.steps.first { $0.node == .voice })
                let video = try XCTUnwrap(f.steps.first { $0.node == .video })
                XCTAssertEqual(f.itemCount(video), 3)
                XCTAssertEqual(f.inputFiles(voice, index: 1).first, "Outputs/5-1.md")
                XCTAssertEqual(f.inputFiles(video, index: 2), ["Outputs/7-2.png", "Outputs/8-2.aiff", "Outputs/9-0.wav"])
            }
            let clean = try XCTUnwrap(f.template(project: UUID(), root: "/tmp/another"))
            XCTAssertEqual(clean.steps.map(\.node), f.steps.map(\.node))
            XCTAssertTrue(clean.steps.allSatisfy { $0.files.isEmpty && $0.phase == .backlog && $0.path == nil })
        }
    }

    func testPlannerUsesIsolatedCLIAndCannotQueueOrGrantTools() throws {
        let project = try project()
        let fake = URL(fileURLWithPath: project.root).appendingPathComponent("codex")
        let command = #"""
        #!/bin/sh
        test "$PWD" != "$PATH" && test "$1" = exec && test "$2" = --skip-git-repo-check && test "$4" = read-only || exit 9
        /usr/bin/grep -q 'My custom story' || exit 8
        echo '~~~json'
        echo '{"title":"My plan","root":"/","steps":[{"name":"Cover","instructions":"New issue","kind":"Image","dependsOn":[],"phase":"Queued","useAgentTools":true,"references":["/private"]}]}'
        echo '~~~'
        """#
        try command.write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
        let result = try FlowBlueprint.design("My custom story", with: .codex, searchPath: project.root)
        let flow = try result.build(brief: "Test", project: project.project, root: project.root, writer: .claude)
        XCTAssertEqual(flow.root, project.root)
        XCTAssertEqual(flow.steps.first?.phase, .backlog)
        XCTAssertEqual(flow.steps.first?.runsAgent, false)
        XCTAssertNil(flow.steps.first?.references)
        XCTAssertThrowsError(try FlowBlueprint.decode("Unable to plan"))
        XCTAssertThrowsError(try FlowBlueprint.design("Test", with: .gemini, searchPath: project.root))
    }

    func testPlannerRejectsUnsupportedAndBrokenGraphs() throws {
        typealias Node = FlowBlueprint.Node
        let start = Node(name: "Loop", kind: .loop, instructions: "Post", dependsOn: [], iterations: 2)
        for bad in [
            Node(name: "Run", kind: .agent, instructions: "Run", dependsOn: []),
            Node(name: "Loop", kind: .loop, instructions: "Post", dependsOn: [], iterations: 101),
            Node(name: "Write", kind: .writing, instructions: "Draft", dependsOn: [0]),
            Node(name: "Write", kind: .writing, instructions: "Draft", dependsOn: [3]),
            Node(name: "Write", kind: .writing, instructions: "Draft", dependsOn: [1, 1]),
            Node(name: "Write", kind: .writing, instructions: "Draft", dependsOn: [1, 2])
        ] {
            let plan = FlowBlueprint(title: "Draft", steps: [start, start, bad])
            XCTAssertThrowsError(try plan.build(brief: "", project: UUID(), root: "/tmp", writer: .claude))
        }
    }

    func testGateNeedsExplicitApprovalAndRerunsInvalidateIt() throws {
        var f = try project()
        var draft = FlowKind.writing.step()
        draft.phase = .review
        var gate = FlowKind.approval.step()
        gate.after = [draft.id]
        var clip = FlowKind.video.step()
        clip.after = [gate.id]
        f.steps = [draft, gate, clip]
        f.setQueued(true)
        XCTAssertTrue(f.ready(f.steps[1], now: Date()))
        f.steps[1].finish(FlowResult(ok: true, text: "Check"))
        XCTAssertFalse(f.ready(f.steps[2], now: Date()))
        XCTAssertTrue(f.waitingReason(f.steps[2], busy: [])?.contains("Approval") == true)
        XCTAssertNotNil(f.moveCard(gate.id, to: .done))
        f.steps[1].decide(approve: false, feedback: "Redo title")
        XCTAssertFalse(f.ready(f.steps[2], now: Date()))
        f.steps[1].decide(approve: true, feedback: "")
        XCTAssertEqual(f.steps[1].phase, .failed)
        f.steps[1].enqueue()
        f.steps[1].finish(FlowResult(ok: true, text: "Check again"))
        f.steps[1].decide(approve: true, feedback: "Looks good")
        XCTAssertTrue(f.ready(f.steps[2], now: Date()))
        let prior = f
        f.steps[0].enqueue()
        XCTAssertEqual(f.invalidatedApprovals(since: prior), [1])
    }

    func testLoopPreservesPartialProgressAcrossPauseRetryAndRelaunch() throws {
        var f = try project()
        var loop = FlowKind.loop.step()
        loop.iterations = 30
        var script = FlowKind.writing.step()
        script.after = [loop.id]
        var check = FlowKind.approval.step()
        check.after = [script.id]
        var voice = FlowKind.voice.step()
        voice.after = [check.id]
        var bundle = FlowKind.collect.step()
        bundle.after = [voice.id]
        f.steps = [loop, script, check, voice, bundle]
        XCTAssertEqual(f.itemCount(voice), 30)
        XCTAssertEqual(f.itemCount(bundle), 1)
        f.steps[1].phase = .running
        f.setQueued(false)
        f.steps[1].finish(.init(ok: true, text: "First", artifact: "Outputs/one.md", total: 30))
        XCTAssertEqual(f.steps[1].phase, .backlog)
        f.setQueued(true)
        f.steps[1].finish(.init(ok: false, text: "Interrupted"))
        f = try JSONDecoder().decode(Flow.self, from: JSONEncoder().encode(f))
        f.steps[1].enqueue()
        f.steps[1].finish(.init(ok: true, text: "Second", artifact: "Outputs/two.md", total: 30))
        XCTAssertEqual(f.steps[1].phase, .queued)
        XCTAssertEqual(f.inputFiles(voice, index: 1), ["Outputs/two.md"])
        XCTAssertEqual(f.inputFiles(check, index: nil).count, 2)
        let copy = try XCTUnwrap(f.template(project: UUID(), root: "/tmp"))
        XCTAssertEqual(copy.steps[0].count, 30)
        XCTAssertTrue(copy.steps.allSatisfy { $0.files.isEmpty && $0.phase == .backlog })
        XCTAssertEqual(copy.steps[2].node, .approval)
        XCTAssertEqual(copy.itemCount(copy.steps[3]), 30)
    }

    func testReferencesCannotEscapeOrOverwriteProject() throws {
        let flow = try project(), lib = FlowLibrary(root: flow.root)
        let file = URL(fileURLWithPath: flow.root).appendingPathComponent("Brand.txt")
        try "A brand".write(to: file, atomically: true, encoding: .utf8)
        let one = try lib.add(file), two = try lib.add(file)
        XCTAssertNotEqual(one, two)
        XCTAssertEqual(lib.list().count, 2)
        XCTAssertThrowsError(try lib.existing("References/../Brand.txt"))
        let link = lib.directory.appendingPathComponent("References/link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertThrowsError(try lib.existing("References/link.txt"))
        XCTAssertEqual(lib.list().count, 2)
        try FileManager.default.createSymbolicLink(at: lib.directory.appendingPathComponent("Outputs"), withDestinationURL: file.deletingLastPathComponent())
        XCTAssertThrowsError(try lib.destination(for: FlowKind.video.step(), item: 1))
    }

    func testWritingUsesItemSpecificInputsAndRealFiles() async throws {
        var f = try project()
        let fake = URL(fileURLWithPath: f.root).appendingPathComponent("codex")
        try "#!/bin/sh\n/bin/cat\n".write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
        var loop = FlowKind.loop.step()
        loop.prompt = "Scene"
        loop.iterations = 2
        var draft = FlowKind.writing.step()
        draft.after = [loop.id]
        draft.prompt = "Write {{item}} of {{total}}."
        f.steps = [loop, draft]
        for i in 1...2 {
            let result = await CreativeRunner.run(f.steps[1], flow: f, in: f.root, searchPath: f.root)
            XCTAssertTrue(result.ok, result.text)
            XCTAssertTrue(result.text.contains("Write Scene \(i) of 2."))
            f.steps[1].finish(result)
        }
        XCTAssertEqual(f.steps[1].phase, .review)
        XCTAssertEqual(FlowLibrary(root: f.root).list().count, 2)
        var picture = FlowKind.image.step()
        picture.useAgentTools = true
        let result = await CreativeRunner.run(picture, flow: f, in: f.root, searchPath: f.root)
        XCTAssertFalse(result.ok, "A text response alone cannot be marked as generated media.")
    }

    func testLocalProductionCreatesDecodableMediaAndMixedClip() async throws {
        let flow = try project(), lib = FlowLibrary(root: flow.root)
        var inputs = [String]()
        for kind in [FlowKind.image, .voice, .music, .video] {
            var step = kind.step()
            step.prompt = kind == .video ? "RIVER\nStay a little longer.\n---\nThe evening edition" : "The river at sunset"
            step.duration = 2
            if kind == .video {
                guard ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"].contains(where: FileManager.default.isExecutableFile)
                    else { throw XCTSkip("Local video needs FFmpeg") }
                step.references = inputs
            }
            let result = await CreativeRunner.run(step, flow: flow, in: flow.root)
            let file = try XCTUnwrap(result.artifact, result.text)
            let actual = try lib.existing(file)
            if kind == .video {
                let tracks = try await AVURLAsset(url: actual).loadTracks(withMediaType: .audio)
                XCTAssertEqual(tracks.count, 1)
            }
            inputs.append(file)
        }
        XCTAssertEqual(lib.list().count, 4)
    }
}
