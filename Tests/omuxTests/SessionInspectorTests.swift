import XCTest
@testable import OmuxCore
@testable import omux

final class SessionInspectorTests: XCTestCase {
    @MainActor
    func testLayoutRestoresByProjectIncludingWidthAndFocus() throws {
        let name = "test.omux.layout.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let state = SessionInspector(defaults: defaults)
        let a = UUID(), b = UUID()
        state.select(a)
        XCTAssertTrue(state.layout.shown(transcript: true, terminalDefault: false))
        XCTAssertFalse(state.layout.shown(transcript: false, terminalDefault: false))
        XCTAssertEqual(state.layout.tab, .changes)
        state.show(.notes)
        state.change { $0.width = 401 }
        state.setFocus(true)
        XCTAssertFalse(state.layout.shown(transcript: true, terminalDefault: true))
        state.select(b)
        XCTAssertFalse(state.layout.focus)
        XCTAssertEqual(state.layout.tab, .changes)
        state.change { $0.width = -100 }
        XCTAssertEqual(state.layout.width, PanelHandle.minWidth)
        state.expanded = true
        state.select(a)
        XCTAssertFalse(state.expanded)
        XCTAssertEqual(state.layout.width, 401)
        XCTAssertTrue(state.layout.focus)
        XCTAssertEqual(state.layout.tab, .notes)
        state.show(.files)
        XCTAssertTrue(state.layout.shown(transcript: true, terminalDefault: false))
        XCTAssertTrue(state.layout.focus)
        let restored = SessionInspector(defaults: defaults)
        restored.select(a)
        XCTAssertEqual(restored.layout, state.layout)
    }

    func testReviewUsesOnlyTheSuccessfulEditsInTheRequestedTurn() throws {
        let blocks: [ChatBlock] = [
            .init(id: 0, kind: .user, text: "Edit"),
            .init(id: 1, kind: .tools, text: "", tools: [
                .init(id: "1", name: "Edit", detail: "", result: "OK", old: "old", new: "new", path: "a/main.swift", line: 4),
                .init(id: "2", name: "Edit", detail: "", result: "OK", unified: "@@ -1,1 +1,2 @@\n A\n+B", path: "b/main.swift"),
                .init(id: "3", name: "Edit", detail: "", result: "OK", new: "more\n", path: "a/main.swift"),
                .init(id: "4", name: "Edit", detail: "", result: "Denied", isError: true, new: "bad", path: "failed")
            ]),
            .init(id: 2, kind: .assistant, text: "Done"),
            .init(id: 3, kind: .user, text: "Next"),
            .init(id: 4, kind: .tools, text: "", tools: [
                .init(id: "5", name: "Write", detail: "", result: "OK", new: "later", path: "b/main.swift")
            ])
        ]
        let tab = UUID()
        let turn = try XCTUnwrap(TurnReview(tabID: tab, startingAt: 0, blocks: blocks))
        XCTAssertEqual(turn.tabID, tab)
        XCTAssertEqual(turn.files.map(\.path), ["a/main.swift", "b/main.swift"])
        XCTAssertEqual(turn.files[0].added, 2)
        XCTAssertEqual(turn.files[0].removed, 1)
        XCTAssertTrue(turn.files[0].patch.contains("-old\n+new"))
        XCTAssertEqual(turn.files[1].patch, "@@ -1,1 +1,2 @@\n A\n+B")
        for id in [-1, 1, 2, 5] { XCTAssertNil(TurnReview(tabID: tab, startingAt: id, blocks: blocks)) }
    }

    @MainActor
    func testDraftContextIsExplicitAndIsolatedBySession() {
        let shelf = PromptShelf()
        let a = UUID(), b = UUID()
        let initial = PromptContext.notes("first")
        let changed = PromptContext.notes("second", selection: true)
        let patch = PromptContext.diff(path: "source.swift", patch: "-a\n+b")
        shelf.add(initial, to: a)
        shelf.add(patch, to: a)
        shelf.add(changed, to: a)
        XCTAssertEqual(shelf.items[a], [changed, patch])
        XCTAssertNil(shelf.items[b])
        shelf.remove(patch, from: a)
        XCTAssertEqual(PromptContext.message("Check this", with: shelf.items[a] ?? []), "Check this\n\nNotes excerpt\nsecond")
        XCTAssertEqual(PromptContext.message("Plain", with: []), "Plain")
        shelf.clear(a)
        XCTAssertNil(shelf.items[a])
        XCTAssertTrue(PromptContext.notes(String(repeating: "a", count: 30000)).body.contains("truncated"))
        XCTAssertEqual(ChangesPanel.patch(Git.parseDiff("@@ -1 +1 @@\n-old\n+new\n")), "@@ -1 +1 @@\n-old\n+new")
    }
}
