import AppKit
import SwiftUI
import XCTest
@testable import omux

@MainActor
final class PromptEditorTests: XCTestCase {
    private final class Draft {
        let id = UUID()
        var text = ""
        var focused = false
        var keys: [PromptEditor.Key] = []
    }

    private func editor(_ draft: Draft) -> PromptEditor {
        PromptEditor(tabID: draft.id,
                     text: Binding(get: { draft.text }, set: { draft.text = $0 }),
                     focused: Binding(get: { draft.focused }, set: { draft.focused = $0 }),
                     placeholder: "Write a message", lines: 2...10) { key in
            draft.keys.append(key)
            return true
        }
    }

    func testReturnAndKeypadEnterIgnoreOnlyIncidentalFlags() {
        for code: UInt16 in [36, 76] {
            for noise: NSEvent.ModifierFlags in [[], .capsLock, .numericPad, [.capsLock, .numericPad]] {
                func action(_ flags: NSEvent.ModifierFlags) -> PromptTextView.ReturnAction? {
                    PromptTextView.returnAction(keyCode: code, flags: flags.union(noise), marked: false, repeated: false)
                }
                XCTAssertEqual(action([]), .send(.submit))
                XCTAssertEqual(action(.command), .send(.submit))
                XCTAssertEqual(action(.shift), .newline)
                XCTAssertEqual(action([.command, .shift]), .send(.submitAndAdvance))
                for extra: NSEvent.ModifierFlags in [.option, .control, .function, .help] {
                    XCTAssertNil(action(extra))
                    XCTAssertNil(action([.shift, extra]))
                    XCTAssertNil(action([.command, .shift, extra]))
                }
            }
        }
        XCTAssertNil(PromptTextView.returnAction(keyCode: 0, flags: .command, marked: false, repeated: false))
    }

    func testMarkedTextAndKeyRepeatNeverSend() {
        for flags: NSEvent.ModifierFlags in [[], .shift, .command, [.shift, .command]] {
            let marked = PromptTextView.returnAction(keyCode: 36, flags: flags, marked: true, repeated: false)
            XCTAssertEqual(marked, flags.contains(.command) ? .consume : nil)
            let repeated = PromptTextView.returnAction(keyCode: 36, flags: flags, marked: false, repeated: true)
            XCTAssertEqual(repeated, flags == .shift ? .newline : .consume)
        }
    }

    private func attach(_ draft: Draft) -> (PromptEditor.Coordinator, PromptTextView) {
        _ = NSApplication.shared
        let editor = self.editor(draft)
        let coordinator = editor.makeCoordinator()
        let view = PromptTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
        view.ownerID = draft.id
        view.isRichText = false
        view.allowsUndo = true
        view.delegate = coordinator
        view.coordinator = coordinator
        coordinator.view = view
        coordinator.update(editor)
        return (coordinator, view)
    }

    func testSendRequiresTheRightEditorButAllowsSpaceOnSendButton() throws {
        let draft = Draft(), other = UUID()
        let (coordinator, view) = attach(draft)
        defer { coordinator.detach() }
        XCTAssertEqual(view.accessibilityLabel(), "Write a message")
        XCTAssertEqual(view.accessibilityPlaceholderValue(), "Write a message")
        func canSubmit(_ code: UInt16, foreground: UUID, editor: PromptTextView?) throws -> Bool {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, characters: code == 49 ? " " : "\r",
                charactersIgnoringModifiers: code == 49 ? " " : "\r", isARepeat: false, keyCode: code))
            return ComposeBox.canSubmit(tabID: draft.id, foreground: foreground, editor: editor, event: event)
        }
        for code: UInt16 in [36, 76] {
            XCTAssertTrue(try canSubmit(code, foreground: draft.id, editor: view))
            XCTAssertFalse(try canSubmit(code, foreground: draft.id, editor: nil))
            XCTAssertFalse(try canSubmit(code, foreground: other, editor: view))
            view.ownerID = other
            XCTAssertFalse(try canSubmit(code, foreground: draft.id, editor: view))
            view.ownerID = draft.id
        }
        XCTAssertTrue(try canSubmit(49, foreground: draft.id, editor: nil))
        XCTAssertFalse(try canSubmit(49, foreground: other, editor: nil))
    }

    /// Typed with the conversation in front, a letter went nowhere.
    func testALetterTypedInTheConversationGoesOnInTheBox() throws {
        let draft = Draft()
        draft.text = "Fix the login"
        let (coordinator, view) = attach(draft)
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { coordinator.detach(); window.close() }
        PromptShelf.shared.typed.send((draft.id, "a"))
        XCTAssertEqual(draft.text, "Fix the login", "A box that isn't there takes nothing")
        window.contentView = view
        window.makeFirstResponder(nil)
        PromptShelf.shared.typed.send((UUID(), "a"))
        PromptShelf.shared.typed.send((draft.id, "words"))
        XCTAssertFalse(window.firstResponder === view, "Another session's letter, and what isn't one")

        for letter in ["!", "?"] { PromptShelf.shared.typed.send((draft.id, letter)) }
        XCTAssertEqual(draft.text, "Fix the login!?")
        XCTAssertEqual(view.string, draft.text)
        XCTAssertTrue(window.firstResponder === view)
        XCTAssertTrue(try XCTUnwrap(coordinator.undoManager(for: view)).canUndo)

        window.makeFirstResponder(nil)
        view.setSelectedRange(NSRange(location: 0, length: 3))
        PromptShelf.shared.typed.send((draft.id, "@"))
        XCTAssertEqual(draft.text, "Fix@ the login!?")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 4, length: 0))
    }

    func testHistoryAndTabChangesResetUndoAndKeepDraftsSeparate() throws {
        let first = Draft(), second = Draft()
        first.text = String(repeating: "A long draft with emoji 📝\n", count: 250)
        let (coordinator, view) = attach(first)
        defer { coordinator.detach() }
        XCTAssertEqual(view.selectedRange().location, first.text.utf16.count)
        view.setSelectedRange(NSRange(location: 8, length: 0))
        coordinator.update(editor(first))
        XCTAssertEqual(view.selectedRange().location, 8, "A session update should not move the caret")

        let undo = try XCTUnwrap(coordinator.undoManager(for: view))
        undo.registerUndo(withTarget: view) { _ in }
        XCTAssertTrue(undo.canUndo)
        first.text = "History"
        coordinator.update(editor(first))
        XCTAssertFalse(undo.canUndo)
        XCTAssertEqual(view.string, "History")

        undo.registerUndo(withTarget: view) { _ in }
        second.text = first.text
        coordinator.update(editor(second))
        XCTAssertEqual(view.ownerID, second.id)
        XCTAssertFalse(undo.canUndo, "Equal drafts still need independent undo histories")
        view.string = "Second draft"
        coordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: view))
        XCTAssertEqual(first.text, "History")
        XCTAssertEqual(second.text, "Second draft")
        coordinator.detach()
        XCTAssertNil(view.ownerID)
        view.string = "Late callback"
        coordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: view))
        XCTAssertEqual(second.text, "Second draft")
    }

    func testOnlyFocusedPhysicalReturnDispatchesToComposer() throws {
        let draft = Draft()
        draft.text = "First line"
        let (coordinator, view) = attach(draft)
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { coordinator.detach(); window.close() }
        window.contentView = view
        XCTAssertTrue(window.makeFirstResponder(view))
        func key(_ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, characters: "\r",
                                           charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        }
        XCTAssertFalse(coordinator.textView(view, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        view.keyDown(with: try key([.shift, .capsLock]))
        XCTAssertEqual(view.string, "First line\n")
        XCTAssertTrue(draft.keys.isEmpty)
        XCTAssertTrue(view.performKeyEquivalent(with: try key([.command, .shift, .capsLock])))
        view.keyDown(with: try key([]))
        XCTAssertEqual(draft.keys, [.submitAndAdvance, .submit])
        XCTAssertTrue(window.makeFirstResponder(nil))
        _ = view.performKeyEquivalent(with: try key(.command))
        XCTAssertEqual(draft.keys, [.submitAndAdvance, .submit])
    }

    func testAHeldEscapeCountsOnce() throws {
        let draft = Draft()
        let (coordinator, view) = attach(draft)
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { coordinator.detach(); window.close() }
        window.contentView = view
        XCTAssertTrue(window.makeFirstResponder(view))
        for held in [false, true, true] {
            view.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                              windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                                              charactersIgnoringModifiers: "\u{1b}", isARepeat: held, keyCode: 53)))
        }
        XCTAssertEqual(draft.keys, [.escape])
    }

    func testDeferredFocusFollowsTheLastResponderAndDoesNotStealFocus() async {
        let draft = Draft()
        let (coordinator, view) = attach(draft)
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { coordinator.detach(); window.close() }
        let other = NSTextView(frame: view.frame)
        window.contentView?.addSubview(view)
        window.contentView?.addSubview(other)
        func settle() async {
            // One turn to apply a request, another to report the actual responder.
            for _ in 0..<2 {
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                    DispatchQueue.main.async { done.resume() }
                }
            }
        }
        XCTAssertTrue(window.makeFirstResponder(view))
        XCTAssertTrue(window.makeFirstResponder(other))
        await settle()
        XCTAssertFalse(draft.focused)

        draft.focused = true
        coordinator.syncFocus()
        XCTAssertTrue(window.makeFirstResponder(nil))
        await settle()
        XCTAssertFalse(window.firstResponder === view)
        XCTAssertFalse(draft.focused)

        draft.focused = true
        coordinator.syncFocus()
        await settle()
        XCTAssertTrue(window.firstResponder === view)
        XCTAssertTrue(draft.focused)
    }

    func testCompositionStaysInTheTextViewUntilCommitted() {
        let draft = Draft()
        let (coordinator, view) = attach(draft)
        defer { coordinator.detach() }
        view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0),
                           replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(view.hasMarkedText())
        coordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: view))
        coordinator.update(editor(draft))
        XCTAssertEqual(view.string, "に")
        XCTAssertEqual(draft.text, "")
        view.unmarkText()
        XCTAssertEqual(draft.text, "に")
        XCTAssertTrue(draft.keys.isEmpty)
    }

    /// A saved draft used to open two lines tall and jump to its height a frame later.
    func testADraftHasItsHeightBeforeItIsOnScreen() throws {
        let long = String(repeating: "words that wrap at the edge of the field ", count: 9)
        for text in ["", "one line", (1...6).map { "line \($0)" }.joined(separator: "\n"), "ends with a new line\n\n", long,
                     String(repeating: "past the tallest field\n", count: 400)] {
            let draft = Draft()
            draft.text = text
            let host = NSHostingView(rootView: editor(draft).frame(width: 420))
            let opened = host.fittingSize.height
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 400), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            XCTAssertEqual(host.fittingSize.height, opened, accuracy: 0.5, "\(text.prefix(20))")
            // As tall as the text the view itself laid out, within two to ten lines.
            func find(_ view: NSView) -> PromptTextView? { view as? PromptTextView ?? view.subviews.lazy.compactMap(find).first }
            let view = try XCTUnwrap(find(host)), layout = try XCTUnwrap(view.layoutManager), container = try XCTUnwrap(view.textContainer)
            layout.ensureLayout(for: container)
            let line = layout.defaultLineHeight(for: .systemFont(ofSize: 14)) + PromptEditor.lineSpacing
            XCTAssertEqual(opened, min(max(ceil(layout.usedRect(for: container).height), 2 * line), 10 * line), accuracy: 1, "\(text.prefix(20))")
        }
    }
}
