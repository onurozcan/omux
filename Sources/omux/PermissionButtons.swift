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

struct PermissionSnapshot: Equatable {
    let terminal: ObjectIdentifier
    let generation: UInt64
    let stamp: Date?
}

enum PermissionRequest {
    case claude(detail: String?, snapshot: PermissionSnapshot, once: String?, extended: [(id: String, title: String)])
    case codex(CodexApproval)
    case codexMenu(CodexPermissionMenu, PermissionSnapshot)
    case gemini(GeminiApproval)

    var detail: String {
        switch self {
        case let .claude(detail, _, _, _): return detail ?? "Claude Code requests permission"
        case let .codex(request): return request.detail
        case let .codexMenu(menu, _): return menu.detail
        case let .gemini(request): return request.detail.isEmpty ? request.title : request.detail
        }
    }

    enum ReviewID: Hashable {
        case claude(String?, Date?)
        case codex(CodexApproval)
        case codexMenu(String, Date?)
        case gemini(UUID)
    }

    var reviewID: ReviewID {
        switch self {
        case let .claude(detail, snapshot, _, _): .claude(detail, snapshot.stamp)
        case let .codex(request): .codex(request)
        case let .codexMenu(menu, snapshot): .codexMenu(menu.detail, snapshot.stamp)
        case let .gemini(request): .gemini(request.id)
        }
    }

    var reviewText: String {
        let context: String?
        switch self {
        case .claude, .codexMenu: context = nil
        case let .codex(request): context = request.reason
        case let .gemini(request): context = request.title
        }
        guard let context, !context.isEmpty, context != detail else { return detail }
        return context + "\n" + detail
    }

    var allowsOnce: Bool {
        switch self {
        case let .claude(_, _, once, _): return once != nil
        case let .codex(request): return request.decision(.allow) != nil
        case .codexMenu: return false
        case let .gemini(request): return request.single("allow_once") != nil
        }
    }

    var approval: String? {
        if case let .codex(request) = self, request.profile != nil { return "Allow this turn" }
        return allowsOnce ? "Allow once" : nil
    }

    var denial: String? {
        switch self {
        case .claude: return "Deny"
        case let .codex(request): return request.profile != nil || request.decision(.deny) != nil ? "Deny" : nil
        case .codexMenu: return nil
        case let .gemini(request): return request.single("reject_once") != nil ? "Deny" : "Cancel"
        }
    }

    var additional: [(id: String, title: String)] {
        switch self {
        case let .claude(_, _, _, options): return options
        case let .codex(request): return request.additional
        case let .codexMenu(menu, _): return menu.options.map { ($0.id, $0.title) }
        case let .gemini(request):
            let primary = [request.single("allow_once")?.id, request.single("reject_once")?.id]
            return request.options.filter { !primary.contains($0.id) }.map { ($0.id, $0.name) }
        }
    }

    var incomplete: Bool {
        switch self {
        case let .claude(_, _, once, _): return once == nil
        case let .codex(request): return request.needsTerminalOptions
        case .codexMenu, .gemini: return false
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

/// Standard session rows stay one line. The full list lives in the review
/// popover and directly above the composer, with no secondary menu.
struct PermissionButtons: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var codex = CodexManager.shared
    @State private var details = false
    let tabID: UUID
    enum Presentation { case inline, sidebar, expanded }
    var presentation: Presentation = .inline
    var pending: ToolRow?
    var closeReview: (() -> Void)?
    @State private var reviewing: PermissionRequest.ReviewID?
    @State private var stale: PermissionRequest.ReviewID?

    private var session: String { store.tab(tabID)?.name ?? "this session" }

    var body: some View {
        WithRuntime(tabID) { rt in
            if !rt.exited, rt.awaitsPermission {
                if presentation == .sidebar {
                    SidebarPermissionReview(session: session) { details.toggle() }
                        .help(rt.statusDetail ?? "Review permission")
                        .popover(isPresented: $details) { popover }
                } else {
                    source(rt)
                }
            }
        }
    }

    @ViewBuilder private func source(_ rt: TabRuntime) -> some View {
        if rt.provider == .gemini, let gemini = store.gemini[tabID] {
            GeminiRequest(session: gemini) { controls(.gemini($0), source: "Gemini") }
        } else if rt.provider == .codex, let approval = codex.approval(for: tabID) {
            let name = codex.agents[tabID]?.first { $0.id == approval.threadID }?.name ?? "Codex"
            controls(.codex(approval), source: name).disabled(codex.answering.contains(approval))
        } else if rt.provider == .claude || rt.provider == .codex {
            ScreenPermission(tabID: tabID) { shown in
                if let shown { controls(shown, source: rt.provider == .codex ? "Codex" : "Claude Code") }
                else if presentation == .expanded { waiting }
                else { review }
            }.id(rt.lastActivity)
        }
    }

    private var popover: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(session).font(.system(size: 11, weight: .medium)).foregroundStyle(WorkspaceStyle.muted)
                .lineLimit(1).help(session).padding(.horizontal, 12).padding(.top, 8)
            PermissionButtons(tabID: tabID, presentation: .expanded,
                              pending: TranscriptModels.shared.existing(tabID)?.pendingTool, closeReview: { details = false })
                .padding(.bottom, 6)
        }.frame(width: 365).background(WorkspaceStyle.paper)
    }

    private var review: some View {
        SidebarPermissionReview(session: session) { details.toggle() }
            .help("Review permission and all choices")
            .popover(isPresented: $details) { popover }
    }

    /// The status signal can arrive before either the RPC or the menu.
    private var waiting: some View {
        HStack(spacing: 7) {
            Image(systemName: "lock.shield").foregroundStyle(WorkspaceStyle.amber)
            PermissionWaitingLabel()
            Spacer(minLength: 0)
            inspect
        }.padding(.horizontal, 14).padding(.vertical, 3)
    }

    private var inspect: some View {
        Button {
            store.showConversation(tabID)
            TerminalPeek.shared.show(tabID, store: store)
        } label: { Image(systemName: "terminal") }
            .buttonStyle(IconButtonStyle(size: 22)).foregroundStyle(WorkspaceStyle.muted)
            .accessibilityLabel("Inspect original prompt").help("Inspect original prompt")
    }

    @ViewBuilder private func controls(_ shown: PermissionRequest, source: String) -> some View {
        if presentation == .expanded {
            VStack(alignment: .leading, spacing: 0) {
                if stale == shown.reviewID {
                    Text("The prompt changed. Review the current choices and try again.")
                        .font(.caption).foregroundStyle(WorkspaceStyle.amber).padding(.horizontal, 12)
                }
                PermissionPanel(source: source, request: shown, pending: pending) { choice in
                    choose(choice, for: shown)
                } inspect: {
                    if shown.incomplete { inspect }
                    else if case .codex(let approval) = shown, approval.method == "item/fileChange/requestApproval" { inspect }
                }
            }
            .disabled(closeReview != nil && reviewing != nil && reviewing != shown.reviewID)
            .onChange(of: shown.reviewID, initial: true) { _, current in
                guard let closeReview else { return }
                if let reviewing, reviewing != current { closeReview() }
                else { reviewing = current }
            }
        } else if !shown.incomplete {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    Button { details.toggle() } label: { Image(systemName: "info.circle") }
                        .buttonStyle(.plain).accessibilityLabel("Review permission").help(shown.reviewText)
                        .popover(isPresented: $details) { popover }
                    PermissionActions(request: shown) { choose($0, for: shown) }
                }.fixedSize()
                review
            }
        } else { review }
    }

    private func choose(_ choice: PermissionChoice, for request: PermissionRequest) {
        if let event = NSApp.currentEvent, event.type == .leftMouseUp, event.clickCount > 1 { return }
        guard closeReview == nil || reviewing == request.reviewID else { return }
        if store.answerPermission(tabID, request: request, choice: choice) {
            stale = nil
            closeReview?()
        } else {
            stale = request.reviewID
            if presentation == .inline { details = true }
        }
    }
}

private struct PermissionWaitingLabel: View {
    @State private var delayed = false

    var body: some View {
        Text(delayed ? "No recognizable choices yet. You can inspect the original prompt." : "Waiting for permission choices…")
            .font(.system(size: 12))
            .task {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                delayed = true
            }
    }
}

private struct GeminiRequest<Content: View>: View {
    @ObservedObject var session: GeminiSession
    @ViewBuilder let content: (GeminiApproval) -> Content
    var body: some View {
        if let first = session.approvals.first { content(first) }
    }
}

/// Read the visible rows only when output changes and only for an open review.
private struct ScreenPermission<Content: View>: View {
    @EnvironmentObject private var store: Store
    let tabID: UUID
    @ViewBuilder let content: (PermissionRequest?) -> Content
    @State private var request: PermissionRequest?

    var body: some View {
        content(request).task(id: tabID) {
            var previous: UInt64?
            while !Task.isCancelled {
                let generation = store.outputGeneration(tabID)
                if generation != previous {
                    request = store.screenPermission(tabID)
                    previous = generation
                }
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            }
        }
    }
}

struct PermissionPanel<Inspect: View>: View {
    let source: String
    let request: PermissionRequest
    let pending: ToolRow?
    let choose: (PermissionChoice) -> Void
    @ViewBuilder let inspect: () -> Inspect

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PermissionSection(limit: 140) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "lock.shield").foregroundStyle(WorkspaceStyle.amber)
                            .accessibilityLabel("Permission needed")
                        Text(source).fontWeight(.semibold).foregroundStyle(WorkspaceStyle.text)
                            .lineLimit(1).help(source)
                        Text("·").foregroundStyle(WorkspaceStyle.faint)
                        Text(request.reviewText).font(.system(size: 11.5, design: .monospaced))
                            .textSelection(.enabled).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        inspect()
                    }.font(.system(size: 11.5))
                    diff
                }
            }
            PermissionSection(limit: 130) {
                PermissionActions(request: request, choose: choose)
            }.layoutPriority(1)
        }
        .id(request.reviewID)
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(WorkspaceStyle.paper, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(WorkspaceStyle.stroke).allowsHitTesting(false))
        .padding(.horizontal, 10).padding(.vertical, 3).layoutPriority(1)
    }

    @ViewBuilder private var diff: some View {
        switch request {
        case let .gemini(approval):
            if approval.oldText != nil || approval.newText != nil {
                DiffPreview(old: approval.oldText, new: approval.newText)
            } else if let pending, pending.id == approval.toolID, pending.old != nil || pending.new != nil {
                DiffPreview(old: pending.old, new: pending.new)
            }
        case .claude:
            if let pending, pending.old != nil || pending.new != nil {
                DiffPreview(old: pending.old, new: pending.new)
            }
        default: EmptyView()
        }
    }
}

/// A long edit scrolls independently of the actions. A large set of rules
/// can also scroll if the pane is too narrow for all of them.
private struct PermissionSection<Content: View>: View {
    let limit: CGFloat
    @ViewBuilder let content: () -> Content
    @State private var height: CGFloat = 24

    var body: some View {
        ScrollView {
            content().frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(minHeight: min(24, height), idealHeight: min(height, limit), maxHeight: min(height, limit))
    }
}

struct PermissionActions: View {
    let request: PermissionRequest
    let choose: (PermissionChoice) -> Void

    var body: some View {
        PermissionRows {
            if let title = request.denial {
                Button(title) { choose(.deny) }
                    .buttonStyle(DecisionStyle(allow: false, compact: true))
            }
            if let title = request.approval {
                Button(title) { choose(.allow) }
                    .buttonStyle(DecisionStyle(allow: true, compact: true))
            }
            ForEach(request.additional, id: \.id) { option in
                if case let .codex(approval) = request, approval.elicitation != nil,
                   ["accept", "cancel", "decline"].contains(option.id) {
                    Button(option.title) { choose(.other(option.id)) }
                        .buttonStyle(DecisionStyle(allow: option.id == "accept", compact: true))
                } else {
                    rule(option)
                }
            }
        }
    }

    private func rule(_ option: (id: String, title: String)) -> some View {
        Button { choose(.other(option.id)) } label: {
            Text(option.title).font(.system(size: 11, weight: .medium))
                .foregroundStyle(WorkspaceStyle.ink).lineLimit(nil).multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8).padding(.vertical, 4).frame(minHeight: 24)
                .background(WorkspaceStyle.well, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(WorkspaceStyle.stroke))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

/// Preserve the scope text of a long rule, even in a narrow split pane.
private struct PermissionRows: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        layout(width: proposal.width ?? .infinity, subviews: subviews, origin: nil)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _ = layout(width: bounds.width, subviews: subviews, origin: bounds.origin)
    }

    private func layout(width: CGFloat, subviews: Subviews, origin: CGPoint?) -> CGSize {
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, used: CGFloat = 0
        for view in subviews {
            let ideal = view.sizeThatFits(.unspecified)
            let proposal = ProposedViewSize(width: min(ideal.width, width), height: nil)
            let size = view.sizeThatFits(proposal)
            if x > 0, x + size.width > width {
                x = 0
                y += row + 5
                row = 0
            }
            if let origin {
                view.place(at: CGPoint(x: origin.x + x, y: origin.y + y), anchor: .topLeading, proposal: proposal)
            }
            used = max(used, x + size.width)
            x += size.width + 5
            row = max(row, size.height)
        }
        return CGSize(width: used, height: y + row)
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
