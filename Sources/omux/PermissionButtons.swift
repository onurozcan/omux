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
    /// Claude Code's request without what redraws by itself, and what it asks for.
    var prompt: String?
    var asks: String?
    /// The lines of the command, why it asks to run that, and the time left until it refuses it by itself.
    var command: [String]?
    var reason: String?
    var timeLeft: String?

    /// Whether the screen still shows this request. A countdown or a blinking dot redraws it
    /// every second, so a changed screen alone doesn't mean another request.
    func isCurrent(generation now: UInt64, lines: [String]) -> Bool {
        now == generation || prompt != nil && ClaudePermissionMenu.prompt(lines) == prompt
    }
}

enum PermissionRequest {
    /// Asked by Claude Code itself; `claude` is the same prompt read off its screen, for when it can't.
    case claudeCode(ClaudeRequest)
    case claude(detail: String?, snapshot: PermissionSnapshot, once: String?, extended: [(id: String, title: String)])
    case codex(CodexApproval)
    case codexMenu(CodexPermissionMenu, PermissionSnapshot)
    case gemini(GeminiApproval)
    /// Wanted through the `omux` command, outside the rules of the session's agent.
    case shell(ShellRequest)

    var detail: String {
        switch self {
        case let .shell(request): return request.subject
        case let .claudeCode(request): return request.detail
        case let .claude(detail, _, _, _): return detail ?? "Claude Code requests permission"
        case let .codex(request): return request.detail
        case let .codexMenu(menu, _): return menu.detail
        case let .gemini(request): return request.detail.isEmpty ? request.title : request.detail
        }
    }

    enum ReviewID: Hashable {
        case claudeCode(UUID)
        case claude(String?, Date?)
        case codex(CodexApproval)
        case codexMenu(String, Date?)
        case gemini(UUID)
        case shell(UUID)
    }

    var reviewID: ReviewID {
        switch self {
        case let .claudeCode(request): .claudeCode(request.id)
        case let .claude(detail, snapshot, _, _): .claude(detail, snapshot.stamp)
        case let .codex(request): .codex(request)
        case let .codexMenu(menu, snapshot): .codexMenu(menu.detail, snapshot.stamp)
        case let .gemini(request): .gemini(request.id)
        case let .shell(request): .shell(request.id)
        }
    }

    var reviewText: String {
        let context: String?
        switch self {
        case let .claude(detail, snapshot, _, _):
            if detail == nil || detail == "permission prompt", let asks = snapshot.asks { return asks }
            context = nil
        case .codexMenu, .claudeCode: context = nil
        case let .codex(request): context = request.reason
        case let .gemini(request): context = request.title
        case let .shell(request): context = request.heading
        }
        guard let context = context.map(Self.line), !context.isEmpty, context != Self.line(detail), !detail.hasPrefix(context + "\n") else { return detail }
        return context + "\n" + detail
    }

    /// What an agent says a command is for, as one line: with breaks in it, it could pass for the
    /// command, and push the real one out of sight.
    static func line(_ said: String) -> String { said.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    /// What the agent says it is for, where that comes apart from what will be done.
    var heading: String? {
        let said: String?
        switch self {
        case let .claudeCode(request): said = request.purpose
        case let .codex(request): said = request.reason
        case let .gemini(request): said = request.title
        case let .shell(request): said = request.heading
        case .claude, .codexMenu: said = nil
        }
        return said.map(Self.line).flatMap { !$0.isEmpty && reviewText.hasPrefix($0 + "\n") ? $0 : nil }
    }

    /// What was read off the screen for it.
    var snapshot: PermissionSnapshot? {
        if case let .claude(_, snapshot, _, _) = self { snapshot } else { nil }
    }

    /// Why Claude Code asks to run a command, for one read off its screen. Without a name for the
    /// request that is part of its text already, and of another tool it would say what that is.
    var reason: String? {
        guard case let .claude(detail, snapshot, _, _) = self, detail?.hasPrefix("approve Bash: ") == true else { return nil }
        return snapshot.reason
    }

    /// Said in amber above the rest.
    var notes: [String] {
        switch self {
        case let .claudeCode(request): request.notes
        case let .shell(request): request.notes
        default: []
        }
    }

    /// What will be done, in full.
    var subject: String { heading.map { String(reviewText.dropFirst($0.count + 1)) } ?? reviewText }

    var allowsOnce: Bool {
        switch self {
        case .claudeCode, .shell: return true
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
        case .claude, .claudeCode, .shell: return "Deny"
        case let .codex(request): return request.profile != nil || request.decision(.deny) != nil ? "Deny" : nil
        case .codexMenu: return nil
        case let .gemini(request): return request.single("reject_once") != nil ? "Deny" : "Cancel"
        }
    }

    var additional: [(id: String, title: String)] {
        switch self {
        case let .claudeCode(request): return request.rules.map { (String($0.id), $0.title) }
        case let .claude(_, _, _, options): return options
        case let .shell(request): return request.always.map { [("always", $0)] } ?? []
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
        case .codexMenu, .gemini, .claudeCode, .shell: return false
        }
    }
}

/// The way to a request's card, where there is room for a word only.
struct SidebarPermissionReview: View {
    let session: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("Review")
                .font(.system(size: 11, weight: .semibold))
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

/// What a session asks, in its row: in full and with its buttons where that is short and leaves
/// nothing to look at first, otherwise with the way to its card.
private struct RowRequest<Card: View>: View {
    let session: String
    let wish: (words: String, code: String?)
    /// nil while only the session's state is known.
    var request: PermissionRequest?
    var sending = false
    /// The answer came too late: the prompt is another one by now.
    var changed = false
    @Binding var details: Bool
    var choose: (PermissionChoice) -> Void = { _ in }
    @ViewBuilder let card: () -> Card
    /// The row has just grown under the pointer: a click meant for another one answers nothing.
    @State private var settled = false

    private var answers: Bool { request?.brief == true && !changed }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SessionLineView.text(wish.words, WorkspaceStyle.amber, code: wish.code)
                .lineLimit(answers ? nil : 1).fixedSize(horizontal: false, vertical: true)
                .help(request?.reviewText ?? wish.code ?? wish.words)
            HStack(spacing: 5) {
                if answers, let request {
                    Button(sending ? "Sending…" : request.approval ?? "Allow once") { act(.allow) }
                        .buttonStyle(PromptButtonStyle(.primary, .row)).accessibilityLabel("Allow once for " + session)
                    Button(request.denial ?? "Deny") { act(.deny) }
                        .buttonStyle(PromptButtonStyle(.secondary, .row)).accessibilityLabel("Deny for " + session)
                    Button { details.toggle() } label: { Image(systemName: "ellipsis") }
                        .buttonStyle(PromptButtonStyle(.ghost, .row)).named("All choices")
                } else {
                    Button("Review…") { details.toggle() }
                        .buttonStyle(PromptButtonStyle(.secondary, .row)).accessibilityLabel("Review permission for " + session)
                }
            }
            .disabled(sending)
            .popover(isPresented: $details) { card() }
        }
        .padding(.bottom, 3)
        .task(id: request?.reviewID) {
            settled = false
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            settled = true
        }
    }

    private func act(_ choice: PermissionChoice) { if settled { choose(choice) } }
}

extension PermissionRequest {
    /// What it wants to do in a few words, and what of that is written as it is.
    var wish: (words: String, code: String?) {
        switch self {
        case let .claudeCode(request):
            let wish = SessionLine.wish(request.ask.message)
            return ["Bash", "PowerShell"].contains(request.tool.name) ? ("Wants to run", subject) : wish
        case let .claude(detail, _, _, _): return SessionLine.wish(detail)
        case let .shell(request): return request.words
        case let .codex(approval):
            if approval.elicitation != nil { return ("Asks for your OK", nil) }
            if approval.profile != nil { return ("Wants more access", nil) }
            if approval.method == "item/commandExecution/requestApproval" { return ("Wants to run", subject) }
            guard approval.edits.count == 1 else { return (approval.edits.isEmpty ? "Wants to change files" : "Wants to change \(approval.edits.count) files", nil) }
            return ("Wants to edit", (approval.edits[0].path as NSString).lastPathComponent)
        case let .codexMenu(menu, _): return ("Wants your OK for", menu.detail)
        case let .gemini(request):
            if request.oldText != nil || request.newText != nil { return ("Wants to edit", (request.detail as NSString).lastPathComponent) }
            return ("Wants your OK for", request.detail.isEmpty ? request.title : request.detail)
        }
    }

    /// Read in full in a session's row or a notification, with nothing to look at before an answer:
    /// a short command, not a change to a file, and nothing that makes it weigh more.
    var brief: Bool {
        guard !incomplete, allowsOnce, denial != nil, notes.isEmpty, subject.count <= 120, !subject.contains(where: \.isNewline) else { return false }
        switch self {
        case let .claudeCode(request): return ["Bash", "PowerShell", "WebFetch", "WebSearch"].contains(request.tool.name)
        case let .claude(detail, _, _, _): return detail?.hasPrefix("approve Bash: ") == true && detail?.hasSuffix("…") == false
        // Why it asks weighs as much as the command: with a reason it is read on the card.
        case let .codex(request): return request.method == "item/commandExecution/requestApproval" && request.profile == nil && request.reason == nil
        case .codexMenu, .shell: return false
        case let .gemini(request): return request.oldText == nil && request.newText == nil && !request.detail.isEmpty
        }
    }
}

/// What a session asks to be allowed: over its message box in full with all its choices, elsewhere
/// as short as it can be read.
struct PermissionButtons: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var codex = CodexManager.shared
    @ObservedObject private var agents = AgentMonitor.shared
    @ObservedObject private var shells = ShellGate.shared
    @State private var details = false
    let tabID: UUID
    /// Beside one agent of the session only what that one asks is answered.
    var agent: String?
    enum Presentation { case inline, sidebar, expanded }
    var presentation: Presentation = .inline
    var pending: ToolRow?
    var closeReview: (() -> Void)?
    @State private var reviewing: PermissionRequest.ReviewID?
    @State private var stale: PermissionRequest.ReviewID?

    private var session: String { store.tab(tabID)?.name ?? "this session" }

    var body: some View {
        WithRuntime(tabID) { rt in
            if !rt.exited, rt.awaitsPermission { source(rt) }
        }
    }

    @ViewBuilder private func source(_ rt: TabRuntime) -> some View {
        if agent == nil, let request = shells.request(from: tabID) {
            controls(.shell(request), source: request.agent ?? SessionProvider.shell.label)
        } else if rt.provider == .gemini, let gemini = store.gemini[tabID] {
            GeminiRequest(session: gemini) { controls(.gemini($0), source: "Gemini") }
        } else if rt.provider == .codex, let approval = codex.approval(for: tabID) {
            let name = codex.agents[tabID]?.first { $0.id == approval.threadID }?.name ?? "Codex"
            controls(.codex(approval), source: name).disabled(codex.answering.contains(approval))
        } else if rt.provider == .claude {
            let link = ClaudeHooks.shared.link(tabID)
            ClaudeAsks(link: link) { request in
                if let request {
                    if agent == nil || agent == request.agentID {
                        // Its hook isn't told why it asks, nor that it won't wait for ever.
                        ScreenPermission(tabID: tabID, reads: presentation == .expanded && rt.statusState == .blocked) { shown in
                            let prompt = shown.flatMap { request.isOnScreen($0.detail, command: $0.snapshot?.command) ? $0.snapshot : nil }
                            controls(.claudeCode(request), source: request.asker(among: agents.agents[tabID] ?? []) ?? "Claude Code",
                                     sending: link.answered != nil, reason: request.reason(on: prompt), timeLeft: prompt?.timeLeft)
                        }.id(request.id)
                    }
                } else { screen(rt) }
            }
        } else if rt.provider == .codex { screen(rt) }
    }

    private func screen(_ rt: TabRuntime) -> some View {
        ScreenPermission(tabID: tabID) { shown in
            if let shown { controls(shown, source: rt.provider == .codex ? "Codex" : "Claude Code", reason: shown.reason, timeLeft: shown.snapshot?.timeLeft) }
            else if presentation == .expanded { waiting }
            else { review }
        }.id(rt.lastActivity)
    }

    private var popover: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(session).font(.system(size: 11, weight: .medium)).foregroundStyle(WorkspaceStyle.muted)
                .lineLimit(1).help(session).padding(.horizontal, 12).padding(.top, 8)
            PermissionButtons(tabID: tabID, agent: agent, presentation: .expanded,
                              pending: TranscriptModels.shared.existing(tabID)?.pendingTool, closeReview: { details = false })
                .padding(.bottom, 6)
        }
        // A popover follows its content's height only where that is fixed, and the parts of the
        // card know theirs once they are laid out: the command and most choices were cut off.
        .frame(width: 365).fixedSize(horizontal: false, vertical: true).background(WorkspaceStyle.paper)
    }

    @ViewBuilder private var review: some View {
        if presentation == .sidebar {
            RowRequest(session: session, wish: SessionLine.wish(store.runtime[tabID]?.shownDetail), details: $details) { popover }
        } else {
            SidebarPermissionReview(session: session) { details.toggle() }
                .help("Review permission and all choices")
                .popover(isPresented: $details) { popover }
        }
    }

    /// The status signal can arrive before either the RPC or the menu.
    private var waiting: some View {
        HStack(spacing: 10) {
            PermissionDot()
            PermissionWaitingLabel()
            Spacer(minLength: 0)
            inspect
        }.permissionBar()
    }

    private var inspect: some View {
        Button { store.showTerminal(of: tabID) } label: { Image(systemName: "terminal") }
            .buttonStyle(IconButtonStyle(size: 22)).foregroundStyle(WorkspaceStyle.muted)
            .named("Show terminal")
    }

    @ViewBuilder private func controls(_ shown: PermissionRequest, source: String, sending: Bool = false,
                                       reason: String? = nil, timeLeft: String? = nil) -> some View {
        if presentation == .expanded {
            VStack(alignment: .leading, spacing: 0) {
                if stale == shown.reviewID {
                    Text("The prompt changed. Review the current choices and try again.")
                        .font(.caption).foregroundStyle(WorkspaceStyle.amber).padding(.horizontal, 12)
                }
                PermissionPanel(source: source, request: shown, pending: pending, sending: sending, reason: reason, timeLeft: timeLeft,
                                keepWaiting: { store.keepWaiting(tabID) }, instead: { choose(.deny, for: shown, saying: $0) }) { choice in
                    choose(choice, for: shown)
                } inspect: {
                    if shown.incomplete { inspect }
                    else if case .codex(let approval) = shown, approval.method == "item/fileChange/requestApproval",
                            approval.edits.isEmpty || approval.edits.contains(where: \.looksTheSame) { inspect }
                }
            }
            .disabled(sending || closeReview != nil && reviewing != nil && reviewing != shown.reviewID)
            .onChange(of: shown.reviewID, initial: true) { _, current in
                guard let closeReview else { return }
                if let reviewing, reviewing != current { closeReview() }
                else { reviewing = current }
            }
        } else if presentation == .sidebar {
            let own = SessionProvider.allCases.contains { $0.label == source }
            RowRequest(session: session, wish: (own ? shown.wish.words : source + ": " + shown.wish.words, shown.wish.code), request: shown,
                       sending: sending, changed: stale == shown.reviewID, details: $details, choose: { choose($0, for: shown) }) { popover }
        } else if !shown.incomplete {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    Button { details.toggle() } label: { Image(systemName: "info.circle") }
                        .buttonStyle(.plain).accessibilityLabel("Review permission").help(shown.reviewText)
                        .popover(isPresented: $details) { popover }
                    PermissionActions(request: shown, sending: sending) { choose($0, for: shown) }.disabled(sending)
                }.fixedSize()
                review
            }
        } else { review }
    }

    private func choose(_ choice: PermissionChoice, for request: PermissionRequest, saying words: String? = nil) {
        if let event = NSApp.currentEvent, event.type == .leftMouseUp, event.clickCount > 1 { return }
        guard closeReview == nil || reviewing == request.reviewID else { return }
        if store.answerPermission(tabID, request: request, choice: choice, saying: words) {
            stale = nil
            closeReview?()
        } else {
            stale = request.reviewID
            if presentation != .expanded { details = true }
        }
    }
}

/// A request where its card isn't on screen: over a terminal, and for every session but the one
/// shown. The card itself stands above the message box of the selected chat.
struct PermissionElsewhere<Otherwise: View>: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var peek = TerminalPeek.shared
    @AppStorage(Prefs.sessionView) private var view = "terminal"
    let tabID: UUID
    let presentation: PermissionButtons.Presentation
    /// In its place while the card is up.
    @ViewBuilder let otherwise: () -> Otherwise

    var body: some View {
        let card = store.selectedTabID == tabID && !peek.tabs.contains(tabID) && SessionViewMode.showsTranscript(tabID, store: store, setting: view)
        if card { otherwise() } else { PermissionButtons(tabID: tabID, presentation: presentation) }
    }
}

extension PermissionElsewhere where Otherwise == EmptyView {
    init(tabID: UUID) { self.init(tabID: tabID, presentation: .inline) { EmptyView() } }
}

private struct PermissionWaitingLabel: View {
    @State private var delayed = false

    var body: some View {
        Text(delayed ? "No choices found yet. The terminal shows the prompt." : "Waiting for permission choices…")
            .font(.system(size: 12))
            .task {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                delayed = true
            }
    }
}

/// Follows what Claude Code itself is asking; nil leaves it to the screen.
struct ClaudeAsks<Content: View>: View {
    @ObservedObject var link: ClaudeLink
    @ViewBuilder let content: (ClaudeRequest?) -> Content
    var body: some View { content(link.shown) }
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
    var reads = true
    @ViewBuilder let content: (PermissionRequest?) -> Content
    @State private var request: PermissionRequest?

    var body: some View {
        content(reads ? request : nil).task(id: reads ? tabID : nil) {
            var previous: UInt64?
            while reads, !Task.isCancelled {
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
    /// It was answered, and the agent hasn't gone on yet.
    var sending = false
    /// Why Claude Code asks, and the time left until it refuses it by itself: "1:52".
    var reason: String?
    var timeLeft: String?
    var keepWaiting: () -> Void = {}
    /// Denies it with what to do instead.
    var instead: ((String) -> Void)?
    let choose: (PermissionChoice) -> Void
    @ViewBuilder let inspect: () -> Inspect
    /// What to do instead, as it is written. The field for it is there once it was asked for: the
    /// keyboard belongs to the message box.
    @State private var said: [PermissionRequest.ReviewID: String] = [:]
    @FocusState private var writing: Bool
    @Environment(\.briefCards) private var brief

    var body: some View {
        Group {
            // A command of one line and its choices share a row where they fit whole. Nothing is
            // cut to make them: what doesn't fit gets the lines it needs.
            if change == nil, timeLeft == nil, said[request.reviewID] == nil, !request.subject.contains(where: \.isNewline) {
                ViewThatFits(in: .horizontal) { row; stack }
            } else { stack }
        }
        .id(request.reviewID)
        .permissionBar().layoutPriority(1)
    }

    /// The agent of the session needs no name here; one it started does.
    private var asker: String? { SessionProvider.allCases.contains { $0.label == source } ? nil : source }

    /// The purpose is the agent's own account, so it stays quieter than what will be done.
    @ViewBuilder private var words: some View {
        if !request.notes.isEmpty {
            Text(request.notes.joined(separator: " · ")).font(.system(size: 12, weight: .medium)).foregroundStyle(WorkspaceStyle.amber)
        }
        if let reason { Text(reason).font(.system(size: 12)).foregroundStyle(WorkspaceStyle.ink) }
        if asker != nil || request.heading != nil {
            Text([asker, request.heading].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted)
        }
        Text(request.subject).font(.system(size: 12, design: .monospaced)).foregroundStyle(WorkspaceStyle.ink).textSelection(.enabled)
    }

    private var row: some View {
        HStack(spacing: 10) {
            PermissionDot()
            VStack(alignment: .leading, spacing: 2) { words }.lineLimit(1).fixedSize()
            inspect()
            Spacer(minLength: 12)
            actions.fixedSize()
        }
    }

    private var stack: some View {
        VStack(alignment: .leading, spacing: 7) {
            PermissionSection(limit: change == nil ? 140 : brief ? 150 : 240) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        PermissionDot().alignmentGuide(.firstTextBaseline) { $0[.bottom] + 1 }
                        VStack(alignment: .leading, spacing: 3) { words }
                            .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        inspect()
                    }
                    ForEach(Array((change ?? []).enumerated()), id: \.offset) { _, part in
                        VStack(alignment: .leading, spacing: 4) {
                            if let file = part.file { Text(file).font(.system(size: 11)).foregroundStyle(WorkspaceStyle.muted) }
                            DiffPreview(old: part.old, new: part.new)
                        }.padding(.leading, 17)
                    }
                }
            }
            if let timeLeft {
                HStack(spacing: 10) {
                    Text("Claude Code refuses this in \(timeLeft)").monospacedDigit().foregroundStyle(WorkspaceStyle.amber)
                    Button("Keep waiting", action: keepWaiting).buttonStyle(.plain).foregroundStyle(WorkspaceStyle.accent)
                }.font(.system(size: 12)).padding(.leading, 17)
            }
            if let text = said[request.reviewID] {
                reply(text.trimmingCharacters(in: .whitespacesAndNewlines)).padding(.leading, 17)
            } else {
                // Room for several rules in a narrow place: the way ahead is the last of the choices.
                PermissionSection(limit: 200) { actions.choicesAlongTheEdge() }.padding(.leading, 17).layoutPriority(1)
            }
        }
    }

    private var actions: PermissionActions {
        var open: (() -> Void)?
        if case .claudeCode = request, instead != nil { open = { said[request.reviewID] = "" } }
        return PermissionActions(request: request, size: .card, sending: sending, instead: open, choose: choose)
    }

    private func reply(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            CardField(prompt: "What should it do instead?", text: Binding { said[request.reviewID] ?? "" } set: { said[request.reviewID] = $0 }) {
                if !text.isEmpty { instead?(text) }
            }
            .focused($writing).onAppear { writing = true }
            .onExitCommand { said[request.reviewID] = nil }
            ChoiceRows {
                Button("Back") { said[request.reviewID] = nil }.buttonStyle(PromptButtonStyle(.ghost, .card))
                Button(sending ? "Sending…" : "Deny and send") { instead?(text) }.buttonStyle(PromptButtonStyle(.primary, .card)).disabled(text.isEmpty)
            }.choicesAlongTheEdge()
        }
    }

    /// The edit it asks about; one of several files in parts.
    private var change: [(file: String?, old: String?, new: String?)]? {
        let found: (old: String?, new: String?)
        switch request {
        case let .gemini(approval):
            if approval.oldText != nil || approval.newText != nil { found = (approval.oldText, approval.newText) }
            else if let pending, pending.id == approval.toolID { found = (pending.old, pending.new) }
            else { return nil }
        case let .claudeCode(request): found = (request.tool.old, request.tool.new)
        case .claude: found = (pending?.old, pending?.new)
        case let .codex(approval):
            let edits = approval.edits.filter { !$0.patch.isEmpty }
            return edits.isEmpty ? nil : edits.map { edit in
                (approval.edits.count > 1 ? (edit.path as NSString).lastPathComponent : nil, edit.passages.old, edit.passages.new)
            }
        case .codexMenu, .shell: return nil
        }
        return found.old == nil && found.new == nil ? nil : [(nil, found.old, found.new)]
    }
}

private struct BriefCardsKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Among other sessions, on Home and in the menu bar, a card shows less of a long plan or edit at once.
    var briefCards: Bool {
        get { self[BriefCardsKey.self] }
        set { self[BriefCardsKey.self] = newValue }
    }
}

/// Something waits for an answer.
struct PermissionDot: View {
    var body: some View {
        Circle().fill(WorkspaceStyle.amber).frame(width: 7, height: 7).accessibilityLabel("Waiting for you")
    }
}

extension View {
    /// One quiet surface above the message box, for a request and for the wait before it.
    func permissionBar() -> some View {
        padding(.leading, 12).padding(.trailing, 8).padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            .promptCard()
    }
}

/// A long edit scrolls independently of the actions. A large set of rules
/// can also scroll if the pane is too narrow for all of them.
struct PermissionSection<Content: View>: View {
    let limit: CGFloat
    @ViewBuilder let content: () -> Content
    @State private var height: CGFloat = 24

    var body: some View {
        FadingScroll {
            content().frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height = $0 }
        }
        .frame(minHeight: min(24, height), idealHeight: min(height, limit), maxHeight: min(height, limit))
    }
}

/// Content that scrolls once it has too little room, with its last lines fading for as long as
/// more of it follows below: macOS hides the scroll bar until something moves.
struct FadingScroll<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @State private var more = false

    var body: some View {
        ScrollView {
            content().onGeometryChange(for: Bool.self) { geo in
                geo.size.height - (geo.bounds(of: .scrollView)?.maxY ?? .infinity) > 6
            } action: { more = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicatorsFlash(onAppear: true)
        .mask {
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .black.opacity(more ? 0.08 : 1)], startPoint: .top, endPoint: .bottom).frame(height: 28)
            }
        }
    }
}

struct PermissionActions: View {
    let request: PermissionRequest
    /// The card above the message box has room for full-size buttons; a session's row hasn't.
    var size = PromptButtonStyle.Size.row
    var sending = false
    /// Opens the field for what to do instead.
    var instead: (() -> Void)?
    let choose: (PermissionChoice) -> Void

    struct Item {
        let title: String
        let choice: PermissionChoice
        let kind: PromptButtonStyle.Kind
    }

    /// The way out first and the way ahead last, on one line or on several: the choice that goes
    /// on is always at the bottom right, above the message box's own button.
    var items: [Item] {
        let more = request.additional.map { Item(title: $0.title, choice: .other($0.id), kind: kind($0.id)) }
        let deny = request.denial.map { Item(title: $0, choice: .deny, kind: .ghost) }
        let allow = request.approval.map { Item(title: sending ? "Sending…" : $0, choice: .allow, kind: .primary) }
        return [deny].compactMap { $0 } + more.filter { $0.kind == .ghost } + more.filter { $0.kind == .secondary }
            + more.filter { $0.kind == .primary } + [allow].compactMap { $0 }
    }

    var body: some View {
        ChoiceRows {
            if let instead {
                Button(action: instead) { Image(systemName: "text.bubble") }.buttonStyle(PromptButtonStyle(.ghost, size))
                    .accessibilityLabel("Deny and say what to do instead").help("Deny and say what to do instead")
            }
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                Button(item.title) { choose(item.choice) }.buttonStyle(PromptButtonStyle(item.kind, size))
            }
        }
    }

    /// Of the choices an agent adds, those that turn the request down are ways out too. A tool of
    /// an MCP server asks with choices of its own only, one of them the way ahead.
    private func kind(_ id: String) -> PromptButtonStyle.Kind {
        switch request {
        case let .codex(approval):
            if ["cancel", "decline"].contains(id) { return .ghost }
            return approval.elicitation != nil && id == "accept" ? .primary : .secondary
        case let .gemini(approval):
            return approval.options.contains { $0.id == id && $0.kind.hasPrefix("reject") } ? .ghost : .secondary
        default: return .secondary
        }
    }
}

/// Choices beside each other as far as they fit whole, the others on further lines, all of them
/// at the right edge. A long rule takes the lines it needs, also in a narrow pane.
struct ChoiceRows: Layout {
    /// From the left edge instead, as words are read.
    var fromTheStart = false
    private static let gap: CGFloat = 6

    private struct Line {
        var items: [(index: Int, size: CGSize)] = []
        var width: CGFloat { items.reduce(0) { $0 + $1.size.width } + ChoiceRows.gap * CGFloat(max(0, items.count - 1)) }
        var height: CGFloat { items.map(\.size.height).max() ?? 0 }
    }

    private func lines(_ subviews: Subviews, width: CGFloat) -> [Line] {
        var lines: [Line] = []
        for (index, view) in subviews.enumerated() {
            let ideal = view.sizeThatFits(.unspecified).width
            let size = view.sizeThatFits(ProposedViewSize(width: min(ideal, width), height: nil))
            if let last = lines.last, last.width + Self.gap + size.width <= width { lines[lines.count - 1].items.append((index, size)) }
            else { lines.append(Line(items: [(index, size)])) }
        }
        return lines
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = lines(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: lines.map(\.width).max() ?? 0,
                      height: lines.reduce(0) { $0 + $1.height } + Self.gap * CGFloat(max(0, lines.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        // The width it said it needs can come back a hair smaller.
        for line in lines(subviews, width: bounds.width + 0.5) {
            var x = fromTheStart ? bounds.minX : bounds.maxX - line.width
            for item in line.items {
                subviews[item.index].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                                           proposal: ProposedViewSize(width: item.size.width, height: nil))
                x += item.size.width + Self.gap
            }
            y += line.height + Self.gap
        }
    }
}

extension View {
    /// A card's choices, along its right edge.
    func choicesAlongTheEdge() -> some View { frame(maxWidth: .infinity, alignment: .trailing) }
}
