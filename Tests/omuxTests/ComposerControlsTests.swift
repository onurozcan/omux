import AppKit
import SwiftUI
import XCTest
@testable import omux

@MainActor
final class ComposerControlsTests: XCTestCase {
    func testNarrowComposersStackActionsBeforeTheyCoverMenus() {
        for workspace in [true, false] {
            // The largest action set includes Stop while the agent is running.
            let actions: CGFloat = workspace ? 22 + 26 + 24 + 24 + 30 + 4 * 6 : 26 + 24 + 26 + 2 * 6
            for width in stride(from: CGFloat(220), through: 650, by: 5) {
                let stacked = ComposerControlsLayout.stackActions(width: width, workspace: workspace)
                let room = stacked ? width : width - actions - 6
                XCTAssertGreaterThanOrEqual(room, 170)
                if width < 250 { XCTAssertTrue(stacked) }
                if width >= 360 { XCTAssertFalse(stacked) }
            }
        }
    }

    func testLongModelLeavesPermissionMenuOnScreen() {
        _ = NSApplication.shared
        let name = String(repeating: "Model-name-", count: 50)
        for workspace in [true, false] {
            for room: CGFloat in [174, 229, 230, 329, 330, 389, 390, 519, 520, 780] {
                let sizing = ComposerControlsLayout(room: room, workspace: workspace)
                let row = HStack(spacing: 6) {
                    if workspace { Color.clear.frame(width: 22, height: 24) }
                    Color.clear.frame(width: 24, height: 24)
                    ChipLabel(text: name, icon: "sparkle", maxTextWidth: sizing.modelTextWidth)
                        .environment(\.chipCompact, !sizing.showModel)
                    if !workspace {
                        ChipLabel(text: "X-high effort", icon: "dial.medium")
                            .environment(\.chipCompact, !sizing.showDetails)
                    }
                    ChipLabel(text: "Full access", icon: "lock.shield")
                        .environment(\.chipCompact, !sizing.showDetails)
                    if sizing.showHint { Color.clear.frame(width: 158, height: 20) }
                }
                .environment(\.composeStyle, workspace ? "review" : "")
                .fixedSize()
                let size = NSHostingView(rootView: row).fittingSize
                XCTAssertGreaterThan(size.width, 110)
                XCTAssertLessThanOrEqual(size.width, room, "workspace = \(workspace), room = \(room)")
            }
        }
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
        XCTAssertTrue(ComposeBox.completes(item("plan:@claude", "@claude"), token: "@claude"), "a workflow choice is made, not sent")
    }

    func testOnlyTextThatCouldNameAnImageIsSearchedForOne() {
        for text in ["/tmp/shot.png", "see ~/a b/Photo.JPEG now", "/x.tiff", "\"/a b.webp\"", "/a.b.gif"] {
            XCTAssertTrue(ComposeBox.mayNameImage(text), text)
        }
        for text in ["", "/", "shot.png", "/model", "and/or.", "/tmp/file.txt", "/tmp/a.pn", "/tmp/png"] {
            XCTAssertFalse(ComposeBox.mayNameImage(text), text)
        }
    }

    func testADraftGivenBackIsAnnounced() {
        var heard = 0
        let listener = ComposeDrafts.changed.sink { heard += 1 }
        ComposeDrafts.version += 1
        XCTAssertEqual(heard, 1)
        listener.cancel()
    }
}
