import SwiftUI

enum PermissionChoice: Equatable {
    case allow, deny, other(String)
}

extension GeminiApproval {
    func single(_ kind: String) -> Option? {
        let choices = options.filter { $0.kind == kind }
        return choices.count == 1 ? choices[0] : nil
    }
}

enum PermissionRequest {
    case claude(detail: String?, stamp: Date?, once: String?, extended: String?)
    case codex(CodexApproval)
    case gemini(GeminiApproval)

    var detail: String {
        switch self {
        case let .claude(detail, _, _, _): return detail ?? "Check the request in Claude Code."
        case let .codex(request): return request.detail
        case let .gemini(request): return request.detail.isEmpty ? request.title : request.detail
        }
    }

    enum ReviewID: Equatable {
        case claude(String?, Date?)
        case codex(CodexApproval)
        case gemini(UUID)
    }

    var reviewID: ReviewID {
        switch self {
        case let .claude(detail, stamp, _, _): .claude(detail, stamp)
        case let .codex(request): .codex(request)
        case let .gemini(request): .gemini(request.id)
        }
    }

    var reviewText: String {
        let context: String?
        switch self {
        case .claude: context = nil
        case let .codex(request): context = request.reason
        case let .gemini(request): context = request.title
        }
        guard let context, !context.isEmpty, context != detail else { return detail }
        return context + "\n\n" + detail
    }

    var allowsOnce: Bool {
        switch self {
        case let .claude(_, _, once, _): return once != nil
        case let .codex(request): return request.decision(.allow) != nil
        case let .gemini(request): return request.single("allow_once") != nil
        }
    }

    var denial: String? {
        switch self {
        case .claude: return "Deny"
        case let .codex(request): return request.decision(.deny) == nil ? nil : "Deny"
        case let .gemini(request): return request.single("reject_once") != nil ? "Deny" : "Cancel"
        }
    }

    var additional: [(id: String, title: String)] {
        switch self {
        case let .claude(_, _, _, text):
            return text.map { [($0, $0)] } ?? []
        case let .codex(request):
            guard let decision = request.decision(.other("acceptForSession")) else { return [] }
            return [(decision, "Allow for this session")]
        case let .gemini(request):
            let primary = [request.single("allow_once")?.id, request.single("reject_once")?.id]
            return request.options.filter { !primary.contains($0.id) }.map { ($0.id, $0.name) }
        }
    }
}

/// A sidebar row never grows to fit a permission request or grants one directly.
struct SidebarPermissionReview: View {
    let session: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("Review")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(WorkspaceStyle.amber)
                .padding(.horizontal, 7).frame(height: 18)
                .background(WorkspaceStyle.amber.opacity(0.12), in: Capsule())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("Review permission for " + session)
    }
}

/// Quick actions share request identity with the full card. Longer-lived
/// permissions are separate from the two one-click choices.
struct PermissionButtons: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var codex = CodexManager.shared
    @State private var details = false
    let tabID: UUID
    enum Presentation { case inline, sidebar, expanded }
    var presentation: Presentation = .inline

    private var session: String { store.tab(tabID)?.name ?? "this session" }

    private func request(_ rt: TabRuntime) -> PermissionRequest? {
        guard rt.awaitsPermission, !rt.exited else { return nil }
        switch rt.provider {
        case .codex: return codex.approval(for: tabID).map(PermissionRequest.codex)
        case .gemini: return store.gemini[tabID]?.approvals.first.map(PermissionRequest.gemini)
        case .claude:
            let lines = store.screenLines(tabID, count: 24)
            let extra = presentation == .expanded || details ? ClaudeScreen.extendedChoice(lines) : nil
            return .claude(detail: rt.statusDetail, stamp: rt.lastActivity, once: Store.allowKeys(for: lines), extended: extra)
        default: return nil
        }
    }

    var body: some View {
        WithRuntime(tabID) { rt in
            if rt.provider == .claude && rt.awaitsPermission {
                // The permission hook can precede the terminal drawing its choices.
                TimelineView(.periodic(from: .now, by: 1)) { _ in controls(rt) }
            } else { controls(rt) }
        }
    }

    @ViewBuilder private func controls(_ rt: TabRuntime) -> some View {
        if let shown = request(rt) {
            Group {
                if presentation == .expanded {
                    actions(shown, compact: false)
                } else {
                    Group {
                        if presentation == .sidebar {
                            SidebarPermissionReview(session: session) { details.toggle() }
                                .help(shown.reviewText)
                        } else {
                            inlineButtons(shown)
                        }
                    }
                    .onChange(of: shown.reviewID) { _, _ in details = false }
                    .popover(isPresented: $details) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Permission needed").font(.headline)
                            Text(session).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).help(session)
                            ScrollView {
                                Text(shown.reviewText).font(.system(.body, design: .monospaced))
                                    .textSelection(.enabled).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }.frame(maxHeight: 180)
                            actions(shown, compact: false)
                        }.padding(16).frame(width: 390).background(WorkspaceStyle.paper)
                    }
                }
            }.disabled(codex.approval(for: tabID).map { codex.answering.contains($0) } ?? false)
        } else if rt.awaitsPermission {
            let open = {
                store.showConversation(tabID)
                if rt.provider != .gemini { TerminalPeek.shared.show(tabID, store: store) }
            }
            if presentation == .sidebar {
                SidebarPermissionReview(session: session, action: open).help("Review in session")
            } else {
                Button("Review in session", action: open).buttonStyle(WorkspaceButton())
            }
        }
    }

    private func inlineButtons(_ shown: PermissionRequest) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) {
                Button { details.toggle() } label: { Image(systemName: "info.circle") }
                    .buttonStyle(.plain).accessibilityLabel("Review permission").help(shown.detail)
                actions(shown, compact: true)
            }.fixedSize()
            Button("Review…") { details.toggle() }.buttonStyle(WorkspaceButton())
        }
    }

    private func choose(_ choice: PermissionChoice, for request: PermissionRequest) {
        // The second click must not go to an approval that just replaced this one.
        if let event = NSApp.currentEvent, event.type == .leftMouseUp, event.clickCount > 1 { return }
        details = false
        store.answerPermission(tabID, request: request, choice: choice)
    }

    @ViewBuilder private func actions(_ shown: PermissionRequest, compact: Bool) -> some View {
        if compact {
            HStack(spacing: 5) { buttons(shown, compact: true) }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { buttons(shown, compact: false) }.fixedSize()
                VStack(alignment: .leading, spacing: 6) { buttons(shown, compact: false) }
            }
        }
    }

    @ViewBuilder private func buttons(_ shown: PermissionRequest, compact: Bool) -> some View {
        if let title = shown.denial {
            Button(title, systemImage: "xmark") { choose(.deny, for: shown) }
                .buttonStyle(DecisionStyle(allow: false, compact: compact))
                .help("Decline this request")
        }
        if shown.allowsOnce {
            Button("Allow once", systemImage: "checkmark") { choose(.allow, for: shown) }
                .buttonStyle(DecisionStyle(allow: true, compact: compact))
                .help("Approve only this request")
        }
        if !compact && !shown.additional.isEmpty {
            Menu {
                ForEach(shown.additional, id: \.id) { option in
                    Button(option.title) { choose(.other(option.id), for: shown) }
                }
            } label: { Image(systemName: "ellipsis.circle").font(.system(size: 17)) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("More permission choices").help("More permission choices")
        }
        if !compact && (!shown.allowsOnce || shown.denial == nil) && !store.usesGemini(tabID) {
            Button("Open terminal") {
                store.showConversation(tabID)
                TerminalPeek.shared.show(tabID, store: store)
            }.buttonStyle(WorkspaceButton())
        }
    }
}

struct DecisionStyle: ButtonStyle {
    let allow: Bool
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        Face(label: configuration.label, allow: allow, compact: compact, pressed: configuration.isPressed)
    }

    private struct Face: View {
        let label: ButtonStyleConfiguration.Label
        let allow: Bool
        let compact: Bool
        let pressed: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: compact ? 6 : 8, style: .continuous)
            label.labelStyle(.titleAndIcon)
                .font(.system(size: compact ? 11 : 12.5, weight: .semibold)).lineLimit(1)
                .foregroundStyle(allow ? WorkspaceStyle.onAccent : WorkspaceStyle.red)
                .padding(.horizontal, compact ? 7 : 13).frame(height: compact ? 24 : 32)
                .background(allow ? WorkspaceStyle.accent : WorkspaceStyle.red.opacity(hovered ? 0.15 : 0.065), in: shape)
                .overlay(shape.strokeBorder(allow ? .clear : WorkspaceStyle.red.opacity(hovered ? 0.65 : 0.3)))
                .overlay(shape.fill(Color.white.opacity(allow && hovered ? 0.12 : 0)))
                .contentShape(shape).opacity(enabled ? (pressed ? 0.65 : 1) : 0.5)
                .onHover { hovered = $0 }
        }
    }
}
