import AppKit
import SwiftUI

/// The composer's message field: the system's text view, as tall as its text between `lines`
/// and scrolling inside after that. A SwiftUI `TextField(axis: .vertical)` measured all of its
/// text with NSTextFieldCell on every keystroke, several times over: a pasted page made each
/// key take seconds and the caret couldn't be moved. Here only the lines that fit are laid out
/// to find the height, and typing is the text view's own.
struct PromptEditor: NSViewRepresentable {
    enum Key { case submit, submitAndAdvance, up, down, tab, escape }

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
        context.coordinator.style()
        view.string = text
        return scroll
    }

    func updateNSView(_ scroll: PromptScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let view = coordinator.view else { return }
        view.placeholder = placeholder
        coordinator.style()
        // The composer's news, not typing: history, a picked suggestion, a restored draft.
        if view.string != text, !view.hasMarkedText() {
            view.string = text
            view.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            view.needsDisplay = true
        }
        coordinator.fit()
        coordinator.syncFocus()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PromptScrollView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? nsView.frame.width, height: max(height, context.coordinator.lineHeight * CGFloat(lines.lowerBound)))
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PromptEditor
        weak var view: PromptTextView?
        private var styled: CGFloat = 0

        init(_ parent: PromptEditor) { self.parent = parent }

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
            guard let view, let layout = view.layoutManager, let container = view.textContainer else { return }
            let line = lineHeight
            let cap = line * CGFloat(parent.lines.upperBound)
            layout.ensureLayout(forBoundingRect: NSRect(x: 0, y: 0, width: container.size.width, height: cap + line), in: container)
            let used = layout.usedRect(for: container).height
            let height = min(max(ceil(used), line * CGFloat(parent.lines.lowerBound)), cap)
            guard abs(height - parent.height) > 0.5 else { return }
            // Not while SwiftUI is drawing: the height is state.
            DispatchQueue.main.async { [weak self] in self?.parent.height = height }
        }

        /// Puts the caret in the field when the composer asks for it, and lets it go when it no longer does.
        func syncFocus() {
            guard let view, let window = view.window else { return }
            let isFirst = window.firstResponder === view
            if parent.focused, !isFirst {
                DispatchQueue.main.async { [weak view] in
                    guard let view, view.coordinator?.parent.focused == true, view.window?.firstResponder !== view else { return }
                    view.window?.makeFirstResponder(view)
                }
            } else if !parent.focused, isFirst {
                DispatchQueue.main.async { [weak view] in
                    guard let view, view.coordinator?.parent.focused == false, view.window?.firstResponder === view else { return }
                    view.window?.makeFirstResponder(nil)
                }
            }
        }

        func focusChanged(_ now: Bool) {
            guard parent.focused != now else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.parent.focused != now else { return }
                self.parent.focused = now
            }
        }

        func textDidChange(_ notification: Notification) {
            guard let view else { return }
            parent.text = view.string
            fit()
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            let flags = NSApp.currentEvent?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                // ⇧Return is a new line; Return sends, ⇧⌘Return sends and moves on.
                if flags == .shift { textView.insertNewlineIgnoringFieldEditor(nil); return true }
                return parent.onKey(flags.contains(.command) && flags.contains(.shift) ? .submitAndAdvance : .submit)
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
    var placeholder = "" {
        didSet { if placeholder != oldValue, string.isEmpty { needsDisplay = true } }
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { coordinator?.focusChanged(true) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { coordinator?.focusChanged(false) }
        return resigned
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        coordinator?.syncFocus()
    }

    override func didChangeText() {
        super.didChangeText()
        // The placeholder shows only while the field is empty.
        if string.count <= 1 { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText(), !placeholder.isEmpty else { return }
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
