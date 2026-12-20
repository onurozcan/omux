import SwiftUI

/// App surfaces follow the workspace appearance. The terminal and code editor keep their own theme.
enum WorkspaceStyle {
    static let headerHeight: CGFloat = 55
    static let railWidth: CGFloat = 57
    static let columnWidth: CGFloat = 298
    static let maxWidth: CGFloat = 1280
    static func gutter(_ width: CGFloat) -> CGFloat { min(60, max(18, (width + columnWidth) * 0.0355), width * 0.064) }

    private static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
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
    static let faint = pair(0x6a757e, 0x969ea5)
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
    static let coral = pair(0xc95025, 0xff9065)
    static let red = pair(0xc0314d, 0xff8196)

    static let name = NSFullUserName().split(separator: " ").first.map(String.init) ?? NSUserName()
    static let initials = NSFullUserName().split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
}

extension Color {
    static let workspaceMint = WorkspaceStyle.accent
}

extension View {
    func workspacePanel(radius: CGFloat = 14) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(WorkspaceStyle.paper, in: shape)
            .overlay(shape.strokeBorder(WorkspaceStyle.hairline).allowsHitTesting(false))
    }

    func workspaceHeader(_ background: Color = WorkspaceStyle.background) -> some View {
        frame(height: WorkspaceStyle.headerHeight)
            .background(background)
            .overlay(alignment: .bottom) { WorkspaceStyle.hairline.frame(height: 1) }
            .actsAsTitleBar()
    }
}

struct WorkspaceButton: ButtonStyle {
    var primary = false
    func makeBody(configuration: Configuration) -> some View {
        LabelBody(configuration: configuration, primary: primary)
    }

    private struct LabelBody: View {
        let configuration: ButtonStyle.Configuration
        let primary: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            let highlighted = enabled && (hovering || configuration.isPressed)
            let shape = RoundedRectangle(cornerRadius: primary ? 9 : 7, style: .continuous)
            configuration.label
                .font(.system(size: 12.5, weight: primary ? .semibold : .medium))
                .foregroundStyle(primary ? WorkspaceStyle.onAccent : WorkspaceStyle.ink)
                .lineLimit(1).padding(.horizontal, 12).frame(height: 32)
                .background(primary ? WorkspaceStyle.accent : WorkspaceStyle.paper, in: shape)
                .overlay(shape.strokeBorder(primary ? .clear : highlighted ? WorkspaceStyle.faint : WorkspaceStyle.stroke))
                .overlay(shape.fill(.black.opacity(primary && highlighted ? 0.09 : 0)))
                .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.78 : 1)
                .contentShape(shape).onHover { hovering = $0 }
        }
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

    init(group: TabGroup, size: CGFloat = 27) {
        self.init(name: group.name, image: ProjectIcons.image(named: group.icon), pinned: group.pinned, size: size)
    }

    init(name: String, image: NSImage?, pinned: Bool, size: CGFloat) {
        self.name = name
        self.image = image
        self.pinned = pinned
        self.size = size
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
        let key = name.lowercased()
        let hash = key.unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) & 0x7fffffff }
        let hues = [WorkspaceStyle.ice, WorkspaceStyle.violet, WorkspaceStyle.mint, WorkspaceStyle.amber, WorkspaceStyle.red, WorkspaceStyle.muted]
        let tint = hues[hash % hues.count]
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Text(ProjectIcons.initials(name))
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

struct WorkspaceEmblem: View {
    let agent: FlowAgent?
    var size: CGFloat = 34
    var color: Color {
        switch agent {
        case .claude: WorkspaceStyle.coral
        case .codex: WorkspaceStyle.ink
        case .gemini: WorkspaceStyle.violet
        case .opencode: WorkspaceStyle.ice
        case nil: WorkspaceStyle.muted
        }
    }
    var body: some View {
        Group {
            if let agent, agent.native {
                ProviderLogo(provider: agent == .claude ? .claude : .codex, size: size * 0.62)
            } else {
                Image(systemName: agent == .gemini ? "sparkle" : agent == .opencode ? "chevron.left.forwardslash.chevron.right" : "terminal")
                    .font(.system(size: size * 0.53))
            }
        }.foregroundStyle(color).frame(width: size, height: size)
            .background(WorkspaceStyle.well, in: Circle())
            .background(Circle().fill(WorkspaceStyle.paper).padding(-1))
            .overlay(Circle().fill(color.opacity(agent == .codex ? 0 : 0.08)))
            .overlay(Circle().strokeBorder(color.opacity(0.12)))
    }
}
