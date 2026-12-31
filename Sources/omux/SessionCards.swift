import SwiftUI

/// What a session asks now, with the buttons that answer it: over its message box, and in its
/// place at Home.
struct SessionCards: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var model: SessionTranscript
    /// What Claude Code tells omux itself; quiet for other agents.
    @ObservedObject private var hooks: ClaudeLink
    @ObservedObject private var codex = CodexManager.shared
    @ObservedObject private var delivery = PromptDelivery.shared
    @ObservedObject private var desk = AgentDesk.shared
    private let provider: SessionProvider
    private let runtime: TabRuntime
    private var tabID: UUID { model.tabID }

    init(model: SessionTranscript, provider: SessionProvider, runtime: TabRuntime) {
        self.model = model
        self.provider = provider
        self.runtime = runtime
        hooks = ClaudeHooks.shared.link(model.tabID)
    }

    var body: some View {
        let pending = model.pendingTool
        // What Claude Code asks omux itself has its card whatever the terminal says: that never
        // mentions what a background agent waits for.
        let asked = provider == .claude ? hooks.shown : nil
        if let signIn = desk.signIns[tabID] { SignInCard(tabID: tabID, signIn: signIn) }
        if hooks.again, asked == nil, runtime.statusKind == "permission" {
            Text("Claude Code wants this confirmed again.").font(.caption).foregroundStyle(WorkspaceStyle.amber)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12)
        }
        if runtime.wants != nil {
            PermissionButtons(tabID: tabID, presentation: .expanded)
        } else if provider == .gemini, let session = store.gemini[tabID] {
            GeminiStatusCard(session: session, tabID: tabID, pending: pending)
        } else if let asked, let plan = asked.plan {
            PlanCard(tabID: tabID, plan: plan, request: asked, sending: hooks.answered != nil, note: hooks.planNote).id(asked.id)
        } else if provider == .claude, runtime.statusState == .blocked, asked == nil, let pending, pending.name == "ExitPlanMode", let plan = pending.new {
            PlanCard(tabID: tabID, plan: plan, note: hooks.planNote)
        } else if asked?.asksQuestion == true || provider == .claude && runtime.statusState == .blocked && asked == nil
                    && (runtime.awaitsQuestion || pending?.name == "AskUserQuestion" && !runtime.awaitsPermission) {
            ClaudeQuestion(model: model)
        } else if runtime.awaitsPermission || codex.approval(for: tabID) != nil {
            PermissionButtons(tabID: tabID, presentation: .expanded, pending: pending)
        } else if provider == .codex, let input = codex.question(for: tabID) {
            CodexQuestionCard(input: input, tabID: tabID, source: codex.source(of: input, in: tabID)).id(input.id)
        } else if provider == .codex, runtime.statusState == .blocked {
            // Non-approval prompts without a structured question.
            HStack(spacing: 10) {
                PermissionDot()
                Text(runtime.statusDetail ?? "Codex needs input").font(.system(size: 12)).foregroundStyle(WorkspaceStyle.ink).lineLimit(2)
                Spacer(minLength: 0)
                Button("Show terminal") { store.showTerminal(of: tabID) }.buttonStyle(PromptButtonStyle(.secondary, .card))
            }.permissionBar()
        } else if provider == .codex, runtime.asks?.isStart == true {
            ScreenPromptCard(tabID: tabID, starting: false)
        } else if codexPlanWaits {
            CodexPlanCard(tabID: tabID)
        } else if provider == .claude, !runtime.exited, runtime.busy || runtime.asks?.isStart == true {
            // Starting only once a prompt was sent and waits for it: a stopped session's shell
            // is no start, whatever its screen shows.
            ScreenPromptCard(tabID: tabID, starting: runtime.statusState == nil && !(delivery.starting[tabID] ?? []).isEmpty,
                             blocked: runtime.statusState == .blocked)
        }
    }

    /// The latest answer is a plan Codex made in Plan mode, and nothing was said to it.
    private var codexPlanWaits: Bool {
        provider == .codex && codex.settings[tabID]?.plan == true && [.done, .idle].contains(runtime.statusState) && runtime.statusKind != "interrupted"
            && model.blocks.last { $0.kind == .user || $0.plan }?.plan == true
    }
}

extension Store {
    /// Shows a session's terminal, for what is answered only there. From Home the session comes first.
    func showTerminal(of id: UUID) {
        if MenuBar.shared.isOpen { reveal(id) }
        if selectedTabID != id { selectedTabID = id }
        TerminalPeek.shared.show(id, store: self)
    }
}
