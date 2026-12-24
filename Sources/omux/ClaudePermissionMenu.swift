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
    /// became "tab to amend · esc to cancel" in Claude Code 2.1.358. Lowercased text.
    private static func isFooter(_ text: String) -> Bool {
        text.hasPrefix("esc to cancel") || text.hasPrefix("enter to select") || text.hasPrefix("╰─") ||
            text.split(separator: "·").allSatisfy {
                $0.trimmingCharacters(in: .whitespaces).wholeMatch(of: #/(?:esc|enter|tab|(?:shift|ctrl)\+[a-z]+) to [a-z ]+/#) != nil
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

/// Claude Code's /mcp dialog as it reads on the screen, before and since 2.1.358.
/// Matched closely: Escape is sent on it, and would stop an agent or refuse a request.
enum ClaudeMCPDialog {
    /// The list of servers.
    static func listsServers(_ lines: [String]) -> Bool {
        lines.contains {
            let text = $0.trimmingCharacters(in: CharacterSet(charactersIn: " │\t"))
            return text == "MCP servers" || text.hasPrefix("Manage MCP servers")
        }
    }

    /// One server, with its options.
    static func showsServer(_ lines: [String]) -> Bool {
        lines.suffix(4).contains { $0.lowercased().firstMatch(of: #/\besc to (?:go )?back\b/#) != nil }
    }
}
