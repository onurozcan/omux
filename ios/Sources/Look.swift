import OmuxRemote
import SwiftUI

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
}

/// omux's colours, as on the Mac: see `WorkspaceStyle` and `Palette` there.
enum Look {
    static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
    static let background = pair(0xfcfdfd, 0x131516)
    static let paper = pair(0xffffff, 0x1b1e20)
    static let well = pair(0xf3f6f7, 0x1a1d1f)
    static let ink = pair(0x161b20, 0xf5f6f7)
    static let text = pair(0x374148, 0xd6dadd)
    static let muted = pair(0x606b72, 0xa1a8ae)
    static let hairline = pair(0xe2e6e9, 0x2b2e31)
    static let hover = pair(0xe5ebee, 0x272b2e)
    static let accent = pair(0x00795e, 0x68ebc6)
    static let onAccent = pair(0xffffff, 0x082a22)
    static let mint = pair(0x008c70, 0x57e3b7)
    static let ice = pair(0x226cbb, 0x74bcff)
    static let violet = pair(0x7753c6, 0xb79afa)
    static let amber = pair(0x9b5908, 0xf2b662)
    static let red = pair(0xc0314d, 0xff8196)
    static let working = pair(0x226cbb, 0x3b82f6)
    static let needs = pair(0x9b5908, 0xf59e0b)
    static let done = pair(0x00795e, 0x22c55e)

    /// The colour of a project's tile, the same one it has on the Mac.
    static func tint(of name: String) -> Color {
        let hash = name.lowercased().unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) & 0x7fffffff }
        return [ice, violet, mint, amber, red, muted][hash % 6]
    }
}

extension RemoteSession.State {
    var colour: Color? {
        switch self {
        case .needs: Look.needs
        case .working: Look.working
        case .fresh: Look.done
        case .failed: Look.red
        case .idle: nil
        }
    }

    var spoken: String {
        switch self {
        case .needs: "Needs you"
        case .working: "Working"
        case .fresh: "Done"
        case .failed: "Failed"
        case .idle: "Idle"
        }
    }
}

/// When something happened, as short as it goes.
enum Ago {
    static func text(_ date: Date, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "now" }
        if seconds < 3600 { return "\(Int(seconds / 60)) min" }
        if Calendar.current.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        if Calendar.current.isDate(date, inSameDayAs: now.addingTimeInterval(-86_400)) { return "yesterday" }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }
}

struct Tile: View {
    let letters: String
    let name: String
    var size: CGFloat = 36
    var state: RemoteSession.State = .idle

    init(_ project: RemoteProject?, size: CGFloat = 36, state: RemoteSession.State = .idle) {
        letters = project?.tile ?? "?"
        name = project?.name ?? ""
        self.size = size
        self.state = state
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous), tint = Look.tint(of: name)
        Text(letters).font(.system(size: size * 0.39, weight: .bold, design: .rounded)).foregroundStyle(tint)
            .frame(width: size, height: size)
            .background { shape.fill(Look.well).overlay(shape.fill(tint.opacity(0.16))) }
            .overlay(shape.strokeBorder(tint.opacity(0.19)))
            .overlay(alignment: .bottomTrailing) {
                if let colour = state.colour {
                    Circle().fill(colour).frame(width: 10, height: 10).overlay(Circle().stroke(Look.background, lineWidth: 2)).offset(x: 2, y: 2)
                }
            }
            .accessibilityHidden(true)
    }
}

struct AgentMark: View {
    let agent: String
    var size: CGFloat = 14
    var body: some View {
        if ["claude", "codex"].contains(agent) {
            Image(agent).renderingMode(.template).resizable().scaledToFit().frame(width: size, height: size).accessibilityHidden(true)
        } else { Image(systemName: "sparkle").font(.system(size: size)).accessibilityHidden(true) }
    }
}

/// A card's choices are as tall as a thumb needs.
struct ChoiceStyle: ButtonStyle {
    var main = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.subheadline.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.8)
            .foregroundStyle(main ? Look.onAccent : Look.ink)
            .padding(.horizontal, 10).padding(.vertical, 6).frame(maxWidth: .infinity, minHeight: 42)
            .background(main ? Look.accent : Look.hover, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .opacity(configuration.isPressed ? 0.7 : enabled ? 1 : 0.45)
            .contentShape(Rectangle())
    }
}

extension View {
    func card(_ radius: CGFloat = 16) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(Look.paper, in: shape).overlay(shape.strokeBorder(Look.hairline))
    }

    /// What changes with the Mac's next word goes to its new place instead of jumping there.
    func movesWith(_ remote: Remote) -> some View { animation(.snappy(duration: 0.25), value: remote.news) }

    /// What scrolls goes out of sight before the bars, which would let it shine through.
    func fadesAtTheBottom() -> some View {
        overlay {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                LinearGradient(stops: [.init(color: Look.background.opacity(0), location: 0), .init(color: Look.background.opacity(0.93), location: 0.24), .init(color: Look.background, location: 0.4)],
                               startPoint: .top, endPoint: .bottom).frame(height: 186)
            }.ignoresSafeArea().allowsHitTesting(false)
        }
    }
}

/// A command or a path, as it is written.
struct Written: View {
    let text: String
    var lines: Int?
    var body: some View {
        Limited(text: text, lines: lines).font(.system(.footnote, design: .monospaced)).foregroundStyle(Look.ink)
            .padding(.horizontal, 11).padding(.vertical, 9)
            .background(Look.background, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .textSelection(.enabled)
    }
}

/// Text that takes so many lines at most, and says so (`IsCut`) when that left something out:
/// nobody should allow what they can't see the end of.
struct Limited: View {
    let text: String
    let lines: Int?
    @State private var shown: CGFloat = 0
    @State private var full: CGFloat = 0

    var body: some View {
        Text(text).lineLimit(lines).frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shown = $0 }
            .background(alignment: .topLeading) {
                if lines != nil {
                    Text(text).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { full = $0 }
                        .hidden().accessibilityHidden(true)
                }
            }
            .preference(key: IsCut.self, value: lines != nil && full > shown + 1)
    }
}

struct IsCut: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// What went wrong, in the words the Mac has for it.
struct Trouble: View {
    let text: String
    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(Look.amber)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct Hairline: View {
    var inset: CGFloat = 0
    var body: some View { Look.hairline.frame(height: 1).padding(.leading, inset) }
}
