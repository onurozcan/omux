import SwiftUI

/// App surfaces follow the workspace appearance. The terminal and code editor keep their own theme.
enum WorkspaceStyle {
    static let headerHeight: CGFloat = 55
    static let railWidth: CGFloat = 57
    static let columnWidth: CGFloat = 298

    /// One colour for the light and one for the dark appearance.
    static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
        func rgb(_ v: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat(v >> 16) / 255, green: CGFloat(v >> 8 & 255) / 255,
                    blue: CGFloat(v & 255) / 255, alpha: 1)
        }
        let day = rgb(light), night = rgb(dark)
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? night : day
        })
    }
    static let background = pair(0xfcfdfd, 0x131516)
    static let navigation = pair(0xf0f3f4, 0x0d0f10)
    static let paper = pair(0xffffff, 0x1b1e20)
    static let raised = pair(0xffffff, 0x232629)
    static let well = pair(0xf3f6f7, 0x1a1d1f)
    static let ink = pair(0x161b20, 0xf5f6f7)
    static let text = pair(0x374148, 0xd6dadd)
    static let muted = pair(0x606b72, 0xa1a8ae)
    static let faint = pair(0x656f78, 0x969ea5)
    static let hairline = pair(0xe2e6e9, 0x2b2e31)
    static let stroke = pair(0xd9dfe2, 0x383c40)
    static let hover = pair(0xe5ebee, 0x272b2e)
    static let selected = pair(0xffffff, 0x222729)
    static let accent = pair(0x00795e, 0x68ebc6)
    static let onAccent = pair(0xffffff, 0x082a22)
    static let mint = pair(0x008c70, 0x57e3b7)
    static let ice = pair(0x226cbb, 0x74bcff)
    static let violet = pair(0x7753c6, 0xb79afa)
    static let amber = pair(0x9b5908, 0xf2b662)
    static let red = pair(0xc0314d, 0xff8196)

    static let name = NSFullUserName().split(separator: " ").first.map(String.init) ?? NSUserName()
    static let initials = NSFullUserName().split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
}

extension View {
    func workspacePanel(radius: CGFloat = 12) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(WorkspaceStyle.paper, in: shape)
            .overlay(shape.strokeBorder(WorkspaceStyle.hairline).allowsHitTesting(false))
    }

    /// A card over the message box: a request, a question, a plan. The edge is what tells it from
    /// the page in the light theme.
    func promptCard() -> some View { workspacePanel(radius: 12).padding(.horizontal, 12).padding(.vertical, 3) }

    /// The tooltip of a button that is only an icon, and its name for VoiceOver, which would
    /// otherwise read the picture's.
    func named(_ text: String) -> some View { help(text).accessibilityLabel(text) }

    /// Every sheet stands on the same surface, a step lighter than the window behind it. The
    /// system's own is blue beside omux's greys.
    func sheetSurface() -> some View { presentationBackground(WorkspaceStyle.raised) }

    func workspaceHeader(_ background: Color = WorkspaceStyle.background) -> some View {
        frame(height: WorkspaceStyle.headerHeight)
            .background(background)
            .overlay(alignment: .bottom) { WorkspaceStyle.hairline.frame(height: 1) }
            .actsAsTitleBar()
    }
}

/// Keep the bundled app icon's full-color artwork. The tile occupies 824 of the 1024pt canvas.
struct WorkspaceMark: View {
    var body: some View {
        Image(nsImage: NSImage(named: "omux") ?? NSApp.applicationIconImage)
            .resizable().interpolation(.high).scaledToFit()
            .scaleEffect(1024.0 / 824.0)
            .accessibilityHidden(true)
    }
}

struct WorkspaceProjectIcon: View {
    let name: String
    let image: NSImage?
    let pinned: Bool
    let size: CGFloat

    init(group: TabGroup) {
        self.init(name: group.name, image: ProjectIcons.image(named: group.icon), pinned: group.pinned, size: 27)
    }

    init(name: String, image: NSImage?, pinned: Bool, size: CGFloat) {
        self.name = name
        self.image = image
        self.pinned = pinned
        self.size = size
    }

    /// The colour of a project's tile, wherever the project is named.
    static func tint(of name: String) -> Color {
        let hash = name.lowercased().unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) & 0x7fffffff }
        let hues = [WorkspaceStyle.ice, WorkspaceStyle.violet, WorkspaceStyle.mint, WorkspaceStyle.amber, WorkspaceStyle.red, WorkspaceStyle.muted]
        return hues[hash % hues.count]
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
        let tint = Self.tint(of: name)
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Text(ProjectIcons.tile(name))
                    .font(.system(size: size * 0.42, weight: .bold, design: .rounded))
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .foregroundStyle(pinned ? Color.white : tint)
                    .frame(width: size, height: size)
                    .background {
                        if pinned {
                            LinearGradient(colors: [tint, tint.opacity(0.74)], startPoint: .topLeading, endPoint: .bottomTrailing)
                                .background(Color.black.opacity(0.72))
                        } else { WorkspaceStyle.well.overlay(tint.opacity(0.16)) }
                    }
            }
        }
        .frame(width: size, height: size).clipShape(shape)
        .overlay(shape.strokeBorder((pinned ? Color.white : tint).opacity(0.19)))
        .accessibilityHidden(true)
    }
}

