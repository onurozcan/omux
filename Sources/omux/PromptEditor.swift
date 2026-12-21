import AppKit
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
    let fontSize: CGFloat
    let lines: ClosedRange<Int>
    /// A key the composer may take: true when it did, and the text view leaves it alone.
    let onKey: (Key) -> Bool

    static let lineSpacing: CGFloat = 3

    @State private var height: CGFloat = 0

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
        context.coordinator.update(self)
    }

    static func dismantleNSView(_ scroll: PromptScrollView, coordinator: Coordinator) {
        scroll.onLayout = nil
        coordinator.detach()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PromptScrollView, context: Context) -> CGSize? {
        let line = context.coordinator.lineHeight
        let visible = min(max(height, line * CGFloat(lines.lowerBound)), line * CGFloat(lines.upperBound))
        return CGSize(width: proposal.width ?? nsView.frame.width, height: visible)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PromptEditor
        weak var view: PromptTextView?
        private var styled: CGFloat = 0
        private let undo = UndoManager()
        private var syncedText = ""
        private var pendingHeight: CGFloat?
        private var reportingFocus = false
        private var applyingFocus = false

        init(_ parent: PromptEditor) { self.parent = parent }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func detach() {
            view?.delegate = nil
            view?.coordinator = nil
            view?.ownerID = nil
            view = nil
            undo.removeAllActions()
        }

        func update(_ editor: PromptEditor) {
            let resize = parent.lines != editor.lines || styled != editor.fontSize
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
                undo.removeAllActions()
                let caret = NSRange(location: view.textStorage?.length ?? 0, length: 0)
                view.setSelectedRange(caret)
                if view.window != nil { view.scrollRangeToVisible(caret) }
                view.needsDisplay = true
                fit()
            } else if resize { fit() }
        }

        var font: NSFont { .systemFont(ofSize: parent.fontSize) }
        var lineHeight: CGFloat {
            (view?.layoutManager?.defaultLineHeight(for: font) ?? ceil(font.ascender - font.descender + font.leading)) + PromptEditor.lineSpacing
        }

        func style() {
            guard let view, styled != parent.fontSize else { return }
            styled = parent.fontSize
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

        /// The height for the text, up to `lines`: what lies below the last line that fits is never laid out.
        func fit() {
            guard let view, let layout = view.layoutManager, let container = view.textContainer,
                  container.size.width > 0 else { return }
            let line = lineHeight
            let cap = line * CGFloat(parent.lines.upperBound)
            layout.ensureLayout(forBoundingRect: NSRect(x: 0, y: 0, width: container.size.width, height: cap + line), in: container)
            let used = layout.usedRect(for: container).height
            let height = min(max(ceil(used), line * CGFloat(parent.lines.lowerBound)), cap)
            // Coalesce edits and resizes that happen during the same layout pass.
            if pendingHeight != nil { pendingHeight = height; return }
            guard abs(height - parent.height) > 0.5 else { return }
            pendingHeight = height
            DispatchQueue.main.async { [weak self] in
                guard let self, self.view != nil, let height = self.pendingHeight else { return }
                self.pendingHeight = nil
                if abs(height - self.parent.height) > 0.5 { self.parent.height = height }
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
            publishText()
            fit()
        }

        func publishText() {
            guard let view, view.ownerID == parent.tabID, !view.hasMarkedText() else { return }
            let text = view.string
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
        composing = hasMarkedText()
        defer { composing = false }
        if !handleReturn(event) { super.keyDown(with: event) }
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
            .font: font ?? .systemFont(ofSize: 13), .foregroundColor: NSColor.placeholderTextColor, .paragraphStyle: paragraph,
        ]
        NSAttributedString(string: placeholder, attributes: attributes)
            .draw(with: NSRect(origin: textContainerOrigin, size: NSSize(width: bounds.width, height: bounds.height)),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}
