import SwiftUI

// omux's own small kit: the pieces the sidebar, the right panel and the compose box are built
// from, so a header, a badge, a field or an empty panel looks and behaves the same wherever it
// appears. A new panel should be put together from these before it draws anything of its own.
//
//   Hairline          the 1pt rule between two surfaces
//   .panelHeader()    the bar at the top of a panel or a pane of one
//   IconButtonStyle   a glyph button that lights up under the pointer
//   CountBadge        a number in a capsule
//   ChipLabel         a value that opens a menu
//   .fieldBox()       the rounded box around a text field
//   EmptyState        what a panel shows when it has nothing to show
//   RowHighlight      a row's selected and hovered background
//   SoftRow           a list row that selects on a click and draws that highlight
//   PromptButtonStyle the buttons of a card, a bar or a row that asks something
//   .actsAsTitleBar() a top strip that drags the window and fills the screen, as a title bar would

/// A toolbar glyph that lights up under the pointer and dims when it can't be used.
struct IconButtonStyle: ButtonStyle {
    var size: CGFloat = 22

    func makeBody(configuration: Configuration) -> some View {
        IconButtonBody(configuration: configuration, size: size)
    }
}

private struct IconButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let size: CGFloat
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .frame(width: size, height: size)
            .background(.primary.opacity(configuration.isPressed ? 0.16 : hovering && enabled ? 0.09 : 0),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .opacity(enabled ? 1 : 0.35)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// A capsule the compose box uses for what the next turn runs with: a glyph, the value, and a
/// chevron that says it opens a menu.
struct ChipLabel: View {
    let text: String
    var icon: String?
    var logo: NSImage?
    var maxTextWidth: CGFloat?
    @Environment(\.chipCompact) private var compact
    @Environment(\.chipPlain) private var plain

    var body: some View {
        HStack(spacing: 5) {
            if let logo {
                Image(nsImage: logo).resizable().interpolation(.high).scaledToFit().frame(width: 11, height: 11)
            } else if let icon {
                Image(systemName: icon).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            }
            // Its mark alone where the row has no room for the words; a chip with no mark keeps them.
            if !compact || (logo == nil && icon == nil) {
                Text(text).font(.system(size: 12, weight: .medium)).foregroundStyle(.primary.opacity(0.85)).lineLimit(1)
                    .truncationMode(.middle).frame(maxWidth: maxTextWidth)
            }
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).imageScale(.small).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 8)
        .frame(height: 27)
        .background(.primary.opacity(plain ? 0 : 0.07), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(text))
    }
}

private struct ChipCompactKey: EnvironmentKey {
    static let defaultValue = false
}

private struct ChipPlainKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Chips under this have no ground of their own, as Focus draws them.
    var chipPlain: Bool {
        get { self[ChipPlainKey.self] }
        set { self[ChipPlainKey.self] = newValue }
    }
    /// Chips under this are drawn as their marks, without the words: for a row too narrow for both.
    var chipCompact: Bool {
        get { self[ChipCompactKey.self] }
        set { self[ChipCompactKey.self] = newValue }
    }
}

/// The background of a session's row in the sidebar: a quiet rounded fill when it is selected
/// or under the pointer, in place of the system's solid selection bar.
struct RowHighlight: View {
    let selected: Bool
    var hovering = false

    var body: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(.primary.opacity(selected ? 0.11 : hovering ? 0.05 : 0))
            .padding(.horizontal, 6)
    }
}

/// The 1pt rule between two surfaces.
struct Hairline: View {
    var vertical = false

    var body: some View {
        Rectangle().fill(.primary.opacity(0.08)).frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}

extension View {
    /// The bar at the top of a panel, or of one pane inside it: a title on the left, glyph
    /// buttons on the right, a hairline under it.
    func panelHeader(height: CGFloat = 30) -> some View {
        self
            .buttonStyle(IconButtonStyle())
            .foregroundStyle(.secondary)
            .padding(.leading, 10)
            .padding(.trailing, 6)
            .frame(height: height)
            .overlay(alignment: .bottom) { Hairline() }
    }

    /// The rounded box around a text field and what sits inside it.
    func fieldBox() -> some View {
        self
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    /// For a strip along the window's top. The window has no title bar of its own to click, so
    /// the strip's empty space does what one would: drag the window, and on a double-click fill
    /// the screen or minimize it. Buttons and tabs on the strip keep their clicks.
    func actsAsTitleBar() -> some View { background(TitleBarArea()) }
}

private struct TitleBarArea: NSViewRepresentable {
    func makeNSView(context: Context) -> AreaView { AreaView() }
    func updateNSView(_ view: AreaView, context: Context) {}

    final class AreaView: NSView {
        /// Where the window was before a double-click filled its screen, to go back to on the next.
        private static var unfilledFrame: NSRect?

        // The click is handled below, so AppKit shouldn't start a drag of its own as well.
        override var mouseDownCanMoveWindow: Bool { false }
        // A title bar drags a window that isn't in front, too.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            guard event.clickCount == 2 else { return window.performDrag(with: event) }
            // In full screen there's nothing to fill or minimize.
            guard !window.styleMask.contains(.fullScreen) else { return }
            // What the person picked in System Settings, Desktop & Dock. Older systems kept only
            // a yes or no for minimizing; with neither set, a double-click fills the screen.
            let defaults = UserDefaults.standard
            switch defaults.string(forKey: "AppleActionOnDoubleClick") {
            case "Minimize": window.performMiniaturize(nil)
            case "None", "Do Nothing": break
            case nil where defaults.bool(forKey: "AppleMiniaturizeOnDoubleClick"): window.performMiniaturize(nil)
            default: Self.toggleFill(window)
            }
        }

        /// Fills the screen the window is on, or puts it back where it was. Not performZoom: the
        /// window's SwiftUI delegate picks the zoomed frame itself (windowWillUseStandardFrame),
        /// so it isn't certain to be the whole screen.
        private static func toggleFill(_ window: NSWindow) {
            guard let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
            if window.frame == visible, let frame = unfilledFrame {
                unfilledFrame = nil
                window.setFrame(frame, display: true, animate: true)
            } else {
                unfilledFrame = window.frame
                window.setFrame(visible, display: true, animate: true)
            }
        }
    }
}

/// A number in a capsule: changed files, running agents, stacked sessions.
struct CountBadge: View {
    let count: Int
    /// Stronger on a selected or important surface.
    var strong = false

    var body: some View {
        Text("\(count)")
            .font(.system(size: 10, weight: .semibold).monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .frame(minWidth: 16, minHeight: 15)
            .background(.primary.opacity(strong ? 0.14 : 0.1), in: Capsule())
    }
}

/// What a panel shows when it has nothing to show: a glyph, what is missing, and what to do
/// about it. Anything passed as content (a button, a list of links) goes under the text.
struct EmptyState<Content: View>: View {
    var icon: String?
    let title: String
    var detail: String?
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 7) {
            if let icon {
                Image(systemName: icon).font(.system(size: 22, weight: .light)).foregroundStyle(.tertiary).padding(.bottom, 3)
            }
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary.opacity(0.85))
            if let detail {
                Text(detail).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 280)
            }
            content()
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension EmptyState where Content == EmptyView {
    init(icon: String? = nil, title: String, detail: String? = nil) {
        self.init(icon: icon, title: title, detail: detail) { EmptyView() }
    }
}

/// A row of a list that selects on a click and draws its own highlight. The list it sits in
/// has no selection binding, so the system's solid bar never shows; the list moves the
/// selection for the arrow keys itself.
private struct HoverBlockedKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Something lies over these rows: the pointer above it is not on them, whatever the
    /// system's hover tracking says. Blocking clicks alone leaves hover going through.
    var hoverBlocked: Bool {
        get { self[HoverBlockedKey.self] }
        set { self[HoverBlockedKey.self] = newValue }
    }
}

struct SoftRow<Content: View>: View {
    let selected: Bool
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var hovering = false
    @Environment(\.hoverBlocked) private var blocked

    var body: some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
            .onHover { hovering = $0 }
            .listRowSeparator(.hidden)
            .listRowBackground(RowHighlight(selected: selected, hovering: hovering && !blocked))
    }
}

extension View {
    /// The name in a row that is clicked as a whole: the row's button for VoiceOver. On the row
    /// itself, the press would go to all it holds, its other buttons too.
    func rowName(selected: Bool = false, action: @escaping () -> Void) -> some View {
        accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton).accessibilityAction(.default, action)
    }

    /// Gives a field the keyboard as it appears. It isn't in the window yet at that moment: asked for
    /// only then, the keyboard often stayed in the message box, and a new name was typed there.
    func takesKeyboard(_ focused: FocusState<Bool>.Binding) -> some View {
        task {
            for _ in 0..<10 where !focused.wrappedValue && !Task.isCancelled {
                focused.wrappedValue = true
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
    }
}

/// The buttons of a card, a bar or a row that asks something: the way ahead is filled with the
/// accent, the others are quiet, the way out is plain text, and what ends something is red.
struct PromptButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, ghost, danger }
    /// On a card above the message box, in a bar or a panel, or in a session's row.
    enum Size { case card, bar, row }
    let kind: Kind
    let size: Size

    init(_ kind: Kind = .secondary, _ size: Size = .bar) {
        self.kind = kind
        self.size = size
    }

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, kind: kind, size: size)
    }

    private struct Face: View {
        let configuration: ButtonStyle.Configuration
        let kind: Kind
        let size: Size
        @State private var hovering = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: size == .row ? 6 : 8, style: .continuous)
            configuration.label
                .font(.system(size: size == .row ? 11 : 12, weight: size == .bar && kind != .primary ? .medium : .semibold))
                // On a card a long rule takes the lines it needs, so what it allows can be read in full.
                .lineLimit(size == .card ? nil : 1).multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(ink)
                .padding(.horizontal, size == .card ? 10 : size == .bar ? 11 : 8).padding(.vertical, size == .card ? 4 : 0)
                .frame(minHeight: size == .card ? 26 : 24)
                .background(fill, in: shape)
                .overlay(shape.fill(Color.white.opacity(kind == .primary && enabled && hovering ? 0.12 : 0)))
                .contentShape(shape)
                .opacity(configuration.isPressed ? 0.65 : enabled || kind == .primary ? 1 : 0.45)
                .onHover { hovering = $0 }
        }

        private var ink: Color {
            switch kind {
            // Not possible yet: as grey as the message box's own button without a message.
            case .primary: enabled ? WorkspaceStyle.onAccent : WorkspaceStyle.faint
            case .secondary: WorkspaceStyle.ink
            case .ghost: hovering && enabled ? WorkspaceStyle.ink : WorkspaceStyle.muted
            case .danger: WorkspaceStyle.red
            }
        }

        private var fill: Color {
            let hovering = hovering && enabled
            switch kind {
            case .primary: return enabled ? WorkspaceStyle.accent : Color.primary.opacity(0.08)
            case .secondary: return Color.primary.opacity(hovering ? 0.14 : 0.08)
            case .ghost: return Color.primary.opacity(hovering ? 0.08 : 0)
            case .danger: return WorkspaceStyle.red.opacity(hovering ? 0.2 : 0.1)
            }
        }
    }
}
