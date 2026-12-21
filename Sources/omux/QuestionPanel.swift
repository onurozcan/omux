import SwiftUI

/// The same request can be opened in chat or Inbox. Keep the actions reachable
/// in a short split pane and scroll just the answers for long lists.
struct QuestionPanel<Content: View, Footer: View>: View {
    @EnvironmentObject private var store: Store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tabID: UUID
    let agent: FlowAgent
    let source: String
    let title: String
    var step = 0
    var count = 1
    @ViewBuilder var content: () -> Content
    @ViewBuilder var footer: () -> Footer
    @State private var height: CGFloat = 180

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                WorkspaceEmblem(agent: agent, size: 22)
                Text(source).foregroundStyle(WorkspaceStyle.text).lineLimit(1)
                Text("·").foregroundStyle(WorkspaceStyle.faint)
                Text(title).foregroundStyle(WorkspaceStyle.accent).lineLimit(1).layoutPriority(1)
                Spacer(minLength: 0)
                if agent != .gemini {
                    Button {
                        store.showConversation(tabID)
                        TerminalPeek.shared.show(tabID, store: store)
                    } label: { Image(systemName: "terminal") }
                    .buttonStyle(IconButtonStyle(size: 24)).foregroundStyle(WorkspaceStyle.muted)
                    .accessibilityLabel("Open session terminal").help("Show the terminal (⌥⌘P)")
                }
            }
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 14).padding(.vertical, 9)
            if count > 1 {
                ProgressView(value: Double(min(step + 1, count + 1)), total: Double(count + 1))
                    .progressViewStyle(.linear).controlSize(.mini).tint(WorkspaceStyle.accent)
                    .padding(.horizontal, 15).padding(.bottom, 9)
            }
            ScrollView {
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.bottom, 12)
                    .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height = $0 }
            }
            .id(step)
            .scrollBounceBehavior(.basedOnSize)
            .frame(minHeight: min(76, height), idealHeight: min(height, 310), maxHeight: min(height, 310))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: height)
            footer()
        }
        .background(WorkspaceStyle.paper, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(WorkspaceStyle.accent.opacity(0.32)).allowsHitTesting(false))
        .padding(.horizontal, 12).padding(.vertical, 4)
        .layoutPriority(1)
    }
}

struct QuestionChoice: View {
    let title: String
    let detail: String
    var multi = false
    var selected = false
    var highlighted = false
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: multi ? (selected ? "checkmark.square.fill" : "square") :
                        (selected ? "largecircle.fill.circle" : "circle"))
                    .foregroundStyle(selected ? WorkspaceStyle.accent : WorkspaceStyle.muted)
                    .frame(width: 15).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(WorkspaceStyle.ink)
                    if !detail.isEmpty {
                        Text(detail).font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted)
                    }
                }.fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 11).padding(.vertical, 9)
            .background(selected ? WorkspaceStyle.accent.opacity(0.09) :
                (hovering || highlighted ? WorkspaceStyle.hover : WorkspaceStyle.well), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(selected ? WorkspaceStyle.accent.opacity(0.64) : WorkspaceStyle.stroke))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title).accessibilityHint(detail)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: selected)
    }
}

struct QuestionAction: View {
    let title: String
    let sending: Bool
    let enabled: Bool
    let action: () -> Void

    init(_ title: String, sending: Bool, enabled: Bool = true, action: @escaping () -> Void) {
        self.title = title
        self.sending = sending
        self.enabled = enabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                Image(systemName: sending ? "arrow.up" : "arrow.right")
            }
            .font(.system(size: 12, weight: .semibold)).lineLimit(1)
            .foregroundStyle(enabled ? WorkspaceStyle.onAccent : WorkspaceStyle.faint)
            .padding(.horizontal, 12).frame(height: 29)
            .background(enabled ? WorkspaceStyle.accent : WorkspaceStyle.hover, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled).accessibilityLabel(title)
    }
}

struct CodexQuestionCard: View {
    @ObservedObject var input: CodexInput
    let tabID: UUID
    let source: String
    @FocusState private var editing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var count: Int { input.prompts.count }
    private var review: Bool { input.page == count }
    private var current: CodexInput.Prompt? { review ? nil : input.prompts[input.page] }
    private var title: String {
        if review { return "Review answers" }
        return count > 1 ? "Question \(input.page + 1) of \(count)" : "Question"
    }
    private var canProceed: Bool {
        if let current { return !input.answers(for: current).isEmpty }
        return input.result() != nil
    }

    var body: some View {
        QuestionPanel(tabID: tabID, agent: .codex, source: source, title: title, step: input.page, count: count) {
            VStack(alignment: .leading, spacing: 6) {
                Group {
                    if let current { question(current) } else { summary }
                }
                .disabled(input.sending)
                if let error = input.error {
                    Label(error, systemImage: "exclamationmark.circle")
                        .font(.caption).foregroundStyle(WorkspaceStyle.red)
                }
            }
        } footer: {
            HStack(spacing: 8) {
                if input.page > 0 {
                    Button("Back") { move(to: input.page - 1) }.buttonStyle(PromptButtonStyle())
                } else if !input.blocking {
                    Button("Skip request") { submit(skipping: true) }.buttonStyle(PromptButtonStyle(.ghost))
                }
                Spacer(minLength: 0)
                if input.sending {
                    ProgressView().controlSize(.small)
                    Text("Sending…").font(.caption).foregroundStyle(WorkspaceStyle.muted)
                } else {
                    QuestionAction(count == 1 ? "Send answer" : review ? "Send answers" : input.page + 1 == count ? "Review" : "Continue",
                                   sending: review || count == 1, enabled: canProceed, action: advance)
                }
            }
            .disabled(input.sending)
            .padding(.horizontal, 14).padding(.bottom, 12)
        }
        .task(id: input.sending) {
            guard input.sending else { return }
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            if input.sending { input.error = "Waiting for Codex to confirm. Check the session terminal for progress." }
        }
    }

    @ViewBuilder
    private func question(_ prompt: CodexInput.Prompt) -> some View {
        Text(prompt.question).font(.system(size: 15, weight: .semibold))
            .foregroundStyle(WorkspaceStyle.ink).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true).padding(.bottom, 3)
        if !prompt.choices.isEmpty {
            if prompt.multiple { Text("Choose all that apply").font(.caption).foregroundStyle(WorkspaceStyle.muted) }
            ForEach(prompt.choices.indices, id: \.self) { index in
                let choice = prompt.choices[index]
                QuestionChoice(title: choice.label, detail: choice.description ?? "", multi: prompt.multiple,
                               selected: chosen(index, prompt)) {
                    editing = false
                    input.select(index, for: prompt)
                }
            }
        }
        let value = Binding<String>(get: {
            if case .text(let text) = input.replies[prompt.id] { return text }
            return ""
        }, set: { input.type($0, for: prompt) })
        HStack(spacing: 9) {
            Image(systemName: prompt.secret ? "lock" : "pencil").frame(width: 15).foregroundStyle(WorkspaceStyle.muted)
            if prompt.secret {
                SecureField("Private answer", text: value)
            } else {
                TextField(prompt.choices.isEmpty ? "Your answer" : "Or write your own answer", text: value, axis: .vertical)
                    .lineLimit(1...5)
            }
        }
        .font(.system(size: 13)).textFieldStyle(.plain).focused($editing).onSubmit(advance)
        .padding(.horizontal, 11).padding(.vertical, 9)
        .background(WorkspaceStyle.well, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9)
            .strokeBorder(editing || !value.wrappedValue.isEmpty ? WorkspaceStyle.accent.opacity(0.65) : WorkspaceStyle.stroke))
    }

    private func chosen(_ index: Int, _ prompt: CodexInput.Prompt) -> Bool {
        if case .choices(let selection) = input.replies[prompt.id] { return selection.contains(index) }
        return false
    }

    private var summary: some View {
        ForEach(input.prompts.indices, id: \.self) { i in
            let prompt = input.prompts[i]
            Button { move(to: i) } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(prompt.question).font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted)
                        Text(prompt.secret ? "Private answer" : input.answers(for: prompt).joined(separator: ", "))
                            .font(.system(size: 13, weight: .medium)).foregroundStyle(WorkspaceStyle.ink)
                    }.fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Image(systemName: "pencil").foregroundStyle(WorkspaceStyle.muted)
                }
                .padding(10).background(WorkspaceStyle.well, in: RoundedRectangle(cornerRadius: 9))
                .multilineTextAlignment(.leading).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Edit this answer")
        }
    }

    private func move(to page: Int) {
        editing = false
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) { input.page = page }
    }

    private func advance() {
        guard canProceed, !input.sending else { return }
        if count > 1 && !review { move(to: input.page + 1) }
        else { submit() }
    }

    private func submit(skipping: Bool = false) {
        Task { await CodexManager.shared.submit(input, tabID: tabID, skipping: skipping) }
    }
}
