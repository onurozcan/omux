import SwiftUI

/// A request from an agent. Keep the actions reachable
/// in a short split pane and scroll just the answers for long lists.
struct QuestionPanel<Content: View, Footer: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Who asks, when it isn't the session's own agent, or what this is, when it isn't a question.
    var heading: String?
    var step = 0
    @ViewBuilder var content: () -> Content
    @ViewBuilder var footer: () -> Footer
    @State private var height: CGFloat = 120
    /// The first look at the height isn't a change to animate: the card is only just appearing.
    @State private var measured = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let heading {
                Text(heading).font(.system(size: 11, weight: .medium)).foregroundStyle(WorkspaceStyle.muted).lineLimit(1)
                    .padding(.horizontal, 12).padding(.top, 8)
            }
            FadingScroll {
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.top, heading == nil ? 9 : 2).padding(.bottom, 6)
                    .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { now in
                        height = now
                        if !measured { DispatchQueue.main.async { measured = true } }
                    }
            }
            .id(step)
            .frame(minHeight: min(64, height), idealHeight: min(height, 300), maxHeight: min(height, 300))
            .animation(reduceMotion || !measured ? nil : .easeOut(duration: 0.16), value: height)
            footer()
        }
        .promptCard()
        .layoutPriority(1)
    }
}

/// The question itself, above its answers.
struct QuestionTitle: View {
    let text: String

    var body: some View {
        Text(text).font(.system(size: 13, weight: .semibold)).foregroundStyle(WorkspaceStyle.ink).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The answers to choose from: a line each, with what an answer means beside it where that fits
/// for all of them, otherwise below it.
struct QuestionChoices: View {
    struct Choice {
        let title: String
        var detail = ""
        var selected = false
        var highlighted = false
        var enabled = true
    }
    let choices: [Choice]
    var multi = false
    let pick: (Int) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) { rows(inline: true); rows(inline: false) }
            // The marks stand below the first letter of the question.
            .padding(.horizontal, -QuestionChoice.inset)
    }

    private func rows(inline: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(choices.indices, id: \.self) { index in
                QuestionChoice(choice: choices[index], multi: multi, inline: inline) { pick(index) }.disabled(!choices[index].enabled)
            }
        }
    }
}

private struct QuestionChoice: View {
    static let inset: CGFloat = 7
    let choice: QuestionChoices.Choice
    let multi: Bool
    let inline: Bool
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let selected = choice.selected
        let layout = inline ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 9)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 1))
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: multi ? (selected ? "checkmark.square.fill" : "square") :
                        (selected ? "largecircle.fill.circle" : "circle"))
                    .font(.system(size: 12)).foregroundStyle(selected ? WorkspaceStyle.accent : WorkspaceStyle.muted)
                    .frame(width: 14).accessibilityHidden(true)
                layout {
                    Text(choice.title).font(.system(size: 13, weight: .medium)).foregroundStyle(WorkspaceStyle.ink)
                    if !choice.detail.isEmpty {
                        Text(choice.detail).font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted)
                    }
                }.fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, Self.inset).padding(.vertical, 5)
            .background(selected ? WorkspaceStyle.accent.opacity(0.12) : hovering || choice.highlighted ? WorkspaceStyle.hover : .clear,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(choice.title).accessibilityHint(choice.detail)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: selected)
    }
}

/// An answer to write oneself, a row like the ones to choose from.
struct QuestionField<Field: View>: View {
    var icon = "pencil"
    /// Being written, or written.
    let active: Bool
    @ViewBuilder let field: () -> Field

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 12)).frame(width: 14).foregroundStyle(WorkspaceStyle.muted).accessibilityHidden(true)
            field()
        }
        .font(.system(size: 13)).textFieldStyle(.plain)
        .padding(.horizontal, QuestionChoice.inset).padding(.vertical, 5).frame(minHeight: 28)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(WorkspaceStyle.accent.opacity(active ? 0.6 : 0)))
        .padding(.horizontal, -QuestionChoice.inset)
    }
}

/// Below the answers: the ways out and to the terminal, how far along it is, and the way ahead.
struct QuestionFoot<Out: View, Ahead: View>: View {
    @EnvironmentObject private var store: Store
    let tabID: UUID
    let agent: SessionProvider
    /// "2 of 3"
    var place: String?
    @ViewBuilder let out: () -> Out
    @ViewBuilder let ahead: () -> Ahead

    var body: some View {
        HStack(spacing: 6) {
            out()
            if agent != .gemini {
                Button { store.showTerminal(of: tabID) } label: { Image(systemName: "terminal").font(.system(size: 12)) }
                    .buttonStyle(IconButtonStyle(size: 24)).foregroundStyle(WorkspaceStyle.muted)
                    .accessibilityLabel("Show terminal").help("Show the terminal (⌥⌘P)")
            }
            Spacer(minLength: 0)
            if let place { Text(place).font(.system(size: 11).monospacedDigit()).foregroundStyle(WorkspaceStyle.muted).padding(.trailing, 4) }
            ahead()
        }
        .padding(.leading, 6).padding(.trailing, 8).padding(.bottom, 8)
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
                Image(systemName: sending ? "arrow.up" : "arrow.right").font(.system(size: 11, weight: .bold))
            }
        }
        .buttonStyle(PromptButtonStyle(.primary, .card)).disabled(!enabled).accessibilityLabel(title)
    }
}

struct CodexQuestionCard: View {
    let input: CodexInput
    let tabID: UUID
    let source: String

    var body: some View {
        AgentQuestionCard(input: input, tabID: tabID, agent: .codex, source: input.form?.server ?? source) { skipping in
            if !skipping, let page = input.form?.url { NSWorkspace.shared.open(page) }
            Task { await CodexManager.shared.submit(input, tabID: tabID, skipping: skipping) }
        }
    }
}

/// The questions an agent asks, one at a time, with a review at the end when there are several.
struct AgentQuestionCard: View {
    @ObservedObject var input: AgentQuestions
    let tabID: UUID
    let agent: SessionProvider
    let source: String
    /// Sends the answers, or skips the request where the agent can go on without them.
    let submit: (_ skipping: Bool) -> Void
    /// Turns the questions down to talk about them first.
    var discuss: (() -> Void)?
    @FocusState private var editing: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A form's fields stand together, on one page.
    private var count: Int { input.form == nil ? input.prompts.count : 1 }
    private var review: Bool { input.page == count }
    private var current: AgentQuestions.Prompt? { review || input.form != nil ? nil : input.prompts[input.page] }
    private var heading: String? {
        if let form = input.form { return source + (form.url != nil ? " asks to open a page" : form.fields.isEmpty ? " asks for your OK" : " asks for your input") }
        if review { return "Your answers" }
        return source == agent.label ? nil : source + " asks"
    }
    /// The way ahead.
    private var way: String {
        if let form = input.form { return form.url != nil ? "Open page" : form.fields.isEmpty ? "Accept" : "Send answer" }
        return count == 1 ? "Send answer" : review ? "Send answers" : input.page + 1 == count ? "Review" : "Continue"
    }
    private var canProceed: Bool {
        if let current { return !input.answers(for: current).isEmpty }
        return input.complete
    }

    var body: some View {
        QuestionPanel(heading: heading, step: input.page) {
            VStack(alignment: .leading, spacing: 5) {
                if let form = input.form { fields(form) } else if let current { question(current) } else { summary }
            }
            .disabled(input.sending)
        } footer: {
            // Not among the answers: below a long form it would be out of sight.
            if let error = input.error {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(WorkspaceStyle.red).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12).padding(.bottom, 6)
            }
            QuestionFoot(tabID: tabID, agent: agent, place: count > 1 && !review ? "\(input.page + 1) of \(count)" : nil) {
                if input.form != nil {
                    Button("Decline") { submit(true) }.buttonStyle(PromptButtonStyle(.ghost, .card))
                        .help("Go on without giving \(source) an answer")
                } else if input.page > 0 {
                    Button("Back") { move(to: input.page - 1) }.buttonStyle(PromptButtonStyle(.secondary, .card))
                } else if !input.blocking {
                    Button("Skip request") { submit(true) }.buttonStyle(PromptButtonStyle(.ghost, .card))
                } else if let discuss {
                    Button("Chat about this", action: discuss).buttonStyle(PromptButtonStyle(.ghost, .card))
                        .help("Discuss the question with \(source) before you answer")
                }
            } ahead: {
                if input.sending {
                    ProgressView().controlSize(.small)
                    Text("Sending…").font(.caption).foregroundStyle(WorkspaceStyle.muted)
                } else {
                    QuestionAction(way,
                                   sending: review || count == 1, enabled: canProceed, action: advance)
                }
            }
            .disabled(input.sending)
        }
        .task(id: input.sending) {
            guard input.sending else { return }
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            if input.sending { input.error = "Waiting for \(source) to confirm. Check the session terminal for progress." }
        }
    }

    @ViewBuilder
    private func fields(_ form: McpForm) -> some View {
        if !form.message.isEmpty { QuestionTitle(text: form.message) }
        if let page = form.url {
            // In full: where it leads is what there is to decide on.
            Text(page.absoluteString).font(.system(size: 12, design: .monospaced))
                .foregroundStyle(WorkspaceStyle.text).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        ForEach(form.prompts, id: \.id) { prompt in
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(prompt.question).foregroundStyle(WorkspaceStyle.text)
                    if prompt.optional == true { Text("optional").foregroundStyle(WorkspaceStyle.faint) }
                }.font(.system(size: 12, weight: .medium))
                if let detail = prompt.detail, !detail.isEmpty {
                    Text(detail).font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted).fixedSize(horizontal: false, vertical: true)
                }
                answers(prompt)
            }.padding(.bottom, 3)
        }
    }

    @ViewBuilder
    private func question(_ prompt: AgentQuestions.Prompt) -> some View {
        QuestionTitle(text: prompt.question)
        answers(prompt)
    }

    @ViewBuilder
    private func answers(_ prompt: AgentQuestions.Prompt) -> some View {
        if !prompt.choices.isEmpty {
            if prompt.multiple { Text("Choose all that apply").font(.system(size: 11)).foregroundStyle(WorkspaceStyle.muted) }
            QuestionChoices(choices: prompt.choices.enumerated().map { .init(title: $1.label, detail: $1.description ?? "", selected: chosen($0, prompt)) },
                            multi: prompt.multiple) { index in
                editing = nil
                input.select(index, for: prompt)
            }
        }
        if prompt.closed != true { typed(prompt) }
    }

    private func typed(_ prompt: AgentQuestions.Prompt) -> some View {
        let value = Binding<String>(get: { input.text(for: prompt) }, set: { input.type($0, for: prompt) })
        let hint = prompt.secret ? "Private answer" : prompt.hint ?? (prompt.choices.isEmpty ? "Your answer" : "Or write your own answer")
        let shown = Text(hint).foregroundStyle(WorkspaceStyle.faint)
        return QuestionField(icon: prompt.secret ? "lock" : "pencil", active: editing == prompt.id || !value.wrappedValue.isEmpty) {
            Group {
                if prompt.secret { SecureField(hint, text: value, prompt: shown) }
                else { TextField(hint, text: value, prompt: shown, axis: .vertical).lineLimit(1...5) }
            }
            .focused($editing, equals: prompt.id).onSubmit(advance)
        }
    }

    private func chosen(_ index: Int, _ prompt: AgentQuestions.Prompt) -> Bool {
        if case .choices(let selection) = input.replies[prompt.id] { return selection.contains(index) }
        return false
    }

    private var summary: some View {
        ForEach(input.prompts.indices, id: \.self) { i in
            let prompt = input.prompts[i]
            Button { move(to: i) } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(prompt.question).font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted)
                        Text(prompt.secret ? "Private answer" : input.answers(for: prompt).joined(separator: ", "))
                            .font(.system(size: 13, weight: .medium)).foregroundStyle(WorkspaceStyle.ink)
                    }.fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Image(systemName: "pencil").font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted)
                }
                .padding(.horizontal, 9).padding(.vertical, 5).background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .multilineTextAlignment(.leading).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Edit this answer")
        }
    }

    private func move(to page: Int) {
        editing = nil
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) { input.page = page }
    }

    private func advance() {
        guard canProceed, !input.sending else { return }
        if count > 1 && !review { move(to: input.page + 1) }
        else { submit(false) }
    }
}
