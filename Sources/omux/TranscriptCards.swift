import SwiftUI

// The native cards the transcript view shows above the compose box when the agent waits:
// a permission with the pending edit, a plan, a question, or a prompt only on the screen.

/// What Claude Code draws on the terminal that omux recognizes, in one place. Taken from
/// Claude Code 2.1.317; a new version that rewords a prompt breaks these, nothing else.
enum ClaudeScreen {
    static let version = "2.1.317"
    static let trustFolder = "trust this folder"
    static let switchModel = "Switch model?"
    static let changeEffort = "Change effort level?"
    /// The permission prompt's second option, when it is a "don't ask again" rather than a "No".
    static let allowForSession = ["don't ask again", "allow all"]
    static let modeHint = "shift+tab"
    /// The footer below the prompt is authoritative. Tips and permission dialogs
    /// often name a different mode in the preceding rows.
    static func permissionMode(_ lines: [String]) -> String? {
        for raw in lines.reversed() {
            let line = raw.trimmingCharacters(in: .whitespaces).lowercased()
            if line.hasPrefix("────") { break }
            let marker = line.hasPrefix("⏵") || line.hasPrefix("⏸")
            let status = line.drop(while: { "⏵⏸▶︎⏩ ".contains($0) })
            for (phrase, mode) in [("accept edits", "accept edits"), ("auto mode", "auto"), ("plan mode", "plan"),
                                   ("bypass permissions", "bypass"), ("manual mode", "default")] {
                if status.hasPrefix(phrase + " on"), marker || line.contains(modeHint) { return mode }
            }
            if line.hasPrefix("? for shortcuts") { return "default" }
        }
        // Older versions have no mode marker for manual approval.
        return showsPrompt(lines) ? "default" : nil
    }
    /// Whether the screen shows Claude Code's own prompt box, a `❯` between two rules: it is up
    /// and waiting, with nothing to answer first.
    static func showsPrompt(_ lines: [String]) -> Bool {
        let trimmed = lines.map { $0.trimmingCharacters(in: .whitespaces) }
        let rule = trimmed.contains { $0.count > 10 && $0.allSatisfy { $0 == "─" } }
        return rule && trimmed.contains { $0.hasPrefix("❯") || $0 == ">" || $0.hasPrefix("> ") }
    }
    /// A reply line in the TUI starts with this marker.
    static let reply = "● "
    /// Lines that end a reply: tool results, the prompt box, spinners.
    static let replyEnds = ["⎿", "╭", "╰", "│", "─", "> ", "✻", "✶", "✽", "✢", "·", "⏵", "⏺"]
}

/// Allow or deny the tool the agent is waiting on, with the edit it wants to make.
struct PermissionCard: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var codex = CodexManager.shared
    let tabID: UUID
    let provider: SessionProvider
    let pending: ToolRow?

    var body: some View { WithRuntime(tabID) { _ in sessionBody } }

    /// Drawn again whenever this session's live state changes; see `WithRuntime`.
    @ViewBuilder private var sessionBody: some View {
        let approval = codex.approval(for: tabID)
        let runtime = store.runtime[tabID]
        let detail = approval?.detail
            ?? runtime?.statusDetail.map { $0.replacingOccurrences(of: #"^approve "#, with: "", options: .regularExpression) }
            ?? "The agent is waiting for permission"
        Card(color: Palette.needs, title: "Allow this?", icon: "hand.raised", subtitle: "\(provider == .codex ? "Codex" : "Claude Code") is waiting for your permission") {
            Text(detail).font(.system(size: 11.5, design: .monospaced)).lineLimit(3).textSelection(.enabled)
                .padding(.horizontal, 8).padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            if let pending, pending.old != nil || pending.new != nil, provider == .claude {
                DiffPreview(old: pending.old, new: pending.new)
            }
            HStack(spacing: 8) {
                Button("Allow") { store.answerPermission(tabID, allow: true, codexApproval: approval) }.buttonStyle(PromptButtonStyle(.primary))
                if provider == .claude, secondOptionAllows {
                    Button("Allow for session") { store.sendKeys("2", to: tabID) }.buttonStyle(PromptButtonStyle())
                        .help("Claude Code's second option: yes, and don't ask again for this during the session")
                }
                Button("Deny") { store.answerPermission(tabID, allow: false, codexApproval: approval) }.buttonStyle(PromptButtonStyle(.ghost))
                if provider == .claude {
                    Text("or queue a follow-up below").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .controlSize(.small)
            .disabled(approval.map { codex.answering.contains($0) } ?? false)
        }
    }

    /// Only when the prompt's option 2 really is "don't ask again"; on a two-option prompt it would be "No".
    private var secondOptionAllows: Bool {
        let lines = store.screenLines(tabID, count: 24)
        guard let option = lines.first(where: { $0.range(of: #"^\s*(❯\s*)?2\.\s"#, options: .regularExpression) != nil }) else { return false }
        return ClaudeScreen.allowForSession.contains { option.localizedCaseInsensitiveContains($0) }
    }
}

/// A few lines of what an edit removes and adds.
struct DiffPreview: View {
    let old: String?
    let new: String?

    var body: some View {
        let removed = old?.split(separator: "\n", omittingEmptySubsequences: false).prefix(12) ?? []
        let added = new?.split(separator: "\n", omittingEmptySubsequences: false).prefix(12) ?? []
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(removed.enumerated()), id: \.offset) { _, line in
                    Text("- " + line).foregroundStyle(Palette.error).frame(maxWidth: .infinity, alignment: .leading).background(Palette.error.opacity(0.1))
                }
                ForEach(Array(added.enumerated()), id: \.offset) { _, line in
                    Text("+ " + line).foregroundStyle(Palette.done).frame(maxWidth: .infinity, alignment: .leading).background(Palette.done.opacity(0.1))
                }
                if (old?.split(separator: "\n").count ?? 0) > 12 || (new?.split(separator: "\n").count ?? 0) > 12 {
                    Text("…").foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 11, design: .monospaced))
            .padding(6)
        }
        .frame(maxHeight: 180)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
    }
}

/// Claude Code's plan, with the approval options its prompt offers:
/// "Yes, and auto-accept edits", "Yes, and manually approve edits", "No, keep planning".
struct PlanCard: View {
    @EnvironmentObject var store: Store
    let tabID: UUID
    let plan: String

    var body: some View {
        Card(color: Palette.agent, title: "Plan ready", icon: "list.bullet.clipboard", subtitle: "Approve it to start the work, or keep planning") {
            ScrollView {
                MarkdownText(plan).frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
            .frame(maxHeight: 260)
            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            HStack(spacing: 8) {
                Button("Approve, auto-accept edits") { store.sendKeys("1", to: tabID) }.buttonStyle(PromptButtonStyle(.primary))
                Button("Approve, ask for each edit") { store.sendKeys("2", to: tabID) }.buttonStyle(PromptButtonStyle())
                Button("Keep planning") { store.sendKeys("3", to: tabID) }.buttonStyle(PromptButtonStyle(.ghost))
            }
            .controlSize(.small)
        }
    }
}

/// A custom response and the in-flight keystrokes belong to the live dialog,
/// even when the user switches between its session and Inbox.
@MainActor
final class ClaudeAnswer: ObservableObject {
    let tool: String
    @Published var text: [Int: String] = [:]
    @Published var responding = false
    init(tool: String) { self.tool = tool }
}

struct ClaudeQuestion: View {
    @ObservedObject var model: SessionTranscript
    @State private var loading = true

    var body: some View {
        if let tool = model.pendingTool, tool.name == "AskUserQuestion", !tool.questions.isEmpty {
            QuestionCard(tabID: model.tabID, questions: tool.questions,
                         answer: TranscriptModels.shared.answer(for: model.tabID, tool: tool.id)).id(tool.id)
        } else {
            QuestionPanel(tabID: model.tabID, agent: .claude, source: "Claude Code", title: "Question") {
                HStack(spacing: 8) {
                    if loading { ProgressView().controlSize(.small) }
                    Text(loading ? "Loading question…" : "Open the terminal to answer this question.")
                        .font(.callout).foregroundStyle(WorkspaceStyle.muted)
                }
            } footer: { EmptyView() }
            .task {
                loading = true
                // Stop as soon as the pending tool replaces this view.
                for delay in [0, 150, 350, 650, 1200, 2000] {
                    do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                    model.refreshClaudeDialog()
                }
                loading = false
            }
        }
    }
}

/// Claude Code's questions, one at a time as its dialog shows them: a choice list with radio
/// marks for one answer or boxes for several, a field for a typed answer, Chat about this, and
/// the review page at the end. The card reads the dialog off the screen and drives it with the
/// arrow keys and Return, so it always shows the question the terminal is on; a click shows at
/// once and the screen confirms it a moment later.
private struct QuestionCard: View {
    @EnvironmentObject var store: Store
    let tabID: UUID
    let questions: [Question]
    @ObservedObject var answer: ClaudeAnswer
    /// The option just clicked on a one-answer question, shown picked until the dialog moves on.
    @State private var picked: [Int: Int] = [:]
    /// Boxes just clicked on a many-answer question, by question then option, with the state
    /// they should show; dropped once the screen shows it.
    @State private var toggled: [Int: [Int: Bool]] = [:]
    @State private var retry = false
    /// The dialog as last read, and the output it was read at: an unchanged screen isn't parsed again.
    @State private var read = DialogRead()

    private final class DialogRead {
        var output: UInt64?
        var questions: [Question] = []
        var dialog: QuestionDialog?
        var known = false
    }

    private var dialogNow: QuestionDialog? {
        let output = store.outputGeneration(tabID)
        if read.known, read.output == output, read.questions == questions { return read.dialog }
        read.dialog = QuestionScreen.parse(store.screenLines(tabID, count: 60), questions: questions)
        read.output = output; read.questions = questions; read.known = true
        return read.dialog
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.3)) { _ in
            let dialog = dialogNow
            QuestionPanel(tabID: tabID, agent: .claude, source: "Claude Code", title: title(dialog),
                          step: page(dialog), count: questions.count) {
                VStack(alignment: .leading, spacing: 9) {
                    if let dialog {
                        switch dialog.page {
                        case .review: review(dialog)
                        case .question(let index) where questions.indices.contains(index): question(index, dialog)
                        default: fallback
                        }
                    } else { fallback }
                }
            } footer: {
                if let dialog {
                    controls(dialog).padding(.horizontal, 14).padding(.bottom, 12)
                }
                if retry {
                    Text("Claude’s dialog changed. Check the terminal before continuing.")
                        .font(.caption).foregroundStyle(WorkspaceStyle.amber).padding(12)
                }
            }
            .allowsHitTesting(!answer.responding)
            .controlSize(.small)
        }
    }

    private func page(_ dialog: QuestionDialog?) -> Int {
        switch dialog?.page {
        case .review: questions.count
        case .question(let index): index
        case nil: 0
        }
    }

    private func title(_ dialog: QuestionDialog?) -> String {
        switch dialog?.page {
        case .review: return "Review answers"
        case .question(let index):
            let mode = questions.indices.contains(index) && questions[index].multi ? "choose any" : "choose one"
            return questions.count > 1 ? "Question \(index + 1) of \(questions.count) · \(mode)" : "Question · \(mode)"
        default: return "Question"
        }
    }

    @ViewBuilder
    private func question(_ index: Int, _ dialog: QuestionDialog) -> some View {
        let question = questions[index]
        Text(question.text).font(.system(size: 15, weight: .semibold))
            .foregroundStyle(WorkspaceStyle.ink).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        VStack(alignment: .leading, spacing: 6) {
            ForEach(question.options.indices, id: \.self) { i in
                optionRow(i, of: question, at: index, dialog)
            }
        }
        if dialog.row(.type) != nil {
            answerField(index: index, dialog: dialog)
        }
    }

    @ViewBuilder
    private func controls(_ dialog: QuestionDialog) -> some View {
        switch dialog.page {
        case .review:
            HStack(spacing: 8) {
                Button("Back") {
                    if current, !answer.responding, dialogNow == dialog { store.sendKeys("\u{1b}[D", to: tabID) }
                }.buttonStyle(PromptButtonStyle()).help("Edit the previous answer")
                if let cancel = dialog.row(.cancel) {
                    Button("Cancel") { choose(cancel, dialog) }.buttonStyle(PromptButtonStyle(.ghost))
                }
                Spacer(minLength: 0)
                if let submit = dialog.row(.submitAnswers) {
                    QuestionAction("Send answers", sending: true) { choose(submit, dialog) }
                }
            }
        case .question(let index):
            if dialog.row(.chat) != nil || dialog.row(.submit) != nil {
                HStack(spacing: 8) {
                    if let chat = dialog.row(.chat) {
                        Button("Chat about this") { choose(chat, dialog) }
                            .buttonStyle(PromptButtonStyle(.ghost))
                            .help("Ask Claude to discuss the question instead")
                    }
                    Spacer(minLength: 0)
                    if let submit = dialog.row(.submit) {
                        let sending = dialog.rows[submit].label == "Submit"
                        let any = dialog.rows.enumerated().contains { _, row in
                            if case .option(let i) = row.kind { return toggled[index]?[i] ?? row.checked ?? false }
                            return row.checked == true
                        }
                        let label = sending ? "Send answer" : (index + 1 == questions.count ? "Review" : "Continue")
                        QuestionAction(label, sending: sending, enabled: any) { choose(submit, dialog) }
                    }
                }
            }
        }
    }

    /// One option: a radio mark or a box, the label, its description, and a tint on the row
    /// the dialog's highlight is on.
    private func optionRow(_ i: Int, of question: Question, at index: Int, _ dialog: QuestionDialog) -> some View {
        let row = dialog.row(.option(i))
        let onScreen = row.flatMap { dialog.rows[$0].checked } ?? false
        let wanted = toggled[index]?[i]
        let checked = question.multi ? (wanted ?? onScreen) : picked[index] == i
        let highlighted = row != nil && row == dialog.cursor
        let description = question.descriptions.indices.contains(i) ? question.descriptions[i] : ""
        return QuestionChoice(title: question.options[i], detail: description, multi: question.multi,
                              selected: checked, highlighted: highlighted) {
            guard let row, choose(row, dialog) else { return }
            if question.multi {
                toggled[index, default: [:]][i] = !(wanted ?? onScreen)
            } else {
                picked[index] = i
            }
        }
        .disabled(row == nil)
        .onChange(of: onScreen) { _, now in
            // The screen caught up with the click: its state is the truth again.
            if wanted == now { toggled[index]?[i] = nil }
        }
    }

    @ViewBuilder
    private func review(_ dialog: QuestionDialog) -> some View {
        ForEach(dialog.review.indices, id: \.self) { i in
            let parts = dialog.review[i].components(separatedBy: " → ")
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(WorkspaceStyle.accent)
                VStack(alignment: .leading, spacing: 4) {
                    Text(parts.first ?? "").font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted)
                    Text(parts.dropFirst().joined(separator: " → ")).font(.system(size: 13, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.ink)
                }.fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(10).background(WorkspaceStyle.well, in: RoundedRectangle(cornerRadius: 9))
            .textSelection(.enabled)
        }
    }

    /// A partially redrawn or unfamiliar dialog is safe to answer in the terminal.
    private var fallback: some View {
        Button("Answer in terminal") {
            store.selectedTabID = tabID
            TerminalPeek.shared.show(tabID, store: store)
        }.buttonStyle(PromptButtonStyle())
    }

    private func answerField(index: Int, dialog: QuestionDialog) -> some View {
        let typed = Binding(get: { answer.text[index] ?? "" }, set: { answer.text[index] = $0 })
        let empty = typed.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(spacing: 9) {
            Image(systemName: "pencil").frame(width: 15).foregroundStyle(WorkspaceStyle.muted)
            TextField("Or write your own answer", text: typed)
                .textFieldStyle(.plain).font(.system(size: 13))
                .onSubmit { type(dialog, index: index) }
            Button { type(dialog, index: index) } label: {
                Image(systemName: "arrow.up").font(.system(size: 10, weight: .bold))
                    .foregroundStyle(empty ? WorkspaceStyle.faint : WorkspaceStyle.onAccent)
                    .frame(width: 22, height: 22)
                    .background(empty ? WorkspaceStyle.hover : WorkspaceStyle.accent, in: Circle())
            }
            .buttonStyle(.plain).disabled(empty)
            .accessibilityLabel("Send this answer")
        }
        .padding(.leading, 11).padding(.trailing, 7)
        .frame(height: 36)
        .background(WorkspaceStyle.well, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(empty ? WorkspaceStyle.stroke : WorkspaceStyle.accent.opacity(0.65)))
    }

    private var current: Bool {
        store.runtime[tabID]?.statusState == .blocked &&
            TranscriptModels.shared.existing(tabID)?.pendingTool?.id == answer.tool
    }

    /// The visible row can change while a click is in flight. Check the cursor,
    /// question and live tool before Return, including when switching through Inbox.
    @discardableResult
    private func choose(_ row: Int, _ dialog: QuestionDialog, text: String? = nil) -> Bool {
        guard !answer.responding, current, dialogNow == dialog, dialog.rows.indices.contains(row) else { return false }
        let keys: String
        if let cursor = dialog.cursor { keys = QuestionScreen.keys(from: cursor, to: row) }
        else if let number = dialog.rows[row].number { keys = "\(number)" }
        else { return false }

        answer.responding = true
        retry = false
        if !keys.isEmpty { store.sendKeys(keys, to: tabID) }
        Task { @MainActor in
            defer { answer.responding = false }
            if !keys.isEmpty {
                guard await waitFor({
                    guard let now = dialogNow else { return false }
                    return now.page == dialog.page && now.cursor == row && now.rows == dialog.rows
                }) else { return }
            }
            guard current else { return }
            store.sendKeys(QuestionScreen.enter, to: tabID)
            if let text {
                guard await waitFor({ QuestionScreen.enteringText(store.screenLines(tabID, count: 4)) }) else { return }
                store.sendKeys(text, to: tabID)
                try? await Task.sleep(for: .milliseconds(140))
                guard current, QuestionScreen.enteringText(store.screenLines(tabID, count: 4)) else { return }
                store.sendKeys(QuestionScreen.enter, to: tabID)
                answer.text[page(dialog)] = nil
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        return true
    }

    private func waitFor(_ ready: () -> Bool) async -> Bool {
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(50))
            guard current else { return false }
            if ready() { return true }
        }
        retry = true
        toggled = [:]
        picked = [:]
        return false
    }

    private func type(_ dialog: QuestionDialog, index: Int) {
        let text = (answer.text[index] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.rangeOfCharacter(from: .controlCharacters) == nil,
              let row = dialog.row(.type) else { return }
        choose(row, dialog, text: text)
    }
}

/// Prompts Claude Code draws on screen without a status record: trusting a new folder, confirming a
/// model or effort switch. Answerable here. While it starts up for a prompt that waits, the last line of the screen.
struct ScreenPromptCard: View {
    @EnvironmentObject var store: Store
    let tabID: UUID
    let starting: Bool

    var body: some View {
        // Often while it starts, when the trust question comes; rarely afterwards.
        TimelineView(.periodic(from: .now, by: starting ? 1 : 3)) { _ in
            let lines = store.screenLines(tabID, count: 14)
            let text = lines.joined(separator: "\n")
            if text.contains(ClaudeScreen.switchModel) || text.contains(ClaudeScreen.changeEffort) {
                Card(color: .secondary, title: text.contains(ClaudeScreen.switchModel) ? ClaudeScreen.switchModel : ClaudeScreen.changeEffort,
                     icon: "arrow.triangle.2.circlepath", subtitle: "The conversation is cached for the current setting; switching re-reads the history.") {
                    HStack(spacing: 6) {
                        Button("Yes, switch") { store.sendKeys("\r", to: tabID) }.buttonStyle(PromptButtonStyle(.primary))
                        Button("No, go back") { store.sendKeys("\u{1b}", to: tabID) }.buttonStyle(PromptButtonStyle(.ghost))
                    }
                }
            } else if text.localizedCaseInsensitiveContains(ClaudeScreen.trustFolder) {
                Card(color: .secondary, title: "Trust this folder?", icon: "folder",
                     subtitle: (store.runtime[tabID]?.cwd ?? store.tab(tabID)?.directory).map { $0.tildeAbbreviated }) {
                    Text("Claude Code will be able to read, edit and run files in it.").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        Button("Trust folder") {
                            // Its menu starts on "No, exit": move down one row, then confirm.
                            store.sendKeys("\u{1b}[B", to: tabID)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { store.sendKeys("\r", to: tabID) }
                        }
                        .buttonStyle(PromptButtonStyle(.primary))
                        Button("Exit") { store.sendKeys("\u{1b}", to: tabID) }.buttonStyle(PromptButtonStyle(.ghost))
                    }
                }
            } else if starting, !lines.isEmpty, !ClaudeScreen.showsPrompt(lines) {
                // Only until its prompt box is up: after that there is nothing left to answer.
                // One quiet line, what the terminal says last: the box already says it is starting.
                if let last = lines.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                    HStack(spacing: 6) {
                        Image(systemName: "hourglass").font(.system(size: 9.5, weight: .medium)).foregroundStyle(.tertiary)
                        Text(last.trimmingCharacters(in: .whitespaces))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 6)
                    .help("Claude Code is starting. Answer in the terminal (⌥⌘P) if it asks something.")
                }
            }
        }
    }
}

/// The sheet the cards share: a tile that says what kind of prompt it is, the question as its
/// title, what it means under it, and then whatever the card needs to show and its buttons.
struct Card<Content: View>: View {
    let color: Color
    let title: String
    var icon = "questionmark.circle"
    var subtitle: String?
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(color)
                .frame(width: subtitle == nil ? 26 : 30, height: subtitle == nil ? 26 : 30)
                .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 7) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.primary)
                    if let subtitle {
                        Text(subtitle).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                    }
                }
                .frame(minHeight: subtitle == nil ? 26 : 30, alignment: .center)
                content()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.055))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.12)))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }
}

/// A dot that breathes, for states that are in progress.
struct PulsingDot: View {
    let color: Color

    var body: some View {
        BreathingDot(color: color, pulsing: true)
            .frame(width: 8, height: 8)
    }
}

// MARK: - Markdown (native, for the plan card)

/// Paragraphs, bullet lists, headings and fenced code blocks, with inline markdown inside them.
struct MarkdownText: View {
    let text: String

    init(_ text: String) { self.text = text }

    private enum Segment { case paragraph(String), bullets([String]), heading(String), code(String) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                switch segment {
                case .heading(let line):
                    Text(inline(line)).font(.system(size: 13, weight: .semibold)).padding(.top, 2)
                case .paragraph(let para):
                    Text(inline(para)).font(.system(size: 12)).lineSpacing(3)
                case .bullets(let items):
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("•").foregroundStyle(.secondary)
                                Text(inline(item)).lineSpacing(3)
                            }
                        }
                    }
                    .font(.system(size: 12))
                    .padding(.leading, 4)
                case .code(let code):
                    ScrollView(.horizontal) {
                        Text(code).font(.system(size: 11, design: .monospaced)).padding(10)
                    }
                    .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
        .textSelection(.enabled)
    }

    private func inline(_ string: String) -> AttributedString {
        (try? AttributedString(markdown: string, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(string)
    }

    private var segments: [Segment] {
        var result: [Segment] = []
        var paragraph: [String] = []
        var bullets: [String] = []
        var code: [String]?
        func flush() {
            if !paragraph.isEmpty { result.append(.paragraph(paragraph.joined(separator: "\n"))); paragraph = [] }
            if !bullets.isEmpty { result.append(.bullets(bullets)); bullets = [] }
        }
        for rawLine in text.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                if let open = code { result.append(.code(open.joined(separator: "\n"))); code = nil } else { flush(); code = [] }
                continue
            }
            if code != nil { code?.append(rawLine); continue }
            if line.isEmpty { flush(); continue }
            if line.hasPrefix("#") {
                flush()
                result.append(.heading(line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)))
            } else if let item = Self.bullet(line) {
                if !paragraph.isEmpty { result.append(.paragraph(paragraph.joined(separator: "\n"))); paragraph = [] }
                bullets.append(item)
            } else if !bullets.isEmpty, rawLine.hasPrefix("  ") {
                bullets[bullets.count - 1] += " " + line
            } else {
                if !bullets.isEmpty { result.append(.bullets(bullets)); bullets = [] }
                paragraph.append(line)
            }
        }
        if let code { result.append(.code(code.joined(separator: "\n"))) }
        flush()
        return result
    }

    private static func bullet(_ line: String) -> String? {
        if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") { return String(line.dropFirst(2)) }
        if let range = line.range(of: #"^\d+[.)] "#, options: .regularExpression) { return String(line[range.upperBound...]) }
        return nil
    }
}
