import XCTest
@testable import OmuxCore
@testable import omux

final class SessionInspectorTests: XCTestCase {
    @MainActor
    func testLayoutRestoresByProjectIncludingWidthAndFocus() throws {
        let name = "test.omux.layout"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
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
            ]),
            // As Gemini names them, one done and one on its way.
            .init(id: 5, kind: .user, text: "And"),
            .init(id: 6, kind: .tools, text: "", tools: [
                .init(id: "6", name: "edit", detail: "", result: "Done", old: "1", new: "2", path: "c.swift"),
                .init(id: "7", name: "edit", detail: "", new: "3", path: "d.swift")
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
        XCTAssertEqual(TurnReview(tabID: tab, startingAt: 5, blocks: blocks)?.files.map(\.path), ["c.swift"])
        for id in [-1, 1, 2, 7] { XCTAssertNil(TurnReview(tabID: tab, startingAt: id, blocks: blocks)) }
    }

    /// An edit names a whole passage. What it leaves as it was isn't removed and added.
    func testReviewShowsWhatAnEditReallyChanges() throws {
        let passage = (1...20).map { "line \($0)" }
        func text(_ change: [Int: String]) -> String { passage.enumerated().map { change[$0 + 1] ?? $1 }.joined(separator: "\n") }
        let turn = try XCTUnwrap(TurnReview(tabID: UUID(), startingAt: 0, blocks: [
            .init(id: 0, kind: .user, text: "Edit"),
            .init(id: 1, kind: .tools, text: "", tools: [
                .init(id: "1", name: "Edit", detail: "", result: "OK", old: text([:]), new: text([5: "five", 12: "twelve"]), path: "a.swift", line: 40)
            ])
        ]))
        XCTAssertEqual(turn.files[0].added, 2)
        XCTAssertEqual(turn.files[0].removed, 2)
        XCTAssertEqual(turn.files[0].patch, [
            "@@ line 40 @@", "@@ … @@", " line 3", " line 4", "-line 5", "+five", " line 6", " line 7",
            "@@ … @@", " line 10", " line 11", "-line 12", "+twelve", " line 13", " line 14", "@@ … @@"
        ].joined(separator: "\n"))
    }

    /// A file from Windows ends its lines with two characters, which Swift takes for one: an edit in
    /// it was a single line, and Codex's changes to it counted for nothing and stood far apart.
    func testReviewShowsTheLinesOfAWindowsFile() throws {
        let turn = try XCTUnwrap(TurnReview(tabID: UUID(), startingAt: 0, blocks: [
            .init(id: 0, kind: .user, text: "Edit"),
            .init(id: 1, kind: .tools, text: "", tools: [
                .init(id: "1", name: "Edit", detail: "", result: "OK", old: "one\r\ntwo\r\nsix\r\n", new: "one\r\nTwo\r\nThree\r\nsix\r\n", path: "a.bat"),
                .init(id: "2", name: "Edit", detail: "", result: "OK", unified: "@@ -1,2 +1,3 @@\r\n one\r\n-two\r\n+Two\r\n+Three\r\n", path: "b.bat")
            ])
        ]))
        XCTAssertEqual(turn.files.map { [$0.added, $0.removed] }, [[2, 1], [2, 1]])
        XCTAssertEqual(turn.files.map(\.patch), ["@@ edit @@\n one\n-two\n+Two\n+Three\n six", "@@ -1,2 +1,3 @@\n one\n-two\n+Two\n+Three\n"])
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
