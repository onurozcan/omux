import AppKit
import SwiftUI
import XCTest
@testable import omux

@MainActor
final class ComposerControlsTests: XCTestCase {
    func testNarrowComposersStackActionsBeforeTheyCoverMenus() {
        // The largest set: the way back from the larger box, dictation and send.
        let actions: CGFloat = 24 + 24 + 30 + 2 * 6
        for width in stride(from: CGFloat(220), through: 650, by: 5) {
            let stacked = ComposerControlsLayout.stackActions(width: width)
            let room = stacked ? width : width - actions - 6
            XCTAssertGreaterThanOrEqual(room, 170)
            if width < 250 { XCTAssertTrue(stacked) }
            if width >= 360 { XCTAssertFalse(stacked) }
        }
    }

    func testLongModelLeavesPermissionMenuOnScreen() {
        _ = NSApplication.shared
        let name = String(repeating: "Model-name-", count: 50)
        for room: CGFloat in [174, 229, 230, 329, 330, 389, 390, 519, 520, 780] {
            let sizing = ComposerControlsLayout(room: room)
            let row = HStack(spacing: 6) {
                Color.clear.frame(width: 24, height: 24)
                ChipLabel(text: name, icon: "sparkle", maxTextWidth: sizing.modelTextWidth)
                    .environment(\.chipCompact, !sizing.showModel)
                ChipLabel(text: "Full access", icon: "lock.shield")
                    .environment(\.chipCompact, !sizing.showDetails)
            }
            .fixedSize()
            let size = NSHostingView(rootView: row).fittingSize
            XCTAssertGreaterThan(size.width, 110)
            XCTAssertLessThanOrEqual(size.width, room, "room = \(room)")
        }
    }

    /// "Switching to Codex…" stayed in the box after Codex was up.
    func testSwitchingAgentsEndsWhenTheNewOneTakesInput() {
        func start(_ rt: TabRuntime, _ screen: [String] = [], starting: Bool = false) -> ComposeBox.Start {
            ComposeBox.start(of: rt, screen: screen, starting: starting)
        }
        // Codex: omux connects to it, types its command, then its input box comes up.
        XCTAssertEqual(start(TabRuntime(provider: .codex, statusState: .working, statusDetail: "Connecting to Codex…"), starting: true), .waiting)
        XCTAssertEqual(start(TabRuntime(provider: .codex, agentConnected: true, agentConnectedAt: Date())), .waiting)
        XCTAssertEqual(start(TabRuntime(provider: .codex, agentConnected: true, agentConnectedAt: Date(), tuiReady: true, statusState: .idle)), .ready)
        XCTAssertEqual(start(TabRuntime(provider: .codex, agentConnected: true, agentConnectedAt: Date()), ["› Ask Codex anything"]), .ready)
        XCTAssertEqual(start(TabRuntime(provider: .codex), ["❯ codex resume"]), .waiting, "a shell prompt that looks like an input box")
        XCTAssertEqual(start(TabRuntime(provider: .codex, agentConnected: true, agentConnectedAt: Date()), ["› 1. Try new model"]), .asks)
        XCTAssertEqual(start(TabRuntime(provider: .codex, statusState: .error, statusDetail: "codex not found")), .failed("codex not found"))
        // Claude Code: its status, or its prompt box when a resumed one never reports.
        let rule = String(repeating: "─", count: 40)
        XCTAssertEqual(start(TabRuntime(provider: .claude)), .waiting)
        XCTAssertEqual(start(TabRuntime(provider: .claude), ["❯ "]), .waiting, "the shell's own prompt")
        XCTAssertEqual(start(TabRuntime(provider: .claude, statusState: .idle)), .ready)
        XCTAssertEqual(start(TabRuntime(provider: .claude), [rule, "❯ ", rule]), .ready)
        XCTAssertEqual(start(TabRuntime(provider: .claude), ["Do you trust this folder?", "❯ 1. Yes"]), .asks)
    }

    func testReturnRunsACommandTypedInFull() {
        func names(_ query: String) -> [String] {
            ComposeBox.commands(["model", "clear", "my-clear", "clear-cache"].map { .init(name: $0, detail: "") }, matching: query).map(\.name)
        }
        XCTAssertEqual(names(""), ["model", "clear", "my-clear", "clear-cache"])
        XCTAssertEqual(names("cle"), ["clear", "my-clear", "clear-cache"])
        XCTAssertEqual(names("my-clear"), ["my-clear"])
        XCTAssertEqual(ComposeBox.commands(["my-clear", "clear"].map { .init(name: $0, detail: "") }, matching: "clear").map(\.name), ["clear", "my-clear"])

        func item(_ id: String, _ insert: String) -> ComposeBox.Suggestion { .init(id: id, title: insert, detail: "", insert: insert) }
        XCTAssertTrue(ComposeBox.completes(item("/compact", "/compact"), token: "/comp"))
        XCTAssertFalse(ComposeBox.completes(item("/compact", "/compact"), token: "/compact"), "nothing left to complete: it is sent")
        XCTAssertFalse(ComposeBox.completes(item("@a/b.swift", "@a/b.swift"), token: "@a/b.swift"))
    }

    func testOnlyTextThatCouldNameAnImageIsSearchedForOne() {
        for text in ["/tmp/shot.png", "see ~/a b/Photo.JPEG now", "/x.tiff", "\"/a b.webp\"", "/a.b.gif"] {
            XCTAssertTrue(ComposeBox.mayNameImage(text), text)
        }
        for text in ["", "/", "shot.png", "/model", "and/or.", "/tmp/file.txt", "/tmp/a.pn", "/tmp/png"] {
            XCTAssertFalse(ComposeBox.mayNameImage(text), text)
        }
    }

    /// After a restart the draft was back and its screenshot wasn't.
    func testADraftKeepsItsFilesOverARestart() throws {
        let id = UUID(), folder = FileManager.default.temporaryDirectory
        let there = folder.appendingPathComponent("omux-draft-\(id).png"), gone = folder.appendingPathComponent("omux-gone-\(id).png")
        try Data([1]).write(to: there)
        defer { try? FileManager.default.removeItem(at: there); ComposeDrafts.attachments[id] = nil; ComposeDrafts.save() }
        ComposeDrafts.attachments[id] = [there, gone]
        ComposeDrafts.save()
        XCTAssertEqual(ComposeDrafts.loadFiles()[id]?.map(\.path), [there.path], "A file that is gone isn't offered again")
        ComposeDrafts.text[id] = "What is wrong here?"
        ComposeDrafts.forget(id)
        XCTAssertNil(ComposeDrafts.loadFiles()[id])
        XCTAssertNil(ComposeDrafts.text[id])
    }

    func testASecondSuggestionTakesThePlaceOfTheFirst() {
        let id = UUID(), prompts = SessionStartView.suggestions.map(\.prompt)
        defer { ComposeDrafts.text[id] = nil; ComposeDrafts.save() }
        SessionStartView.suggest(prompts[0], in: id)
        SessionStartView.suggest(prompts[2], in: id)
        XCTAssertEqual(ComposeDrafts.text[id], prompts[2])
        ComposeDrafts.text[id] = "About the login: "
        SessionStartView.suggest(prompts[1], in: id)
        XCTAssertEqual(ComposeDrafts.text[id], "About the login: \n\n" + prompts[1], "Own words stay")
    }

    func testADraftGivenBackIsAnnounced() {
        var heard = 0
        let listener = ComposeDrafts.changed.sink { heard += 1 }
        ComposeDrafts.version += 1
        XCTAssertEqual(heard, 1)
        listener.cancel()
    }
}
