import Foundation

/// Claude Code's question dialog, read back from the terminal screen so the card can follow it.
/// The dialog has a row of tabs along the top, one per question and then Submit; the current
/// question's options as numbered rows, with "Type something" and "Chat about this" after them
/// and, for a multi-select question, a Submit row; and a review page at the end, which asks
/// "Ready to submit your answers?". The highlighted row carries ❯.
public struct QuestionDialog: Equatable {
    public enum Kind: Equatable {
        /// An option of the current question, by index.
        case option(Int)
        /// "Type something": a typed answer.
        case type
        /// A multi-select question's own Submit row.
        case submit
        /// "Chat about this": rejects the questions and lets you reply.
        case chat
        /// The review page's "Submit answers" and "Cancel".
        case submitAnswers, cancel
    }
    public struct Row: Equatable {
        public var kind: Kind
        /// The number the dialog gives the row, when it has one.
        public var number: Int?
        /// A multi-select box: ticked or not. nil for rows without one.
        public var checked: Bool?
        /// The dialog's own wording for the row: a multi-select's "Next" or "Submit".
        public var label: String = ""
    }
    public enum Page: Equatable { case question(Int), review }

    public var page: Page
    public var rows: [Row]
    /// Which row carries ❯.
    public var cursor: Int?
    /// Per question tab, whether it shows as answered (☒ rather than ☐).
    public var answered: [Bool]
    /// On the review page, the "question → answer" lines as shown.
    public var review: [String] = []

    public func row(_ kind: Kind) -> Int? { rows.firstIndex { $0.kind == kind } }
}

public enum QuestionScreen {
    public static let up = "\u{1b}[A"
    public static let down = "\u{1b}[B"
    public static let enter = "\r"
    private static let rowPattern = try! NSRegularExpression(pattern: #"^\s*(❯)?\s*(\d+)\.\s+(?:\[([^\]])\]\s+)?(.*?)\s*$"#)
    /// A multi-select question's confirm row: "Submit", or "Next" when more questions follow.
    private static let submitPattern = try! NSRegularExpression(pattern: #"^\s*(❯)?\s+(Submit|Next)\s*$"#)

    private static func isHint(_ line: String) -> Bool {
        let lower = line.lowercased()
        return lower.contains("esc to cancel") || lower.contains("enter to select")
    }

    /// Recent Claude Code keeps the numbered rows visible during custom text entry.
    public static func enteringText(_ lines: [String]) -> Bool {
        lines.suffix(3).contains {
            let line = $0.lowercased()
            return line.contains("enter to submit") && (line.contains("to navigate") || line.contains("ctrl+g"))
        }
    }

    /// The dialog on screen, or nil when the screen doesn't show one (the agent moved on, or the
    /// typed-answer field is open). `questions` tells which question the page shows.
    public static func parse(_ lines: [String], questions: [Question]) -> QuestionDialog? {
        guard !questions.isEmpty, !enteringText(lines) else { return nil }
        let header: Int
        let answered: [Bool]
        let ask = lines.lastIndex { line in
            let title = normalized(line)
            return title.hasPrefix("ask · ") || (title.hasPrefix("ask ") && title.hasSuffix(" submit"))
        }
        let boxes = lines.lastIndex { $0.contains("✔ Submit") && ($0.contains("☐") || $0.contains("☒")) }
        if let ask, ask > (boxes ?? -1), lines[(ask+1)...].contains(where: isHint) {
            header = ask
            let title = normalized(lines[ask])
            answered = questions.map { question in
                guard let label = question.header.map(normalized), !label.isEmpty else { return false }
                return ["✔", "✓", "☑"].contains { title.contains(label + " " + $0) }
            }
        } else if let tabs = boxes {
            header = tabs
            answered = lines[tabs].compactMap { $0 == "☒" ? true : $0 == "☐" ? false : nil }
        } else if let single = singleHeader(lines) {
            // One question has no tabs and no Submit: a single chip with its title heads the dialog.
            header = single
            answered = [lines[single].contains("☒")]
        } else {
            return nil
        }
        let body = Array(lines[(header + 1)...])
        let hint = body.firstIndex(where: isHint) ?? body.count
        let page = Array(body[..<hint])

        let compactReview = page.contains { normalized($0).hasSuffix("1. submit answers") } &&
            page.contains { normalized($0).hasSuffix("2. cancel") }
        if compactReview || page.contains(where: { $0.contains("Ready to submit your answers?") }) {
            var rows: [QuestionDialog.Row] = []
            var cursor: Int?
            var review: [String] = []
            for line in page {
                if let m = rowPattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) {
                    let label = line[Range(m.range(at: 4), in: line)!]
                    let kind: QuestionDialog.Kind = label.hasPrefix("Submit") ? .submitAnswers : .cancel
                    if m.range(at: 1).location != NSNotFound { cursor = rows.count }
                    rows.append(.init(kind: kind, number: Int(line[Range(m.range(at: 2), in: line)!]), checked: nil))
                } else {
                    let t = line.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "│ "))
                    if compactReview, let split = t.firstIndex(of: ":") {
                        let value = t[t.index(after: split)...].trimmingCharacters(in: .whitespaces)
                        review.append("\(t[..<split]) → \(value)")
                    } else if t.hasPrefix("●") { review.append(String(t.dropFirst()).trimmingCharacters(in: .whitespaces)) }
                    else if t.hasPrefix("→"), !review.isEmpty { review[review.count - 1] += " → " + String(t.dropFirst()).trimmingCharacters(in: .whitespaces) }
                }
            }
            guard rows.map(\.kind) == [.submitAnswers, .cancel] else { return nil }
            return QuestionDialog(page: .review, rows: rows, cursor: cursor, answered: answered, review: review)
        }

        // The question shown: its text comes right after the tabs, sometimes behind a │.
        var index: Int?
        for line in page where index == nil {
            let shown = normalized(line.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "│ ")))
            guard !shown.isEmpty else { continue }
            if let exact = questions.firstIndex(where: { normalized($0.text) == shown }) {
                index = exact
                break
            }
            guard shown.count >= 12 else { continue }
            index = questions.indices.first { i in
                let text = normalized(questions[i].text)
                return text.hasPrefix(String(shown.prefix(24))) || shown.hasPrefix(String(text.prefix(24)))
            }
        }
        let current = index ?? answered.firstIndex(of: false) ?? 0
        // The question's own options come first, however they are worded; the dialog's rows follow.
        guard questions.indices.contains(current) else { return nil }
        let expected = questions[current].options
        var rows: [QuestionDialog.Row] = []
        var cursor: Int?
        var options = 0
        for line in page {
            if let m = rowPattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) {
                let label = String(line[Range(m.range(at: 4), in: line)!])
                let box = m.range(at: 3).location == NSNotFound ? nil : String(line[Range(m.range(at: 3), in: line)!])
                let checked = box.map { $0 != " " }
                let kind: QuestionDialog.Kind
                if options < expected.count {
                    // A partial redraw, a different question or a scrolled list
                    // must not map a click to another answer by row number.
                    let shown = normalized(label).trimmingCharacters(in: CharacterSet(charactersIn: "…"))
                    let wanted = normalized(expected[options])
                    guard !shown.isEmpty, Int(line[Range(m.range(at: 2), in: line)!]) == options + 1,
                          wanted.hasPrefix(shown) || shown.hasPrefix(wanted) else { return nil }
                    kind = .option(options)
                    options += 1
                }
                else if label.hasPrefix("Type something") { kind = .type }
                else if label.hasPrefix("Chat about this") { kind = .chat }
                else { kind = .option(options); options += 1 }
                if m.range(at: 1).location != NSNotFound { cursor = rows.count }
                rows.append(.init(kind: kind, number: Int(line[Range(m.range(at: 2), in: line)!]), checked: checked))
            } else if let m = submitPattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) {
                if m.range(at: 1).location != NSNotFound { cursor = rows.count }
                rows.append(.init(kind: .submit, number: nil, checked: nil, label: String(line[Range(m.range(at: 2), in: line)!])))
            }
        }
        guard !rows.isEmpty, options >= expected.count else { return nil }
        return QuestionDialog(page: .question(current), rows: rows, cursor: cursor, answered: answered)
    }

    /// A box and a title on a line of their own: the head of a dialog that asks one question.
    private static let chipPattern = try! NSRegularExpression(pattern: #"^\s*[□☐☒▢◻]\s+\S.{0,40}$"#)

    /// Where a one-question dialog starts: its chip, the last one above the dialog's key hints.
    /// Without a chip to go by, the line before the options' first row, with room for the question.
    private static func singleHeader(_ lines: [String]) -> Int? {
        guard let hint = lines.lastIndex(where: isHint) else { return nil }
        let above = lines[..<hint]
        if let chip = above.lastIndex(where: { chipPattern.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }) { return chip }
        guard let first = above.lastIndex(where: { line in
            guard let m = rowPattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return false }
            return line[Range(m.range(at: 2), in: line)!] == "1"
        }) else { return nil }
        // The question sits in the few lines over its options, under a rule.
        let rule = lines[..<first].lastIndex(where: { $0.contains("────") })
        return max(rule ?? first - 4, first - 8, 0)
    }

    /// The arrow keys that move the highlight from `cursor` to `row`.
    public static func keys(from cursor: Int, to row: Int) -> String {
        row > cursor ? String(repeating: down, count: row - cursor) : String(repeating: up, count: cursor - row)
    }

    private static func normalized(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").lowercased()
    }
}
