import SwiftUI
import OmuxCore

struct GeminiControls: View {
    @ObservedObject var session: GeminiSession
    var modelTextWidth: CGFloat?
    let switchAgent: (SessionProvider) -> Void
    @State private var confirmFull = false

    var body: some View {
        Menu {
            Section("Gemini") {
                if session.models.isEmpty { Text(session.connecting ? "Connecting…" : "CLI default") }
                ForEach(session.models) { choice in
                    Toggle(choice.name, isOn: Binding(get: { choice.id == session.model }, set: { on in
                        if on { Task { await session.change(choice.id, mode: false) } }
                    })).disabled(session.working || !session.ready || session.changing)
                }
            }
            Section("Switch agent") {
                Button("Claude Code") { switchAgent(.claude) }
                Button("Codex") { switchAgent(.codex) }
            }.disabled(session.working)
        } label: {
            ChipLabel(text: "Gemini · " + (session.models.first { $0.id == session.model }?.name ?? session.model)
                .replacingOccurrences(of: "gemini-", with: ""), icon: "sparkle", maxTextWidth: modelTextWidth)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Choose a Gemini model or switch agents")

        if session.ready {
            Menu {
                ForEach(session.modes) { choice in
                    Toggle(choice.name + (choice.detail.isEmpty ? "" : " · " + choice.detail),
                           isOn: Binding(get: { choice.id == session.mode }, set: { on in
                        guard on else { return }
                        if choice.id == "yolo" { confirmFull = true }
                        else { Task { await session.change(choice.id, mode: true) } }
                    }))
                }
            } label: {
                ChipLabel(text: session.modes.first { $0.id == session.mode }?.name ?? session.mode,
                          icon: session.working ? "lock.fill" : "lock.shield", maxTextWidth: 80)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .disabled(session.working || session.changing)
            .help(session.working ? "Gemini can change approval mode after this prompt finishes." : "Gemini approval mode for this session")
            .alert("Let Gemini approve every tool call?", isPresented: $confirmFull) {
                Button("Cancel", role: .cancel) {}
                Button("Allow all tools", role: .destructive) { Task { await session.change("yolo", mode: true) } }
            } message: { Text("Gemini will be able to run commands and edit files without waiting for approval in this session.") }
        }
    }
}

struct GeminiStatusCard: View {
    @EnvironmentObject var store: Store
    @ObservedObject var session: GeminiSession
    let tabID: UUID
    let pending: ToolRow?

    var body: some View {
        if let approval = session.approvals.first {
            PermissionButtons(tabID: tabID, presentation: .expanded, pending: pending)
                .id(approval.id)
        } else if let error = session.error {
            Card(color: Palette.needs, title: session.ready ? "Gemini’s request failed" : "Gemini isn’t connected", icon: "sparkle") {
                Text(error).font(.system(size: 12)).foregroundStyle(WorkspaceStyle.text).textSelection(.enabled).lineLimit(4).help(error)
                if !session.ready {
                    Text("If you are signed out, sign in with the Gemini CLI, then return here.").font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted)
                }
            } actions: {
                Button("Open Gemini CLI") { store.openGeminiCLI(for: tabID) }.buttonStyle(PromptButtonStyle(.secondary, .card))
                if !session.ready {
                    Button("Retry") { Task { await session.connect() } }.buttonStyle(PromptButtonStyle(.primary, .card))
                }
            }
        } else if session.connecting {
            HStack {
                ProgressView().controlSize(.small)
                Text(session.sessionID == nil ? "Connecting to Gemini…" : "Resuming Gemini…").font(.callout)
            }.foregroundStyle(.secondary).padding(.vertical, 8)
        }
    }
}
