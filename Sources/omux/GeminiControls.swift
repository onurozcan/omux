import SwiftUI
import OmuxCore

struct GeminiControls: View {
    @ObservedObject var session: GeminiSession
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
                .replacingOccurrences(of: "gemini-", with: ""), icon: "sparkle")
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
                ChipLabel(text: session.modes.first { $0.id == session.mode }?.name ?? session.mode, icon: "lock.shield")
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .disabled(session.working || session.changing)
            .help("Gemini approval mode for this session")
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
            Card(color: Palette.needs, title: "Allow this?", icon: "hand.raised", subtitle: "Gemini is waiting for your permission") {
                Text(approval.title).textSelection(.enabled).font(.system(.callout, design: .monospaced))
                if !approval.detail.isEmpty && approval.detail != approval.title {
                    ScrollView { Text(approval.detail).textSelection(.enabled).font(.caption.monospaced()) }.frame(maxHeight: 84)
                }
                if approval.oldText != nil || approval.newText != nil {
                    DiffPreview(old: approval.oldText, new: approval.newText)
                } else if let pending, pending.id == approval.toolID, pending.old != nil || pending.new != nil {
                    DiffPreview(old: pending.old, new: pending.new)
                }
                HStack {
                    ForEach(approval.options) { option in
                        Button(option.name) { session.answer(approval.id, option: option.id) }
                            .buttonStyle(PromptButtonStyle(option.kind == "allow_once" ? .primary : .ghost))
                    }
                    if !approval.options.contains(where: { $0.kind.hasPrefix("reject") }) {
                        Button("Cancel") { session.answer(approval.id, option: nil) }
                    }
                }
            }
        } else if let error = session.error {
            Card(color: Palette.needs, title: "Gemini CLI", icon: "sparkle", subtitle: session.ready ? "Request failed" : "Connection needed") {
                Text(error).textSelection(.enabled).font(.callout).lineLimit(4).help(error)
                HStack {
                    if !session.ready {
                        Button("Retry") { Task { await session.connect() } }.buttonStyle(PromptButtonStyle(.primary))
                    }
                    Button("Open Gemini CLI") { store.openGeminiCLI(for: tabID) }.buttonStyle(PromptButtonStyle())
                    Text("Sign in there, then return here.").font(.caption).foregroundStyle(.secondary)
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
