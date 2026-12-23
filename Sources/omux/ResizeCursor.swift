import AppKit
import SwiftUI

extension View {
    /// The resize cursor over a divider between two panes. A cursor pushed once on hover is lost
    /// as soon as the terminal or web page beside the divider sets its own; this one is set
    /// again on every move over the divider. Clicks and drags go through to the view under it.
    func resizeCursor(_ cursor: NSCursor) -> some View {
        overlay(ResizeCursorArea(cursor: cursor))
    }
}

private struct ResizeCursorArea: NSViewRepresentable {
    let cursor: NSCursor

    func makeNSView(context: Context) -> ResizeCursorView { ResizeCursorView(cursor: cursor) }
    func updateNSView(_ view: ResizeCursorView, context: Context) { view.cursor = cursor }
}

final class ResizeCursorView: NSView {
    var cursor: NSCursor
    private var inside = false

    init(cursor: NSCursor) {
        self.cursor = cursor
        super.init(frame: .zero)
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved, .cursorUpdate],
                                       owner: self))
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func cursorUpdate(with event: NSEvent) { cursor.set() }
    override func mouseMoved(with event: NSEvent) { cursor.set() }
    override func mouseEntered(with event: NSEvent) {
        inside = true
        cursor.set()
    }
    override func mouseExited(with event: NSEvent) { leave() }

    // The divider can go away under the pointer, and then no exit is reported.
    override func viewWillMove(toWindow window: NSWindow?) {
        super.viewWillMove(toWindow: window)
        if window == nil { leave() }
    }

    private func leave() {
        guard inside else { return }
        inside = false
        NSCursor.arrow.set()
    }
}
