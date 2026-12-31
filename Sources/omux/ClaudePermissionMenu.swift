import Foundation

/// Extra choices in Claude's current tool permission prompt. The hook and
/// request timestamp are checked by Store. Never reuse a digit from an old menu.
enum ClaudePermissionMenu {
    static func additional(_ lines: [String]) -> [(id: String, title: String)] {
        choices(in: lines).map { ($0.id, $0.title) }
    }

    static func keys(for id: String, in lines: [String]) -> String? {
        choices(in: lines).first { $0.id == id }?.key
    }

    /// Never a highlighted rule such as "Always allow" for a one-time approval: an unfamiliar prompt is
    /// left in the terminal for the user to review.
    static func once(_ lines: [String]) -> String? {
        if numbered(lines) != nil { return "1" }
        // Two unnumbered rows with the cursor on one of them. In auto mode "No" comes first and
        // has the cursor. A lost arrow key leaves Return on the refusal, never on the approval.
        let rows = lines.suffix(6).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " │\t")).lowercased() }
            .filter { !$0.isEmpty && !isFooter($0) }
            .suffix(2).map { $0.wholeMatch(of: #/(❯\s*)?(?:((?:yes|allow)(?: once)?)|no|deny)/#) }
        guard rows.count == 2, let first = rows[0], let last = rows[1],
              (first.2 == nil) != (last.2 == nil), (first.1 == nil) != (last.1 == nil) else { return nil }
        let allowIsFirst = first.2 != nil
        if (allowIsFirst ? first.1 : last.1) != nil { return "\r" }
        return (allowIsFirst ? "\u{1b}[A" : "\u{1b}[B") + "\r"
    }

    /// The keys listed under the choices, in whichever order: "Esc to cancel · Tab to amend"
    /// became "tab to amend · esc to cancel" in Claude Code 2.1.358. A request too long for the
    /// screen has "↑ 19 more lines" above them. "↓" would mean hidden choices. Under a background
    /// agent's there is "ctrl+x ctrl+k twice to stop background agents" too. Lowercased text.
    private static func isFooter(_ text: String) -> Bool {
        text.wholeMatch(of: #/↑ \d+ more lines?/#) != nil ||
        text.hasPrefix("esc to cancel") || text.hasPrefix("enter to select") || text.hasPrefix("╰─") ||
            text.split(separator: "·").allSatisfy {
                $0.trimmingCharacters(in: .whitespaces).wholeMatch(of: #/(?:esc|enter|tab|(?:shift|ctrl)\+[a-z]+)(?: ctrl\+[a-z]+)?(?: twice)? to [a-z ]+/#) != nil
            }
    }

    private static func numbered(_ lines: [String]) -> (titles: [String], menu: String)? {
        let row = #/[\s│]*(❯)?\s*([1-9])\.\s+(.+?)[\s│]*/#
        guard let start = lines.lastIndex(where: { $0.wholeMatch(of: row)?.2 == "1" }) else { return nil }
        var titles = [String]()
        var cursor: Int?
        var footer = false
        for line in lines[start...] {
            let text = line.trimmingCharacters(in: CharacterSet(charactersIn: " │\t"))
            if text.isEmpty { continue }
            if isFooter(text.lowercased()) {
                footer = true
                continue
            }
            guard !footer else { return nil }
            if let match = line.wholeMatch(of: row) {
                guard Int(match.2) == titles.count + 1 else { return nil }
                if match.1 != nil {
                    guard cursor == nil else { return nil }
                    cursor = titles.count
                }
                titles.append(String(match.3))
            } else {
                // Ink wraps long rule descriptions under the option's label.
                guard titles.count > 1, line.prefix(while: { " │\t".contains($0) }).count >= 4,
                      !text.hasPrefix("❯"), text.first?.isNumber != true else { return nil }
                titles[titles.count - 1] += " " + text
            }
        }

        guard let cursor, titles.count > 1, let last = titles.last?.lowercased(),
              ["yes", "yes once", "allow", "allow once"].contains(titles[0].lowercased()) else { return nil }
        if last == "no" || last == "deny" || last.hasPrefix("no,") {
            titles.removeLast()
        } else if !footer && !(titles.count == 2 && cursor == 1) {
            return nil
        }

        return (titles, lines[start...].joined(separator: "\n"))
    }

    /// The open request as text, to tell whether it is still the same one. Leaves out what redraws
    /// by itself: the time left before Claude Code refuses it, and the conversation above it.
    static func prompt(_ lines: [String]) -> String? {
        words(lines)?.replacing(#/(automatically block this request in) [\d:]+/#) { $0.1 }
    }

    /// The time left until Claude Code refuses the request by itself: "1:52".
    static func timeLeft(_ lines: [String]) -> String? {
        words(lines)?.firstMatch(of: #/automatically block this request in ([\d:]+)/#).map { String($0.1) }
    }

    private static func words(_ lines: [String]) -> String? {
        guard numbered(lines) != nil || once(lines) != nil else { return nil }
        let top = lines.lastIndex { isRule($0, "─") }.map { $0 + 1 } ?? 0
        return lines[top...].joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Why Claude Code asks, then the command, as far as they are on the screen. For requests
    /// it reports as just "permission prompt". The pending tool could be another agent's.
    static func request(_ lines: [String]) -> String? {
        guard let (reason, command) = parts(lines), reason != nil || command != ["…"] else { return nil }
        return ((reason.map { [$0] } ?? []) + command).joined(separator: "\n")
    }

    /// Why Claude Code asks before it runs a command.
    static func reason(_ lines: [String]) -> String? { parts(lines)?.reason }

    /// The command, as far as it is on the screen.
    static func command(_ lines: [String]) -> [String]? { parts(lines)?.command }

    private static func parts(_ lines: [String]) -> (reason: String?, command: [String])? {
        guard prompt(lines) != nil, let end = lines.lastIndex(where: { isRule($0, "╌") }),
              let question = lines[end...].firstIndex(where: { $0.hasPrefix(" Do you want to ") }) else { return nil }
        func text(_ rows: ArraySlice<String>) -> [String] {
            rows.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " │\t")) }.filter { !$0.isEmpty }
        }
        // Under a rule's or a hook's words stands where to change it: "/permissions to update rules".
        let reason = text(lines[(end + 1) ..< question].prefix { !$0.hasPrefix(" ⚠ Claude Code will") })
            .filter { $0.wholeMatch(of: #/\S+ to update (?:rules|hooks)/#) == nil }
        let start = lines[..<end].lastIndex { isRule($0, "╌") }
        // Without its first rule on the screen, the command began further up.
        let command = (start == nil ? ["…"] : []) + text(lines[(start.map { $0 + 1 } ?? 0) ..< end])
        return (reason.isEmpty ? nil : reason.joined(separator: " "), command)
    }

    /// A line across the dialog. Text inside it is always indented.
    private static func isRule(_ line: String, _ character: Character) -> Bool {
        line.count >= 20 && line.allSatisfy { $0 == character }
    }

    private static func choices(in lines: [String]) -> [(id: String, title: String, key: String)] {
        guard let (titles, menu) = numbered(lines) else { return [] }
        return titles.enumerated().dropFirst().compactMap { index, title in
            let lower = title.lowercased().replacingOccurrences(of: "’", with: "'")
            guard !lower.contains("…"), !lower.hasSuffix("..."),
                  lower.firstMatch(of: #/^(?:yes,\s+(?:and\s+)?)?(?:always allow\b|allow (?!once\b)|don't ask again\b|for (?:the rest of )?this session\b)/#) != nil else { return nil }
            let key = String(index + 1)
            return (key + "\n" + menu, title, key)
        }
    }
}
