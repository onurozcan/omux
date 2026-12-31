import SwiftUI

// The native cards the transcript view shows above the compose box when the agent waits:
// a permission with the pending edit, a plan, a question, or a prompt only on the screen.

/// What Claude Code draws on the terminal that omux recognizes, in one place. Taken from
/// Claude Code 2.1.317; a new version that rewords a prompt breaks these, nothing else.
enum ClaudeScreen {
    static let trustFolder = "trust this folder"
    static let switchModel = "Switch model?"
    static let changeEffort = "Change effort level?"
    static let modeHint = "shift+tab"
    /// The footer below the prompt is authoritative. Tips and permission dialogs
    /// often name a different mode in the preceding rows.
    static func permissionMode(_ lines: [String]) -> String? {
        if let mode = reportedPermissionMode(lines) { return mode }
        // A hint can stand in its place, after a long paste for eight seconds.
        let hint = #/\s*(?:paste again to expand|pasting|.* again to exit|! for (?:shell|bash))\b.*/#.ignoresCase()
        if lines.reversed().prefix(while: { !$0.hasPrefix("────") }).contains(where: { $0.wholeMatch(of: hint) != nil }) { return nil }
        // Older versions have no mode marker for manual approval.
        return showsPrompt(lines) ? "default" : nil
    }

    /// Only modes that were positively identified can authorize delegated input.
    static func reportedPermissionMode(_ lines: [String]) -> String? {
        for raw in lines.reversed() {
            // With vim keys "-- INSERT --" goes before it.
            let line = raw.lowercased().trimmingPrefix(#/\s*(?:-- [a-z ]+ --)?\s*/#)
            if line.hasPrefix("────") { break }
            let marker = line.hasPrefix("⏵") || line.hasPrefix("⏸")
            let status = line.drop(while: { "⏵⏸▶︎⏩ ".contains($0) })
            for (phrase, mode) in [("accept edits", "accept edits"), ("auto mode", "auto"), ("plan mode", "plan"),
                                   ("bypass permissions", "bypass"), ("manual mode", "default")] {
                if status.hasPrefix(phrase + " on"), marker || line.contains(modeHint) { return mode }
            }
            if line.hasPrefix("? for shortcuts") { return "default" }
        }
        return nil
    }
    /// Whether the screen shows Claude Code's own prompt box, a `❯` between two rules: it is up
    /// and waiting, with nothing to answer first.
    static func showsPrompt(_ lines: [String]) -> Bool {
        let trimmed = lines.map { $0.trimmingCharacters(in: .whitespaces) }
        return zip(trimmed, trimmed.dropFirst()).contains { rule, line in
            ClaudePromptBox.isEdge(rule) && (line.hasPrefix("❯") || [">", "!"].contains(line) || line.hasPrefix("> ") || line.hasPrefix("! ") || rule.contains("↑"))
        } && dialog(lines) == nil
    }

    /// Whether something is open that Esc closes, and not the prompt box, where it would stop the turn.
    static func takesEscape(_ lines: [String]) -> Bool {
        // The keys are its last paragraph: in a narrow terminal they take two lines.
        let last = lines.map { $0.trimmingCharacters(in: .whitespaces) }.split(whereSeparator: \.isEmpty).last?.joined(separator: " ") ?? ""
        return !showsPrompt(lines) && last.range(of: #"(?i)\besc to (cancel|close|exit|go back)"#, options: .regularExpression) != nil
    }

    /// The dialog that is open, if it is the one that asks this: Esc would close any. Of a long
    /// text only the start is on the screen.
    static func dialog(asking text: String, _ lines: [String]) -> [String]? {
        func bare(_ text: String) -> String { text.filter { !$0.isWhitespace } }
        let top = lines.lastIndex { $0.count > 10 && $0.allSatisfy { $0 == "─" } } ?? 0, head = bare(Store.inputHead(of: text))
        guard takesEscape(lines), head.isEmpty || bare(lines[top...].joined()).contains(head) else { return nil }
        return Array(lines[top...])
    }

    /// Claude Code's own picker for its model or its effort, while it is open.
    struct Picker: Equatable {
        /// The models by name, the default one as "default"; the levels from left to right.
        var choices: [String]
        var selected: Int
    }

    static func modelPicker(_ raw: [String]) -> Picker? {
        let lines = raw.map { $0.replacingOccurrences(of: "\u{a0}", with: " ") }
        guard let title = lines.lastIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "Select model" }), takesForSession(lines[title...]) else { return nil }
        var choices: [String] = [], selected: Int?
        for line in lines[title...] {
            // "❯ 2. Opus ✔      Opus 5.6 · For complex work and everyday tasks"
            guard let row = line.wholeMatch(of: #/\s*(❯?)\s*\d+\.\s+(.+?)\s{2,}(.+)/#) else { continue }
            if !row.1.isEmpty { selected = choices.count }
            choices.append(row.2.hasPrefix("Default") ? "default" : row.3.prefix { $0 != "·" }.trimmingCharacters(in: .whitespaces))
        }
        return selected.map { .init(choices: choices, selected: $0) }
    }

    static func effortPicker(_ lines: [String]) -> Picker? {
        guard let scale = lines.lastIndex(where: { $0.contains("▲") && $0.contains("───") }), scale + 1 < lines.count, takesForSession(lines[scale...]),
              let mark = lines[scale].firstIndex(of: "▲") else { return nil }
        let names = lines[scale + 1], at = lines[scale].distance(from: lines[scale].startIndex, to: mark)
        let levels = names.matches(of: #/\b(low|medium|high|xhigh|max)\b/#).map { level in
            (name: String(level.0), middle: names.distance(from: names.startIndex, to: level.range.lowerBound) + (level.0.count - 1) / 2)
        }
        guard let nearest = levels.indices.min(by: { abs(levels[$0].middle - at) < abs(levels[$1].middle - at) }) else { return nil }
        return .init(choices: levels.map(\.name), selected: nearest)
    }

    /// Its last lines name the key for it, over two lines where it is narrow.
    private static func takesForSession(_ lines: ArraySlice<String>) -> Bool {
        lines.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ").contains("to use this session only")
    }

    /// Something Claude Code asks on its screen, in the place of its prompt box.
    struct Dialog: Equatable {
        struct Key: Equatable { var send: String; var label: String }
        var title: String
        /// What it says under the title, a paragraph each.
        var text: [String] = []
        /// The answers to choose from, and the one the cursor is on.
        var options: [String] = []
        var selected = 0
        /// Without answers to choose from: the keys it takes, in its own words.
        var keys: [Key] = []
        /// It takes more than a choice, typing or ticking for one: that is for the terminal.
        var needsTerminal = false

        /// Its answers as a card has them, the way out first. The one the cursor is on goes ahead,
        /// unless that is the way out: then Claude Code recommends none of the others, and nor does omux.
        var answers: [(index: Int, kind: PromptButtonStyle.Kind)] {
            func leaves(_ index: Int) -> Bool { options[index].wholeMatch(of: #/(?i)(?:no|cancel|exit|quit)\b.*/#) != nil }
            let out = options.indices.filter(leaves), on = options.indices.filter { !leaves($0) }
            if options.indices.contains(selected), leaves(selected) { return (out + on).map { ($0, .secondary) } }
            return out.map { ($0, .ghost) } + on.filter { $0 != selected }.map { ($0, .secondary) } + on.filter { $0 == selected }.map { ($0, .primary) }
        }
    }

    /// A paragraph of a dialog. "Learn more: https://…" about Claude Code's own pages is a link of
    /// two words; any other address stays as it is written.
    static func written(_ text: String) -> AttributedString {
        guard let more = text.firstMatch(of: #/Learn more: (https://(?:[a-z]+\.)*claude\.com/\S+)$/#), let page = URL(string: String(more.1)) else { return AttributedString(text) }
        var link = AttributedString("Learn more")
        link.link = page
        link.foregroundColor = WorkspaceStyle.accent
        return AttributedString(text[..<more.range.lowerBound]) + link
    }

    /// The question that is open now, read from the last lines of the screen: a title, what it
    /// means, answers with the cursor on one, and a last line that names the keys.
    static func dialog(_ raw: [String]) -> Dialog? {
        var lines = raw.map { $0.replacingOccurrences(of: "\u{a0}", with: " ") }
        func bare(_ line: String) -> String { line.trimmingCharacters(in: .whitespaces) }
        func isRule(_ line: String) -> Bool { let line = bare(line); return line.count > 3 && line.allSatisfy { "─▔━╌".contains($0) } }
        while let last = lines.last, bare(last).isEmpty { lines.removeLast() }
        var ruled = false
        if let rule = lines.lastIndex(where: { let line = bare($0); return line.count > 10 && line.allSatisfy { "─▔".contains($0) } }) {
            // The lower edge of the prompt box: nothing is asked.
            if ClaudePromptBox.edges(lines)?.bottom == rule { return nil }
            if let above = lines[..<rule].lastIndex(where: isRule), bare(lines[above + 1]).hasPrefix("❯") || bare(lines[above + 1]).hasPrefix(">") { return nil }
            // Its upper edge, with what is being written below it.
            if rule + 1 < lines.count, bare(lines[rule + 1]).hasPrefix("❯"), option(lines[rule + 1]) == nil { return nil }
            lines.removeSubrange(...rule)
            ruled = true
        }
        guard !lines.isEmpty else { return nil }
        // The keys: the last paragraph, when it names any.
        let start = lines.lastIndex { bare($0).isEmpty }.map { $0 + 1 } ?? 0
        let hint = lines[start...].map(bare).joined(separator: " ")
        let named = hint.range(of: #"(?i)\b(esc|enter|return) to \w"#, options: .regularExpression) != nil
        let cursor = lines.lastIndex { bare($0).hasPrefix("❯ ") }
        guard named || cursor.flatMap({ option(lines[$0]) }) != nil else { return nil }
        if named { lines.removeSubrange(start...) }

        var dialog = Dialog(title: "")
        var above = lines[...]
        if let cursor, cursor < lines.count {
            // Answers stand in one column, the cursor's too; numbers and the tick of the current
            // one aren't part of what they say.
            func column(_ line: String) -> Int {
                let mark = line.prefix { $0 == " " }.count
                let rest = line.dropFirst(mark)
                guard rest.hasPrefix("❯") else { return mark }
                return mark + 1 + rest.dropFirst().prefix { $0 == " " }.count
            }
            let ticked = lines[cursor].contains("❯ ✔ ")
            let own = column(lines[cursor])
            func isAnswer(_ index: Int) -> Bool {
                lines.indices.contains(index) && !bare(lines[index]).isEmpty && (column(lines[index]) == own || ticked && column(lines[index]) == own + 2)
            }
            var first = cursor, last = cursor
            while isAnswer(first - 1) { first -= 1 }
            while isAnswer(last + 1) { last += 1 }
            var answers = lines[first...last].map { line -> String in
                var text = bare(line)
                if text.hasPrefix("❯") { text = bare(String(text.dropFirst())) }
                if text.hasPrefix("✔") { text = bare(String(text.dropFirst())) }
                return text
            }
            var selected = cursor - first
            // Numbered ones begin at 1: a question right above them is in the same column.
            let numbers = answers.map { option($0)?.number }
            if let one = numbers.lastIndex(of: 1), one <= selected {
                let count = zip(numbers[one...], 1...).prefix { $0 == $1 }.count
                guard selected - one < count else { return nil }
                answers = answers[one..<(one + count)].compactMap { option($0)?.text }
                first += one; selected -= one
            }
            guard answers.count >= 2 else { return nil }
            dialog.options = answers; dialog.selected = selected
            above = lines[..<first]
        } else {
            let known = ["enter": "\r", "return": "\r", "esc": "\u{1b}", "shift+tab": "\u{1b}[Z", "tab": "\t"]
            for part in hint.components(separatedBy: " · ") {
                guard let to = part.range(of: " to "), let send = known[part[..<to.lowerBound].lowercased()] else { continue }
                let label = String(part[to.upperBound...])
                dialog.keys.append(.init(send: send, label: label.prefix(1).uppercased() + label.dropFirst()))
            }
        }
        // A list to go through whose answers can't be told apart.
        dialog.needsTerminal = dialog.options.isEmpty && hint.range(of: #"(?i) to (navigate|choose|switch)"#, options: .regularExpression) != nil
            || hint.range(of: #"(?i)(space|type|tab|←/→|\bctrl\+[a-z]) to (select|toggle|search|filter|add|edit|amend|switch|cycle|change)"#, options: .regularExpression) != nil
        var paragraphs = above.split { bare($0).isEmpty || isRule($0) }.map { $0.map(bare) }
        // On a screen of its own, only what stands right above the answers is about them.
        if !ruled, let last = paragraphs.last { paragraphs = [last] }
        guard let head = paragraphs.first else { return dialog.options.isEmpty ? nil : dialog }
        // A title is a line; what follows it at once is about it.
        dialog.title = head[0]
        paragraphs[0].removeFirst()
        dialog.text = paragraphs.filter { !$0.isEmpty }.map { $0.joined(separator: " ") }
        return dialog
    }

    /// The same on Codex's screen. It marks an answer with "›", and its input box too: only a
    /// numbered choice is a question.
    static func codexDialog(_ lines: [String]) -> Dialog? {
        func isMarked(_ line: String) -> Bool { line.drop { $0 == " " || $0 == "\u{a0}" }.hasPrefix("›") }
        guard let marked = lines.last(where: isMarked), Store.showsChoice([marked]),
              var dialog = dialog(lines.map { isMarked($0) ? $0.replacing("›", with: "❯", maxReplacements: 1) : $0 }) else { return nil }
        // "Do you trust this folder? Working with …": what follows the question is about it.
        if let end = dialog.title.range(of: "? ") {
            dialog.text = [([String(dialog.title[end.upperBound...])] + dialog.text).joined(separator: " ")]
            dialog.title = dialog.title[..<end.lowerBound] + "?"
        }
        return dialog
    }

    /// "❯ 1. Yes" or "2. No".
    private static func option(_ line: String) -> (number: Int, text: String)? {
        var line = line.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("❯") { line = line.dropFirst().trimmingCharacters(in: .whitespaces) }
        guard let dot = line.range(of: #"^\d+\. "#, options: .regularExpression), let number = Int(line[dot].dropLast(2)) else { return nil }
        return (number, String(line[dot.upperBound...]))
    }
    /// How much of the screen a dialog may take.
    static let dialogLines = 44
    /// A reply line in the TUI starts with one of these markers; the second since 2.1.358.
    static let replies = ["● ", "⏺ "]
    /// Lines that end a reply: tool results, the prompt box, spinners.
    static let replyEnds = ["⎿", "╭", "╰", "│", "─", "> ", "❯", "✻", "✶", "✽", "✢", "✳", "∷", "·", "⏵", "⏺"]

    /// The reply being written, as the screen shows it. Claude Code marks the tools it runs the
    /// same way, in words that change by the second: "⏺ Running 2 shell commands… · 3s". Those
    /// aren't part of what it says.
    static func reply(_ lines: [String]) -> String? {
        var lines = lines.map { $0.replacingOccurrences(of: "\u{a0}", with: " ").trimmingCharacters(in: .whitespaces) }
        // The prompt box and what is below it.
        let rules = lines.indices.filter { lines[$0].hasPrefix("────") }
        if let box = rules.dropLast().last { lines.removeSubrange(box...) }
        for start in lines.indices.reversed() {
            // What is above the request belongs to the turn before.
            if lines[start].hasPrefix("❯ ") { return nil }
            guard replies.contains(where: lines[start].hasPrefix) else { continue }
            var text = [String(lines[start].dropFirst(2))]
            var next = start + 1
            while next < lines.count, !replyEnds.contains(where: lines[next].hasPrefix), !isTally(lines[next]) { text.append(lines[next]); next += 1 }
            // A tool's input or output hangs right below its line.
            let hangs = next < lines.count && lines[next].hasPrefix("⎿") && !lines[next - 1].isEmpty
            let reply = text.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if hangs || isTool(reply) { continue }
            // Shortened once it was finished: the whole of it is in the transcript.
            return reply.isEmpty || reply.hasSuffix(" · summary") ? nil : reply
        }
        return nil
    }

    /// What the spinner says while the API fails and Claude Code tries again, up to ten times with
    /// longer and longer waits. Nothing else tells of it: "✻ API error · retrying in 18s · attempt 6/10".
    static func retry(_ lines: [String]) -> String? {
        lines.last { $0.range(of: #"^\s*[✻✶✽✢✳∷·*] .+ · attempt \d+/\d+\s*$"#, options: .regularExpression) != nil }
            .map { String($0.trimmingCharacters(in: .whitespaces).dropFirst(2)) }
    }

    /// What Claude Code leaves of the tools it ran: "Read 1 file, ran 3 shell commands".
    private static func isTally(_ line: String) -> Bool {
        let done = #"(ran|read|listed|searched for|edited|wrote|created|fetched|called|used) \d+ [a-z ]+"#
        return line.range(of: "(?i)^\(done)(, \(done))*( \\(ctrl.*)?$", options: .regularExpression) != nil
    }

    /// "Bash(npm test)", "Reading 1 file, running 2 shell commands… · 3s", "Background command "x" completed".
    private static func isTool(_ text: String) -> Bool {
        let line = text.prefix(400).replacingOccurrences(of: "\n", with: " ")
        return [#"^[A-Z][A-Za-z]+\("#, #"^[A-Z][a-z]+ing .*…( · [^…]*)?$"#, #"^[A-Z][a-z]+( [a-z]+)? ".+" (completed|failed|was stopped)\b"#]
            .contains { line.range(of: $0, options: .regularExpression) != nil }
    }
}

/// A few lines of what an edit removes and adds.
struct DiffPreview: View {
    struct Line: Equatable {
        enum Kind { case same, removed, added, gap }
        let kind: Kind
        var text = ""
    }

    private static let most = 300
    private let lines: [Line]
    /// Nothing is written: not to be taken for a change that isn't worth showing.
    private let empty: Bool
    @State private var whole = false
    @State private var room: CGFloat = 0

    init(old: String?, new: String?) {
        lines = Self.lines(old: old, new: new)
        empty = [old, new].allSatisfy { $0?.isEmpty != false }
    }

    /// The lines an edit takes out and puts in, with two of what stays on either side: an edit
    /// names whole passages, of which it often changes one line.
    nonisolated static func lines(old: String?, new: String?, around: Int = 2) -> [Line] {
        func split(_ text: String?) -> [Substring] {
            guard let text, !text.isEmpty else { return [] }
            // In a file from Windows the two characters that end a line are one to Swift.
            let lines = text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
            // A line break at the end closes the last line, it doesn't start another.
            return lines.last?.isEmpty == true ? lines.dropLast() : lines
        }
        let before = split(old), after = split(new)
        let head = zip(before, after).prefix { $0 == $1 }.count
        let tail = zip(before.dropFirst(head).reversed(), after.dropFirst(head).reversed()).prefix { $0 == $1 }.count
        let out = Array(before[head..<(before.count - tail)]), put = Array(after[head..<(after.count - tail)])
        var changed: [Line] = []
        // Two long passages with little in common take too long to compare line by line.
        if out.count * put.count <= 160_000 {
            var removed = Set<Int>(), added = Set<Int>()
            for change in put.difference(from: out) {
                switch change {
                case .remove(let at, _, _): removed.insert(at)
                case .insert(let at, _, _): added.insert(at)
                }
            }
            var i = 0, j = 0
            while i < out.count || j < put.count {
                if i < out.count, removed.contains(i) { changed.append(.init(kind: .removed, text: String(out[i]))); i += 1 }
                else if j < put.count, added.contains(j) { changed.append(.init(kind: .added, text: String(put[j]))); j += 1 }
                else { changed.append(.init(kind: .same, text: String(put[j]))); i += 1; j += 1 }
            }
        } else {
            changed = out.map { .init(kind: .removed, text: String($0)) } + put.map { .init(kind: .added, text: String($0)) }
        }
        func same(_ lines: ArraySlice<Substring>) -> [Line] { lines.map { .init(kind: .same, text: String($0)) } }
        let all = same(before[..<head]) + changed + same(before[(before.count - tail)...])
        // Only what stands near a change says something about it.
        var near = [Bool](repeating: false, count: all.count)
        for (index, line) in all.enumerated() where line.kind != .same {
            for at in max(0, index - around)...min(all.count - 1, index + around) { near[at] = true }
        }
        var shown: [Line] = []
        for (index, line) in all.enumerated() {
            if near[index] { shown.append(line) } else if shown.last?.kind != .gap { shown.append(.init(kind: .gap)) }
        }
        return shown.contains { $0.kind != .gap } ? shown : []
    }

    var body: some View {
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                if lines.isEmpty { Text(empty ? "The new text is empty." : "Only the line break at the end changes.").foregroundStyle(WorkspaceStyle.muted) }
                ForEach(Array(lines.prefix(whole ? lines.count : Self.most).enumerated()), id: \.offset) { _, line in row(line) }
                if lines.count > Self.most, !whole {
                    Button("Show \(lines.count - Self.most) more lines") { whole = true }
                        .buttonStyle(.plain).foregroundStyle(WorkspaceStyle.accent).padding(.horizontal, 8).padding(.vertical, 3)
                }
            }
            .font(.system(size: 11, design: .monospaced))
            // As wide as the card at least, so a line's colour doesn't end with its text.
            .frame(minWidth: room, alignment: .leading)
            .padding(.vertical, 6)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { room = $0 }
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func row(_ line: Line) -> some View {
        let tint: Color = switch line.kind {
        case .removed: Palette.error
        case .added: Palette.done
        case .same, .gap: WorkspaceStyle.muted
        }
        let mark = switch line.kind {
        case .removed: "−"
        case .added: "+"
        case .same: " "
        case .gap: "⋯"
        }
        return Text(mark + " " + line.text)
            .foregroundStyle(tint)
            .padding(.horizontal, 8).padding(.vertical, 1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.opacity([.removed, .added].contains(line.kind) ? 0.1 : 0))
            .accessibilityLabel(line.kind == .removed ? "Removed: " + line.text : line.kind == .added ? "Added: " + line.text : line.text)
    }
}

struct PlanCard: View {
    @EnvironmentObject var store: Store
    let tabID: UUID
    let plan: String
    /// The request Claude Code itself made; without one the terminal's menu is answered.
    var request: ClaudeRequest?
    /// It was answered, and Claude Code hasn't gone on yet.
    var sending = false
    @ObservedObject var note: PlanNote
    /// What the menu on the terminal offers. nil until it was looked for: the buttons wait for it,
    /// so that none comes in under the pointer.
    @State private var menu: [PlanMenu.Choice]?
    /// The menu on the terminal has no row for the button that was pressed.
    @State private var unknown = false
    @Environment(\.briefCards) private var brief

    var body: some View {
        Card(color: Palette.agent, title: "Plan ready", icon: "list.bullet.clipboard", wide: true) {
            PermissionSection(limit: brief ? 130 : 220) { MarkdownText(plan).frame(maxWidth: .infinity, alignment: .leading).padding(8) }
            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            if request != nil {
                CardField(prompt: "What should change? (optional)", text: $note.text) { if !trimmed.isEmpty { keepPlanning() } }
            }
            if unknown || request == nil && menu?.isEmpty == true {
                Text("Claude Code's menu has changed. Answer it in the terminal (⌥⌘P).").font(.caption).foregroundStyle(WorkspaceStyle.amber)
            }
        } actions: {
            Group {
                // With a change written down there is one thing to do with it.
                if trimmed.isEmpty {
                    let choices = PlanMenu.Choice.allCases.filter { menu?.contains($0) == true || request != nil && $0.always }
                    ForEach(choices, id: \.self) { choice in
                        Button(sending && choice == choices.last ? "Sending…" : choice.title) { choice == .keepPlanning ? keepPlanning() : approve(choice) }
                            .buttonStyle(PromptButtonStyle(choice == .keepPlanning ? .ghost : choice == choices.last ? .primary : .secondary, .card))
                    }
                } else {
                    Button(sending ? "Sending…" : "Send changes", action: keepPlanning).buttonStyle(PromptButtonStyle(.primary, .card))
                }
            }.opacity(menu == nil ? 0 : 1).disabled(menu == nil)
        }
        .disabled(sending)
        .onAppear { look() }
        .task {
            for _ in 0..<10 where menu == nil {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                look()
            }
            if menu == nil { menu = [] }
            // Without a request the menu is all there is to answer, however late it is drawn.
            while request == nil, menu?.isEmpty == true {
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                look()
            }
        }
    }

    private func look() {
        let found = PlanMenu.choices(in: store.screenLines(tabID, count: 24))
        if !found.isEmpty { menu = found }
    }

    private var trimmed: String { note.text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func approve(_ choice: PlanMenu.Choice) {
        if let request {
            ClaudeHooks.shared.existing(tabID)?.answer(request.id, .allow(permissions: choice.permissions, answers: nil))
        } else { press(choice) }
    }

    private func keepPlanning() {
        if let request {
            ClaudeHooks.shared.existing(tabID)?.answer(request.id, (trimmed.isEmpty ? Refusal.plan : .saying(trimmed)).decision)
        } else { press(.keepPlanning) }
    }

    private func press(_ choice: PlanMenu.Choice) {
        guard let keys = PlanMenu.keys(for: choice, in: store.screenLines(tabID, count: 24)) else { unknown = true; return }
        unknown = false
        store.sendKeys(keys, to: tabID)
    }
}

/// A line or a few to write on a card, sent with Return.
struct CardField: View {
    let prompt: String
    @Binding var text: String
    let submit: () -> Void

    var body: some View {
        TextField(prompt, text: $text, prompt: Text(prompt).foregroundStyle(WorkspaceStyle.faint), axis: .vertical)
            .textFieldStyle(.plain).font(.system(size: 12)).lineLimit(1...4)
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            .onSubmit(submit)
    }
}

/// The menu under a plan on Claude Code's screen. Its rows are found by what they say: their
/// order and number change with the version and with whether auto mode is available.
enum PlanMenu {
    /// In the card's order: the way back first, and last what the menu itself has on top.
    enum Choice: CaseIterable {
        case keepPlanning, askForEdits, acceptEdits, skipPermissions, autoMode

        var title: String {
            switch self {
            case .keepPlanning: "Keep planning"
            case .askForEdits: "Approve, ask for each edit"
            case .acceptEdits: "Approve, allow all edits"
            case .skipPermissions: "Approve, skip permission prompts"
            case .autoMode: "Approve, use auto mode"
            }
        }

        /// Claude Code takes these from omux in every session, the others only where its menu has them.
        var always: Bool { self != .skipPermissions && self != .autoMode }

        /// The mode to go on in. It is always said: otherwise Claude Code goes back to the one from
        /// before the plan, which can be one that doesn't ask.
        var permissions: Data? {
            let mode: String
            switch self {
            case .keepPlanning: return nil
            case .askForEdits: mode = "default"
            case .acceptEdits: mode = "acceptEdits"
            case .skipPermissions: mode = "bypassPermissions"
            case .autoMode: mode = "auto"
            }
            return Data(#"[{"type":"setMode","mode":"\#(mode)","destination":"session"}]"#.utf8)
        }
    }

    static func choices(in lines: [String]) -> [Choice] { Choice.allCases.filter { keys(for: $0, in: lines) != nil } }

    static func keys(for choice: Choice, in lines: [String]) -> String? {
        if choice == .keepPlanning { return rows(lines).isEmpty ? nil : "\u{1b}" }
        return rows(lines).first { row in
            // An extra row does the same and forgets the conversation, which no button says.
            if row.text.contains("clear context") { return false }
            switch choice {
            case .acceptEdits: return row.text.contains("auto-accept edits") || row.text.contains("accept edits")
            case .askForEdits: return row.text.contains("manually approve")
            case .skipPermissions: return row.text.contains("bypass permissions")
            case .autoMode: return row.text.contains("use auto mode")
            case .keepPlanning: return false
            }
        }?.number
    }

    private static func rows(_ lines: [String]) -> [(number: String, text: String)] {
        guard let question = lines.lastIndex(where: { $0.contains("Would you like to proceed?") }) else { return [] }
        return lines[(question + 1)...].compactMap { line in
            line.wholeMatch(of: #/[\s│]*(?:❯)?\s*([1-9])\.\s+(.+?)[\s│]*/#).map { (String($0.1), $0.2.lowercased()) }
        }
    }
}

/// A custom response and the in-flight keystrokes belong to the live dialog,
/// even when the user goes to another session and back.
@MainActor
final class ClaudeAnswer: ObservableObject {
    let tool: String
    @Published var text: [Int: String] = [:]
    @Published var responding = false
    init(tool: String) { self.tool = tool }
}

struct ClaudeQuestion: View {
    @EnvironmentObject private var store: Store
    @ObservedObject var model: SessionTranscript
    @ObservedObject private var link: ClaudeLink
    @State private var loading = true

    init(model: SessionTranscript) {
        self.model = model
        link = ClaudeHooks.shared.link(model.tabID)
    }

    var body: some View {
        if let input = link.questions {
            AgentQuestionCard(input: input, tabID: model.tabID, agent: .claude, source: "Claude Code") { _ in
                guard let answers = input.result else { return }
                link.answer(input.request, .allow(permissions: nil, answers: answers))
            } discuss: {
                link.answer(input.request, Refusal.question.decision)
            }.id(input.request)
        } else if let form = link.form, form.form != nil {
            AgentQuestionCard(input: form, tabID: model.tabID, agent: .claude, source: form.server) { declining in
                store.answerForm(form, accept: !declining, in: model.tabID)
            }.id(ObjectIdentifier(form))
        } else { onScreen }
    }

    @ViewBuilder private var onScreen: some View {
        if let tool = model.pendingTool, tool.name == "AskUserQuestion", !tool.questions.isEmpty {
            QuestionCard(tabID: model.tabID, questions: tool.questions,
                         answer: TranscriptModels.shared.answer(for: model.tabID, tool: tool.id)).id(tool.id)
        } else if let server = store.runtime[model.tabID]?.statusDetail?.wholeMatch(of: #/MCP input: (.+)/#)?.1 {
            // A session from before omux knew these, or a form with something it can't show.
            Card(color: WorkspaceStyle.muted, title: "\(server) asks for your input") {
                Text("This one is answered in the terminal.").font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted)
            } actions: { showTerminal }
        } else {
            Card(color: WorkspaceStyle.muted, title: "Claude Code asks a question") {
                HStack(spacing: 7) {
                    if loading { ProgressView().controlSize(.small) }
                    Text(loading ? "Loading it…" : "Open the terminal to answer it.").font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted)
                }
            } actions: { if !loading { showTerminal } }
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

    private var showTerminal: some View {
        Button("Show terminal") { store.showTerminal(of: model.tabID) }.buttonStyle(PromptButtonStyle(.primary, .card))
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
            QuestionPanel(heading: dialog?.page == .review ? "Your answers" : nil, step: page(dialog)) {
                VStack(alignment: .leading, spacing: 5) {
                    if let dialog {
                        switch dialog.page {
                        case .review: review(dialog)
                        case .question(let index) where questions.indices.contains(index): question(index, dialog)
                        default: fallback
                        }
                    } else { fallback }
                }
            } footer: {
                if retry {
                    Text("Claude’s dialog changed. Check the terminal before continuing.")
                        .font(.caption).foregroundStyle(WorkspaceStyle.amber).padding(.horizontal, 12).padding(.bottom, 6)
                }
                if let dialog { controls(dialog) }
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

    @ViewBuilder
    private func question(_ index: Int, _ dialog: QuestionDialog) -> some View {
        let question = questions[index]
        let rows = question.options.indices.map { dialog.row(.option($0)) }
        let onScreen = rows.map { row in row.flatMap { dialog.rows[$0].checked } ?? false }
        QuestionTitle(text: question.text)
        if question.multi { Text("Choose all that apply").font(.system(size: 11)).foregroundStyle(WorkspaceStyle.muted) }
        // A radio mark or a box each, and a tint on the row the dialog's highlight is on.
        QuestionChoices(choices: question.options.indices.map { i in
            .init(title: question.options[i], detail: question.descriptions.indices.contains(i) ? question.descriptions[i] : "",
                  selected: question.multi ? toggled[index]?[i] ?? onScreen[i] : picked[index] == i,
                  highlighted: rows[i] != nil && rows[i] == dialog.cursor, enabled: rows[i] != nil)
        }, multi: question.multi) { i in
            let next = !(toggled[index]?[i] ?? onScreen[i])
            guard let row = rows[i], choose(row, dialog) else { return }
            if question.multi { toggled[index, default: [:]][i] = next } else { picked[index] = i }
        }
        .onChange(of: onScreen) { _, now in
            // The screen caught up with a click: its state is the truth again.
            for i in now.indices where toggled[index]?[i] == now[i] { toggled[index]?[i] = nil }
        }
        if dialog.row(.type) != nil {
            answerField(index: index, dialog: dialog)
        }
    }

    @ViewBuilder
    private func controls(_ dialog: QuestionDialog) -> some View {
        switch dialog.page {
        case .review:
            QuestionFoot(tabID: tabID, agent: .claude) {
                Button("Back") {
                    if current, !answer.responding, dialogNow == dialog { store.sendKeys("\u{1b}[D", to: tabID) }
                }.buttonStyle(PromptButtonStyle(.secondary, .card)).help("Edit the previous answer")
                if let cancel = dialog.row(.cancel) {
                    Button("Cancel") { choose(cancel, dialog) }.buttonStyle(PromptButtonStyle(.ghost, .card))
                }
            } ahead: {
                if let submit = dialog.row(.submitAnswers) {
                    QuestionAction("Send answers", sending: true) { choose(submit, dialog) }
                }
            }
        // A click on an answer sends it: there is nothing to put below.
        case .question where questions.count == 1 && dialog.row(.chat) == nil && dialog.row(.submit) == nil: EmptyView()
        case .question(let index):
            QuestionFoot(tabID: tabID, agent: .claude, place: questions.count > 1 ? "\(index + 1) of \(questions.count)" : nil) {
                if let chat = dialog.row(.chat) {
                    Button("Chat about this") { choose(chat, dialog) }
                        .buttonStyle(PromptButtonStyle(.ghost, .card))
                        .help("Ask Claude to discuss the question instead")
                }
            } ahead: {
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

    @ViewBuilder
    private func review(_ dialog: QuestionDialog) -> some View {
        ForEach(dialog.review.indices, id: \.self) { i in
            let parts = dialog.review[i].components(separatedBy: " → ")
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(WorkspaceStyle.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(parts.first ?? "").font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted)
                    Text(parts.dropFirst().joined(separator: " → ")).font(.system(size: 13, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.ink)
                }.fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9).padding(.vertical, 5).background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .textSelection(.enabled)
        }
    }

    /// A partially redrawn or unfamiliar dialog is safe to answer in the terminal.
    private var fallback: some View {
        Button("Answer in terminal") { store.showTerminal(of: tabID) }.buttonStyle(PromptButtonStyle(.secondary, .card))
    }

    private func answerField(index: Int, dialog: QuestionDialog) -> some View {
        let typed = Binding(get: { answer.text[index] ?? "" }, set: { answer.text[index] = $0 })
        let empty = typed.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return QuestionField(active: !empty) {
            TextField("Or write your own answer", text: typed, prompt: Text("Or write your own answer").foregroundStyle(WorkspaceStyle.faint))
                .onSubmit { type(dialog, index: index) }
            if !empty {
                Button { type(dialog, index: index) } label: {
                    Image(systemName: "arrow.up").font(.system(size: 9, weight: .bold)).foregroundStyle(WorkspaceStyle.onAccent)
                        .frame(width: 18, height: 18).background(WorkspaceStyle.accent, in: Circle())
                }
                .buttonStyle(.plain).accessibilityLabel("Send this answer")
            }
        }
    }

    private var current: Bool {
        store.runtime[tabID]?.statusState == .blocked &&
            TranscriptModels.shared.existing(tabID)?.pendingTool?.id == answer.tool
    }

    /// The visible row can change while a click is in flight. Check the cursor,
    /// question and live tool before Return, including after switching sessions.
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
    @ObservedObject private var switching = AgentSwitch.shared
    let tabID: UUID
    let starting: Bool
    var blocked = false

    private enum Shown: Equatable { case nothing, dialog(ClaudeScreen.Dialog), says(String), unreadable }
    @State private var shown = Shown.nothing
    /// Answered here: it stays on the screen for a moment more.
    @State private var answered: ClaudeScreen.Dialog?
    @State private var answering = false

    private func look() {
        // Chosen in the menu already: omux answers that one.
        guard !switching.confirming.contains(tabID) else { show(.nothing); return }
        let lines = store.screenLines(tabID, count: ClaudeScreen.dialogLines)
        if let dialog = store.screenDialog(tabID) {
            // The cursor moves while it is being answered; it is still the same question.
            if let answered, answered.title == dialog.title, answered.options == dialog.options { show(.nothing); return }
            show(.dialog(dialog))
            return
        }
        answered = nil
        if blocked { show(.unreadable) }
        // Only until its prompt box is up: after that there is nothing left to answer. One quiet
        // line, what the terminal says last: the box already says it is starting.
        else if starting, !ClaudeScreen.showsPrompt(lines), let last = lines.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            show(.says(last.trimmingCharacters(in: .whitespaces)))
        } else { show(.nothing) }
    }

    private func show(_ next: Shown) { if shown != next { shown = next } }

    private func answer(_ dialog: ClaudeScreen.Dialog, _ option: Int) {
        answering = true
        Task {
            if await store.answerDialog(dialog, option: option, in: tabID) {
                put(away: dialog)
                // "Review hooks": what comes next is a page of the terminal's own.
                if dialog.options[option].hasPrefix("Review") { store.showTerminal(of: tabID) }
            }
            answering = false
            look()
        }
    }

    private func press(_ key: ClaudeScreen.Dialog.Key, _ dialog: ClaudeScreen.Dialog) {
        guard store.screenDialog(tabID)?.title == dialog.title else { look(); return }
        store.sendKeys(key.send, to: tabID)
        put(away: dialog)
        look()
    }

    private func put(away dialog: ClaudeScreen.Dialog) {
        answered = dialog
        // Still there after that: the key didn't reach it.
        Task { try? await Task.sleep(for: .seconds(2)); if answered == dialog { answered = nil } }
    }

    private var terminalButton: some View {
        Button("Show terminal") { store.showTerminal(of: tabID) }.buttonStyle(PromptButtonStyle(.secondary, .card))
    }

    @ViewBuilder private func card(_ dialog: ClaudeScreen.Dialog) -> some View {
        let trust = dialog.title.localizedCaseInsensitiveContains(ClaudeScreen.trustFolder) || dialog.title.localizedCaseInsensitiveContains("do you trust")
        let change = dialog.title.contains(ClaudeScreen.switchModel) || dialog.title.contains(ClaudeScreen.changeEffort)
        let folder = trust ? dialog.text.first.flatMap { $0.hasPrefix("/") ? ($0 as NSString).abbreviatingWithTildeInPath : nil } : nil
        let text = folder == nil ? dialog.text : Array(dialog.text.dropFirst())
        Card(color: WorkspaceStyle.muted, title: dialog.title.isEmpty ? "\(store.runtime[tabID]?.provider?.label ?? "The agent") asks" : dialog.title,
             icon: trust ? "folder" : change ? "arrow.triangle.2.circlepath" : "questionmark.circle", about: folder) {
            ForEach(Array(text.enumerated()), id: \.offset) { _, paragraph in
                Text(ClaudeScreen.written(paragraph)).font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted).textSelection(.enabled)
                    .lineLimit(8).fixedSize(horizontal: false, vertical: true)
            }
        } actions: { answers(dialog).disabled(answering) }
    }

    @ViewBuilder private func answers(_ dialog: ClaudeScreen.Dialog) -> some View {
        if dialog.needsTerminal {
            if let back = dialog.keys.first(where: { $0.send == "\u{1b}" }) {
                Button(back.label) { press(back, dialog) }.buttonStyle(PromptButtonStyle(.ghost, .card))
            }
            terminalButton
        } else if dialog.options.isEmpty {
            // Claude Code names the way ahead first; on a card it comes last.
            ForEach(Array(dialog.keys.enumerated().reversed()), id: \.offset) { index, key in
                Button(key.label) { press(key, dialog) }.buttonStyle(PromptButtonStyle(index == 0 ? .primary : .ghost, .card))
            }
            if dialog.keys.isEmpty { terminalButton }
        } else {
            ForEach(dialog.answers, id: \.index) { choice in
                Button(dialog.options[choice.index]) { answer(dialog, choice.index) }.buttonStyle(PromptButtonStyle(choice.kind, .card))
            }
        }
    }

    var body: some View {
        Group {
            switch shown {
            case .nothing: Color.clear.frame(height: 0)
            case .dialog(let dialog): card(dialog)
            case .unreadable:
                Card(color: WorkspaceStyle.muted, title: "Claude Code needs an answer", icon: "terminal") {
                    Text("It asks something in its terminal that omux can’t show here.").font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted)
                } actions: { terminalButton }
            case .says(let line):
                HStack(spacing: 6) {
                    Image(systemName: "hourglass").font(.system(size: 10, weight: .medium)).foregroundStyle(.tertiary)
                    Text(line)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 6)
                .help("Claude Code is starting.")
            }
        }
        .task(id: [starting, blocked]) {
            // The status can be ahead of the screen: what can't be read gets a moment to be drawn.
            var output: UInt64?, first = Date()
            while !Task.isCancelled {
                let now = store.outputGeneration(tabID)
                if blocked, shown == .nothing, answered == nil, Date().timeIntervalSince(first) < 0.8,
                   store.screenDialog(tabID) == nil {
                    try? await Task.sleep(for: .milliseconds(100))
                    continue
                }
                if now != output || shown != .nothing || answered != nil { look(); output = now }
                try? await Task.sleep(for: .milliseconds(starting || blocked ? 200 : 500))
                if !blocked { first = .distantPast }
            }
        }
    }
}

/// The sheet the cards share: a sign of what kind of prompt it is, the question as its title and
/// what it means under it. The buttons stand beside that where all of it fits, otherwise below.
struct Card<Words: View, Actions: View>: View {
    let color: Color
    let title: String
    var icon = "questionmark.circle"
    /// What it is about, on the title's line: a folder.
    var about: String?
    /// Something long under the title, such as a plan, has the whole width.
    var wide = false
    @ViewBuilder let words: () -> Words
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        Group { if wide { stack } else { ViewThatFits(in: .horizontal) { row; stack } } }
            .padding(.leading, 12).padding(.trailing, 8).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
            .promptCard()
    }

    private var row: some View {
        HStack(spacing: 16) {
            // A long path doesn't push the buttons onto a line of their own.
            said(aboutWidth: 260).fixedSize()
            Spacer(minLength: 0)
            ChoiceRows { actions() }.fixedSize()
        }
    }

    private var stack: some View {
        VStack(alignment: .leading, spacing: 7) {
            said(aboutWidth: .infinity)
            ChoiceRows { actions() }.choicesAlongTheEdge()
        }
    }

    private func said(aboutWidth: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).font(.system(size: 12, weight: .medium)).foregroundStyle(color).frame(width: 16).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: wide ? 6 : 2) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(WorkspaceStyle.ink).layoutPriority(1)
                    if let about {
                        Text(about).font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                            .frame(maxWidth: aboutWidth, alignment: .leading).help(about)
                    }
                }
                words()
            }
        }
    }
}

// MARK: - Markdown (native, for the plan card)

/// Paragraphs, lists, headings, tables as written and fenced code blocks, with inline markdown inside them.
struct MarkdownText: View {
    let text: String

    init(_ text: String) { self.text = text }

    struct Item: Equatable {
        /// "•", or the number it has in the text.
        let mark: String
        var text: String
        var depth = 0
    }
    enum Segment: Equatable { case paragraph(String), bullets([Item]), heading(String), code(String) }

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
                                Text(item.mark).monospacedDigit().foregroundStyle(.secondary)
                                    .frame(minWidth: item.mark == "•" ? nil : 16, alignment: .trailing)
                                Text(inline(item.text)).lineSpacing(3)
                            }
                            .padding(.leading, CGFloat(item.depth) * 16)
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

    var segments: [Segment] {
        var result: [Segment] = []
        var paragraph: [String] = []
        var bullets: [Item] = []
        var code: [String]?
        var table: [String] = []
        func flush() {
            if !table.isEmpty { result.append(.code(table.joined(separator: "\n"))); table = [] }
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
            if line.hasPrefix("|") {
                if table.isEmpty { flush() }
                table.append(line)
                continue
            }
            if !table.isEmpty { flush() }
            if line.hasPrefix("#") {
                flush()
                result.append(.heading(line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)))
            } else if let item = Self.bullet(line) {
                if !paragraph.isEmpty { result.append(.paragraph(paragraph.joined(separator: "\n"))); paragraph = [] }
                bullets.append(.init(mark: item.mark, text: item.text, depth: min(4, rawLine.prefix { $0 == " " }.count / 2)))
            } else if !bullets.isEmpty, rawLine.hasPrefix("  ") {
                bullets[bullets.count - 1].text += " " + line
            } else {
                if !bullets.isEmpty { result.append(.bullets(bullets)); bullets = [] }
                paragraph.append(line)
            }
        }
        if let code { result.append(.code(code.joined(separator: "\n"))) }
        flush()
        return result
    }

    private static func bullet(_ line: String) -> (mark: String, text: String)? {
        if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") { return ("•", String(line.dropFirst(2))) }
        if let range = line.range(of: #"^\d+[.)] "#, options: .regularExpression) { return (String(line[range].dropLast()), String(line[range.upperBound...])) }
        return nil
    }
}
