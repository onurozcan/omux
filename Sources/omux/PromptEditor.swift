import AppKit
import Combine
import SwiftUI

/// The composer's message field: the system's text view, as tall as its text between `lines`
/// and scrolling inside after that. A SwiftUI `TextField(axis: .vertical)` measured all of its
/// text with NSTextFieldCell on every keystroke, several times over: a pasted page made each
/// key take seconds and the caret couldn't be moved. Here only the lines that fit are laid out
/// to find the height, and typing is the text view's own.
struct PromptEditor: NSViewRepresentable {
    enum Key: Equatable { case submit, submitAndAdvance, up, down, tab, escape }

    let tabID: UUID
    @Binding var text: String
    @Binding var focused: Bool
    let placeholder: String
    let lines: ClosedRange<Int>
    /// A key the composer may take: true when it did, and the text view leaves it alone.
    let onKey: (Key) -> Bool

    static let lineSpacing: CGFloat = 3

    /// Counts the times the text took another height: each asks SwiftUI for the size again.
    @State private var resized = 0

    /// Changes the box's height in one short movement, or at once with Reduce Motion on.
    @MainActor static func resizing(_ change: () -> Void) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { change() }
        else { withAnimation(.easeOut(duration: 0.13), change) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> PromptScrollView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        // Only the lines the height asks about get laid out, not a pasted page below them.
        layout.allowsNonContiguousLayout = true
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)

        let view = PromptTextView(frame: .zero, textContainer: container)
        view.ownerID = tabID
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainerInset = .zero
        view.drawsBackground = false
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        // A prompt often holds code: quotes, dashes and words stay as typed.
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.delegate = context.coordinator
        view.coordinator = context.coordinator

        let scroll = PromptScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = view
        scroll.onLayout = { [weak coordinator = context.coordinator] in coordinator?.fit() }
        context.coordinator.view = view
        context.coordinator.update(self)
        return scroll
    }

    func updateNSView(_ scroll: PromptScrollView, context: Context) {
        _ = resized
        context.coordinator.update(self)
    }

    static func dismantleNSView(_ scroll: PromptScrollView, coordinator: Coordinator) {
        scroll.onLayout = nil
        coordinator.detach()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PromptScrollView, context: Context) -> CGSize? {
        _ = resized
        let width = proposal.width ?? nsView.frame.width
        return CGSize(width: width, height: context.coordinator.place(at: width))
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PromptEditor
        weak var view: PromptTextView?
        private var styled = false
        private let undo = UndoManager()
        private var syncedText = ""
        /// The height the text takes, for each width it was worked out for. SwiftUI asks about a few
        /// widths in every pass, the same ones again in the next: remembering only the last one laid
        /// the text out from scratch each time the conversation moved on.
        private var measured: [CGFloat: CGFloat] = [:]
        /// The height the field was last given.
        private var placed: CGFloat = 0
        private var placedWidth: CGFloat = 0
        private var fitting = false
        private var reportingFocus = false
        private var applyingFocus = false
        private var letters: AnyCancellable?

        init(_ parent: PromptEditor) {
            self.parent = parent
            super.init()
            letters = PromptShelf.shared.typed.sink { [weak self] id, letter in self?.type(letter, in: id) }
        }

        /// Goes on with a letter typed elsewhere, at the caret; more than one was never typed. The
        /// keyboard comes along at once, for the next letter to follow it here; what was selected
        /// stays, it was out of the user's mind.
        private func type(_ letter: String, in id: UUID) {
            guard letter.count == 1, let view, view.ownerID == id, view.window?.makeFirstResponder(view) == true else { return }
            view.setSelectedRange(NSRange(location: NSMaxRange(view.selectedRange()), length: 0))
            view.insertText(letter, replacementRange: view.selectedRange())
        }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func detach() {
            view?.delegate = nil
            view?.coordinator = nil
            view?.ownerID = nil
            view = nil
            undo.removeAllActions()
        }

        func update(_ editor: PromptEditor) {
            let resize = parent.lines != editor.lines || !styled
            if resize { measured = [:]; line = nil }
            guard let view else { return }
            let changedTab = view.ownerID != editor.tabID
            if changedTab {
                // Normally .id(tabID) creates a new editor. Never carry a
                // selection, marked text or undo history through a reuse.
                view.ownerID = nil
                if view.hasMarkedText() {
                    view.inputContext?.discardMarkedText()
                    view.unmarkText()
                }
                view.ownerID = editor.tabID
            }
            parent = editor
            view.placeholder = editor.placeholder
            defer { syncFocus() }
            guard !view.hasMarkedText() else { return }
            style()
            // Keep the last value handed to SwiftUI. Live session updates should
            // not bridge the text storage or remeasure an unchanged draft.
            if changedTab || syncedText != editor.text {
                syncedText = editor.text
                view.breakUndoCoalescing()
                view.string = syncedText
                measured = [:]
                undo.removeAllActions()
                let caret = NSRange(location: view.textStorage?.length ?? 0, length: 0)
                view.setSelectedRange(caret)
                if view.window != nil { view.scrollRangeToVisible(caret) }
                view.needsDisplay = true
                fit()
            } else if resize { fit() }
        }

        let font = NSFont.systemFont(ofSize: 14)
        var lineHeight: CGFloat {
            if let line { return line }
            guard let layout = view?.layoutManager else { return ceil(font.ascender - font.descender + font.leading) + PromptEditor.lineSpacing }
            let height = layout.defaultLineHeight(for: font) + PromptEditor.lineSpacing
            line = height
            return height
        }
        private var line: CGFloat?

        func style() {
            guard let view, !styled else { return }
            styled = true
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = PromptEditor.lineSpacing
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
            view.font = font
            view.textColor = .labelColor
            view.defaultParagraphStyle = paragraph
            view.typingAttributes = attributes
            if let storage = view.textStorage, storage.length > 0 {
                storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
            }
        }

        /// The height for the text at `width`, up to `lines`: what lies below the last line that
        /// fits is never laid out.
        func height(at width: CGFloat) -> CGFloat {
            let line = lineHeight
            let low = line * CGFloat(parent.lines.lowerBound), cap = line * CGFloat(parent.lines.upperBound)
            guard width.isFinite, width > 1 else { return measured[placedWidth] ?? low }
            let key = (width * 2).rounded() / 2
            if let height = measured[key] { return height }
            var used: CGFloat = 0
            if let view, let layout = view.layoutManager, let container = view.textContainer {
                if abs(container.size.width - width) < 0.5 {
                    layout.ensureLayout(forBoundingRect: NSRect(x: 0, y: 0, width: width, height: cap + line), in: container)
                    used = layout.usedRect(for: container).height
                } else {
                    // Asked before the field has this width, as when it first opens. A draft
                    // measured only once it was on screen showed two lines, then jumped.
                    used = Self.height(of: view.string, attributes: view.typingAttributes, width: width, cap: cap + line)
                }
            }
            let height = min(max(ceil(used), low), cap)
            // A window being resized asks for a new width at every step.
            if measured.count > 16 { measured = [:] }
            measured[key] = height
            return height
        }

        /// The height SwiftUI gives the field.
        func place(at width: CGFloat) -> CGFloat {
            placed = height(at: width)
            if width.isFinite, width > 1 { placedWidth = (width * 2).rounded() / 2 }
            return placed
        }

        /// A text's height at a width no text view has, laid out as the field would.
        private static func height(of text: String, attributes: [NSAttributedString.Key: Any], width: CGFloat, cap: CGFloat) -> CGFloat {
            // More than fits in the tallest field, however narrow its letters.
            let storage = NSTextStorage(string: String(text.prefix(12_000)), attributes: attributes)
            let layout = NSLayoutManager()
            layout.allowsNonContiguousLayout = true
            storage.addLayoutManager(layout)
            let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            layout.ensureLayout(forBoundingRect: NSRect(x: 0, y: 0, width: width, height: cap), in: container)
            return layout.usedRect(for: container).height
        }

        /// The text's height now, at the width the field has; nil before it has one.
        private var fitted: CGFloat? {
            guard let width = view?.textContainer?.size.width, width > 1 else { return nil }
            return height(at: width)
        }

        /// Asks for another size when the text no longer takes the one the field has. Once per
        /// pass, after it: this can be called while SwiftUI lays the box out.
        func fit() {
            guard !fitting, let height = fitted, abs(height - placed) > 0.5 else { return }
            fitting = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.fitting = false
                guard let height = self.fitted, abs(height - self.placed) > 0.5 else { return }
                self.parent.resized += 1
            }
        }

        /// Puts the caret in the field when the composer asks for it, and lets it go when it no longer does.
        func syncFocus() {
            guard !reportingFocus, !applyingFocus, let view, let window = view.window,
                  parent.focused != (window.firstResponder === view) else { return }
            applyingFocus = true
            DispatchQueue.main.async { [weak self, weak window, weak previous = window.firstResponder, owner = parent.tabID] in
                guard let self else { return }
                self.applyingFocus = false
                guard !self.reportingFocus, let view = self.view, let window, view.window === window else { return }
                guard view.ownerID == owner else { self.syncFocus(); return }
                // A click or a tab change can move focus while a request is queued.
                guard window.firstResponder === previous else { self.focusChanged(); return }
                if self.parent.focused != (window.firstResponder === view) {
                    window.makeFirstResponder(self.parent.focused ? view : nil)
                }
            }
        }

        func focusChanged() {
            guard !reportingFocus else { return }
            reportingFocus = true
            DispatchQueue.main.async { [weak self, owner = parent.tabID] in
                guard let self else { return }
                self.reportingFocus = false
                guard let view = self.view, let window = view.window else { return }
                guard view.ownerID == owner else { self.syncFocus(); return }
                let focused = window.firstResponder === view
                if self.parent.focused != focused { self.parent.focused = focused }
            }
        }

        func textDidChange(_ notification: Notification) {
            guard let view, (notification.object as? NSTextView) === view else { return }
            measured = [:]
            guard let height = fitted, abs(height - placed) > 0.5 else { publishText(); return }
            PromptEditor.resizing {
                publishText()
                parent.resized += 1
            }
        }

        func publishText() {
            guard let view, view.ownerID == parent.tabID, !view.hasMarkedText() else { return }
            var text = view.string
            // The text view's own storage, read a character at a time through Objective-C: every
            // comparison and search below it would be, on each key, until it is copied once.
            text.makeContiguousUTF8()
            guard syncedText != text else { return }
            syncedText = text
            parent.text = text
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard let view, view === textView, view.ownerID == parent.tabID, !view.hasMarkedText(), !view.composing,
                  view.window?.firstResponder === view else { return false }
            switch selector {
            case #selector(NSResponder.moveUp(_:)):
                return parent.onKey(.up)
            case #selector(NSResponder.moveDown(_:)):
                return parent.onKey(.down)
            case #selector(NSResponder.insertTab(_:)):
                if parent.onKey(.tab) { return true }
                textView.window?.selectNextKeyView(nil)
                return true
            case #selector(NSResponder.insertBacktab(_:)):
                textView.window?.selectPreviousKeyView(nil)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                return parent.onKey(.escape)
            default:
                return false
            }
        }
    }
}

/// Lays the text out again when the composer's width changes, so its height follows.
final class PromptScrollView: NSScrollView {
    var onLayout: (() -> Void)?
    private var laidOutWidth: CGFloat = -1

    override func layout() {
        super.layout()
        // While the box grows the text is scrolled by what doesn't fit yet, and the last step
        // left a fraction of a pixel of it.
        if let documentView, documentView.frame.height <= contentSize.height + 0.5, contentView.bounds.origin.y != 0 {
            contentView.scroll(to: .zero)
            reflectScrolledClipView(contentView)
        }
        guard abs(contentSize.width - laidOutWidth) > 0.5 else { return }
        laidOutWidth = contentSize.width
        onLayout?()
    }
}

/// The text view with its placeholder, telling the composer when it takes or leaves the keyboard.
final class PromptTextView: NSTextView {
    weak var coordinator: PromptEditor.Coordinator?
    var ownerID: UUID?
    private(set) var composing = false
    private var wasEmpty = true
    var placeholder = "" {
        didSet {
            guard placeholder != oldValue else { return }
            setAccessibilityLabel(placeholder)
            setAccessibilityPlaceholderValue(placeholder)
            if textStorage?.length == 0 { needsDisplay = true }
        }
    }

    enum ReturnAction: Equatable { case newline, send(PromptEditor.Key), consume }

    /// Only a physical Return or keypad Enter can send. Other sources of
    /// insertNewline (input methods, dictation and text bindings) stay in AppKit.
    static func returnAction(keyCode: UInt16, flags: NSEvent.ModifierFlags, marked: Bool, repeated: Bool) -> ReturnAction? {
        guard keyCode == 36 || keyCode == 76 else { return nil }
        let modifiers = flags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad])
        if marked { return modifiers.contains(.command) ? .consume : nil }
        if modifiers == .shift { return .newline }
        guard modifiers.isEmpty || modifiers == .command || modifiers == [.command, .shift] else { return nil }
        if repeated { return .consume }
        return .send(modifiers.contains(.shift) ? .submitAndAdvance : .submit)
    }

    private func handleReturn(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, window?.firstResponder === self,
              let coordinator, coordinator.view === self, ownerID == coordinator.parent.tabID,
              let action = Self.returnAction(keyCode: event.keyCode, flags: event.modifierFlags,
                                             marked: composing || hasMarkedText(), repeated: event.isARepeat) else { return false }
        switch action {
        case .newline: insertNewlineIgnoringFieldEditor(nil); return true
        case .send(let key): return coordinator.parent.onKey(key)
        case .consume: return true
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Command shortcuts can reach the window's menu before keyDown.
        if event.modifierFlags.contains(.command), handleReturn(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        // The Escape that closed the search or the suggestions, held a little longer, must not go
        // on to stop the agent.
        if event.keyCode == 53, event.isARepeat { return }
        composing = hasMarkedText()
        defer { composing = false }
        if !handleReturn(event) { super.keyDown(with: event) }
    }

    /// Pasted or dropped.
    override func readSelection(from board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        if let text = board.string(forType: .string) { PastedText.remember(text) }
        return super.readSelection(from: board, type: type)
    }

    override func unmarkText() {
        let marked = hasMarkedText()
        super.unmarkText()
        if marked { coordinator?.publishText() }
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { coordinator?.focusChanged() }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { coordinator?.focusChanged() }
        return resigned
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        coordinator?.syncFocus()
    }

    override func didChangeText() {
        super.didChangeText()
        // The placeholder shows only while the field is empty.
        let empty = textStorage?.length == 0
        if wasEmpty != empty { needsDisplay = true }
        wasEmpty = empty
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard textStorage?.length == 0, !hasMarkedText(), !placeholder.isEmpty else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = PromptEditor.lineSpacing
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? .systemFont(ofSize: 13), .foregroundColor: NSColor(WorkspaceStyle.faint), .paragraphStyle: paragraph,
        ]
        NSAttributedString(string: placeholder, attributes: attributes)
            .draw(with: NSRect(origin: textContainerOrigin, size: NSSize(width: bounds.width, height: bounds.height)),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}
