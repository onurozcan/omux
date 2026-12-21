import XCTest
@testable import omux
import OmuxCore

final class WorkspaceTests: XCTestCase {
    func testContinueWorkingPrefersLiveSessionsAndLeavesDecisionsInInbox() {
        let archived = UUID(), blocked = UUID(), stopped = UUID(), live = UUID(), another = UUID()
        let list = ProjectSessionList(recent: [archived, blocked, stopped, live, another], archived: [archived],
                                      runtime: [blocked: TabRuntime(statusState: .blocked),
                                                stopped: TabRuntime(exited: true), live: TabRuntime(statusState: .working)])
        XCTAssertEqual(list.sessions, [live, another, stopped])
        XCTAssertEqual(list.visibleCount, 2)
    }

    func testContinueWorkingBoundsPreviewEvenWithOnlyStoppedSessions() {
        let ids = (0..<6).map { _ in UUID() }
        let stopped = Dictionary(uniqueKeysWithValues: ids.map { ($0, TabRuntime(exited: true)) })
        XCTAssertEqual(ProjectSessionList(recent: ids, archived: [], runtime: stopped).visibleCount, 1)
        XCTAssertEqual(ProjectSessionList(recent: ids, archived: [], runtime: [:]).visibleCount, 3)
        XCTAssertEqual(ProjectSessionList(recent: [], archived: [], runtime: [:]).visibleCount, 0)
    }

    func testNotesPreferUncheckedItemsOutsideCodeBlocks() {
        let text = """
        # Launch
        - [x] Already done
        ```markdown
        - [ ] Example
        ```
          - [ ] Review quotas
        * [ ] Test headers
        + [ ] Publish
        - [ ] Later
        """
        XCTAssertEqual(ProjectNoteExcerpt.preview(text), "• Review quotas\n• Test headers\n• Publish")
        XCTAssertEqual(ProjectNoteExcerpt.preview("  Plain notes\n"), "Plain notes")
    }

    func testProjectToolsRespectEachProjectsSavedVisibility() throws {
        let studio = UUID(), api = UUID()
        var layout = WorkspaceLayout()
        XCTAssertEqual(layout.visibleTools(in: studio), [.workflows, .notes, .activity])
        layout.hidden[studio] = [.workflows]
        layout.hidden[api] = [.notes, .activity]
        let restored = try JSONDecoder().decode(WorkspaceLayout.self, from: JSONEncoder().encode(layout))
        XCTAssertEqual(restored.visibleTools(in: studio), [.notes, .activity])
        XCTAssertEqual(restored.visibleTools(in: api), [.workflows])
        layout.hidden[studio] = [.workflows, .notes, .activity]
        XCTAssertTrue(layout.visibleTools(in: studio).isEmpty)
        XCTAssertEqual(layout.visibleTools(in: api), [.workflows])
    }

    func testSavedOverviewOpensAsHome() throws {
        let page = try JSONDecoder().decode(WorkspacePage.self, from: Data(#""Overview""#.utf8))
        XCTAssertEqual(page, .overview)
        XCTAssertEqual(page.title, "Home")
    }

    func testProjectSwitchUsesLastVisitBeforeBackgroundActivity() throws {
        let one = TabItem(name: "One"), two = TabItem(name: "Two"), three = TabItem(name: "Three")
        let project = TabGroup(name: "Studio", tabs: [one, two, three])
        let runtime = [one.id: TabRuntime(lastActivity: Date(), statusState: .blocked)]
        var layout = WorkspaceLayout()
        layout.visit(two.id)
        layout.visit(three.id)
        layout.visit(UUID())
        layout = try JSONDecoder().decode(WorkspaceLayout.self, from: JSONEncoder().encode(layout))
        XCTAssertEqual(layout.lastSession(in: project, selected: two.id, remembered: three.id, runtime: runtime), two.id)
        XCTAssertEqual(layout.lastSession(in: project, selected: UUID(), remembered: three.id, runtime: runtime), three.id)
        layout.toggleArchive(three.id)
        XCTAssertEqual(layout.lastSession(in: project, selected: three.id, remembered: three.id, runtime: runtime), two.id)
        layout.toggleArchive(two.id)
        layout.toggleArchive(one.id)
        XCTAssertNil(layout.lastSession(in: project, selected: nil, remembered: nil, runtime: runtime))
    }

    func testProjectSwitchUsesRecentActivityOnlyWhenVisitHistoryIsMissing() {
        let one = TabItem(name: "One"), two = TabItem(name: "Two")
        let project = TabGroup(name: "Studio", tabs: [one, two])
        let layout = WorkspaceLayout()
        let runtime = [two.id: TabRuntime(lastActivity: Date())]
        XCTAssertEqual(layout.lastSession(in: project, selected: nil, remembered: UUID(), runtime: runtime), two.id)
        XCTAssertEqual(layout.lastSession(in: project, selected: nil, remembered: two.id, runtime: [:]), two.id)
        XCTAssertEqual(layout.lastSession(in: project, selected: nil, remembered: nil, runtime: [:]), one.id)
    }

    #if DEBUG
    @MainActor
    func testProjectSwitchLeavesToolsAndStatsButEmptyProjectShowsHome() {
        let one = TabItem(name: "One"), two = TabItem(name: "Two")
        let project = TabGroup(name: "Studio", tabs: [one, two]), empty = TabGroup(name: "Empty")
        let home = HomeState(), rail = RailState.shared
        let previous = rail.shownGroupID, open = rail.open
        defer { rail.shownGroupID = previous; rail.open = open }
        let store = Store(testing: [project, empty], home: home)
        store.selectedTabID = two.id
        for page in WorkspacePage.allCases {
            store.browse(page, in: empty)
            XCTAssertNil(store.visibleSelection)
            XCTAssertEqual(home.page, page.destination)
            store.switchProject(project)
            XCTAssertEqual(store.visibleSelection, .init(tab: two.id, project: project.id))
        }
        store.showStats = true
        store.switchProject(project)
        XCTAssertFalse(store.showStats)
        XCTAssertNil(store.terminal(ifRunning: two.id))
        store.switchProject(empty)
        XCTAssertEqual(store.workspaceGroup?.id, empty.id)
        XCTAssertNil(store.visibleSelection)
        XCTAssertEqual(home.page, .overview)
        XCTAssertEqual(store.selectedTabID, two.id)
    }
    #endif

    func testProjectDragKeepsPinsAndSurvivesAutomaticReordering() throws {
        var groups = (0..<10).map { TabGroup(name: "Project \($0)") }
        groups[0].pinned = true
        groups[1].pinned = true
        let ids = groups.map(\.id)
        var layout = WorkspaceLayout()
        layout.move(ids[9], onto: ids[0], groups: groups)
        XCTAssertEqual(layout.order, [ids[0], ids[1], ids[9]] + ids[2...8])
        layout.move(ids[1], onto: ids[0], groups: groups)
        let restored = try JSONDecoder().decode(WorkspaceLayout.self, from: JSONEncoder().encode(layout))
        XCTAssertEqual(restored.arranged(groups.reversed()).map(\.id), layout.order)
        groups.removeFirst()
        groups.append(TabGroup(name: "New"))
        layout.prune(groups: groups)
        XCTAssertFalse(layout.order.contains(ids[0]))
        XCTAssertEqual(layout.arranged(groups).last?.name, "New")
        XCTAssertEqual(layout.arranged(groups).first?.id, ids[1])
    }

    func testSessionPinsArchiveAndRecentAreIndependentOfProcessState() {
        var layout = WorkspaceLayout()
        let first = TabItem(name: "Shell"), second = TabItem(name: "Code")
        layout.visit(first.id)
        layout.visit(second.id)
        layout.visit(first.id)
        XCTAssertEqual(layout.recent, [first.id, second.id])
        layout.togglePin(first.id)
        layout.toggleArchive(first.id)
        XCTAssertFalse(layout.pinned.contains(first.id))
        XCTAssertTrue(layout.archived.contains(first.id))
        layout.togglePin(first.id)
        XCTAssertTrue(layout.archived.isEmpty)
        layout.prune(groups: [TabGroup(name: "B", tabs: [second])])
        XCTAssertTrue(layout.pinned.isEmpty)
        XCTAssertEqual(layout.recent, [second.id])
    }

    func testWorkspaceKeepsSavedWidgetChoices() throws {
        var layout = HomeLayout.workspace
        XCTAssertEqual(layout.zones[.top], [.waiting, .working])
        layout.place(.week, in: .left)
        layout.place(.todos, in: nil)
        XCTAssertEqual(HomeLayout.load(try JSONEncoder().encode(layout)), layout)
    }

    func testNotesBecomeUnqueuedThreeAgentPlan() throws {
        let group = TabGroup(name: "Project", directory: "/tmp/workspace")
        let note = "Support shortcuts\nLeave the editor focused after switching."
        let flow = try XCTUnwrap(WorkspacePlan.make(note, in: group))
        XCTAssertEqual(flow.notes, note)
        XCTAssertEqual(flow.project, group.id)
        XCTAssertEqual(flow.root, "/tmp/workspace")
        XCTAssertEqual(flow.layers()?.map(\.count), [1, 1, 1])
        XCTAssertEqual(flow.steps.map(\.agent), [.claude, .codex, .claude])
        XCTAssertTrue(flow.steps.allSatisfy { !$0.readOnly || $0.agent.native })
        XCTAssertTrue(flow.steps.allSatisfy { $0.phase == .backlog && !flow.ready($0, now: .now) })
        XCTAssertTrue(flow.steps[1].isolated)
        XCTAssertFalse(flow.steps[2].isolated)
        XCTAssertTrue(flow.context(flow.steps[0]).contains(note))
    }

    func testMentionsAndFilesKeepTheirMeaning() throws {
        let group = TabGroup(name: "Project", directory: "/tmp")
        let text = "@CODEX check @README.md with @Claude and @Codex"
        let plan = try XCTUnwrap(WorkspacePlan.make(text, in: group))
        XCTAssertEqual(plan.steps.map(\.agent), [.codex, .claude])
        XCTAssertTrue(plan.notes.contains("@README.md"))
        let other = try XCTUnwrap(WorkspacePlan.make("@Gemini @Claude @OpenCode check paths", in: group))
        XCTAssertTrue(other.steps.allSatisfy { !$0.readOnly || $0.agent.native })
        XCTAssertEqual(WorkspacePlan.mentions("name@Claude @codex.swift @Gemini/README"), [])
        let review = try XCTUnwrap(WorkspacePlan.make("/review check files", in: group))
        XCTAssertEqual(review.steps.count, 1)
        XCTAssertTrue(review.steps[0].readOnly)
        XCTAssertFalse(review.steps[0].isolated)
    }

    func testNewTaskNeverCarriesAnOldRunOrAnotherProjectsTemplate() throws {
        let group = TabGroup(name: "Project", directory: "/tmp")
        var template = Flow.starter(project: group.id, root: "/tmp")
        template.steps[0].phase = .queued
        template.steps[0].attachment = "private"
        template.steps[0].output = "old"
        let plan = try XCTUnwrap(WorkspacePlan.make("New brief", in: group, template: template))
        XCTAssertNotEqual(plan.id, template.id)
        XCTAssertEqual(plan.notes, "New brief")
        XCTAssertTrue(plan.steps.allSatisfy { $0.phase == .backlog && $0.output.isEmpty && $0.attachment == nil })
        XCTAssertNil(WorkspacePlan.make("Task", in: TabGroup(name: "Other", directory: "/tmp"), template: template))
    }

    func testCommandsBecomeInstructionsAndNeverStartAJob() throws {
        let group = TabGroup(name: "Local", directory: "/tmp")
        let test = try XCTUnwrap(WorkspacePlan.make("/test login with @Codex", in: group))
        XCTAssertEqual(test.steps.count, 1)
        XCTAssertTrue(test.steps[0].prompt.contains("Run the relevant tests"))
        XCTAssertFalse(test.steps[0].prompt.contains("/test"))
        XCTAssertTrue(test.steps[0].isolated)
        XCTAssertEqual(test.steps[0].phase, .backlog)
        let review = try XCTUnwrap(WorkspacePlan.make(" /REVIEW\nthis patch", in: group))
        XCTAssertEqual(review.name, "this patch")
        XCTAssertTrue(review.steps[0].readOnly)
        XCTAssertTrue(review.steps[0].prompt.contains("Review"))
        XCTAssertEqual(WorkspacePlan.make("/plan Show tabs", in: group)?.notes, "Show tabs")
        XCTAssertNil(WorkspacePlan.make("/review  ", in: group))
        XCTAssertEqual(WorkspacePlan.make("/tests/spec.swift", in: group)?.notes, "/tests/spec.swift")
    }

    func testBulkQueueAndPausePreserveRunningAndCompletedSteps() {
        let phases: [FlowPhase] = [.queued, .backlog, .running, .review, .done, .failed]
        let steps = phases.map { FlowStep(name: "Task", prompt: "Check", phase: $0) }
        let original = Flow(name: "Plan", project: UUID(), root: "/tmp", steps: steps)
        var flow = original
        flow.steps[0].name = "New name"
        XCTAssertTrue(flow.sameExecution(as: original))
        flow.setQueued(true)
        XCTAssertFalse(flow.sameExecution(as: original))
        XCTAssertEqual(flow.steps.map(\.phase), [.queued, .queued, .running, .review, .done, .failed])
        flow.setQueued(false)
        XCTAssertEqual(flow.steps.map(\.phase), [.backlog, .backlog, .running, .review, .done, .failed])
    }

    func testBriefingIsBoundedAndRequiresAnExplicitRun() throws {
        let group = TabGroup(name: "Work", directory: "/tmp")
        let flow = try XCTUnwrap(WorkspacePlan.briefing(in: group, scope: "Work", updates: [String(repeating: "a", count: 14000)]))
        XCTAssertEqual(flow.steps[0].phase, .backlog)
        XCTAssertEqual(flow.steps[0].attachment?.count, 12000)
        XCTAssertTrue(flow.steps[0].readOnly)
        XCTAssertFalse(flow.steps[0].isolated)
    }

    func testNoLocalPlanForRemoteOrMissingDirectory() {
        var remote = TabGroup(name: "Remote", directory: "/tmp")
        remote.host = "remote"
        XCTAssertNil(WorkspacePlan.make("hello", in: remote))
        XCTAssertNil(WorkspacePlan.make("hello", in: TabGroup(name: "Missing")))
        remote.host = nil
        XCTAssertNil(WorkspacePlan.make(" \n ", in: remote))
    }

    @MainActor func testLiveOutputIsBoundedAndClearedByTask() {
        let output = FlowOutput(), first = UUID(), second = UUID()
        output.append(Data(repeating: 1, count: 20_000), to: first)
        output.append(Data([9]), to: first)
        output.append(Data([4]), to: second)
        XCTAssertEqual(output.buffers[first]?.count, 16_384)
        XCTAssertEqual(output.buffers[first]?.last, 9)
        output.finish(first)
        XCTAssertNil(output.buffers[first])
        XCTAssertEqual(output.buffers[second], Data([4]))
    }
}
