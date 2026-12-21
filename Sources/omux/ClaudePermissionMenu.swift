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
        // Older unnumbered dialogs put a cursor next to exactly one of the last two choices.
        let pair = lines.suffix(6).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " │\t")).lowercased() }
            .filter { !$0.isEmpty && !$0.hasPrefix("esc to cancel") && !$0.hasPrefix("enter to select") && !$0.hasPrefix("╰─") }
            .suffix(2)
        guard pair.count == 2, let first = pair.first?.wholeMatch(of: #/(❯\s*)?(?:yes|allow)(?: once)?/#),
              let last = pair.last?.wholeMatch(of: #/(❯\s*)?(?:no|deny)/#),
              (first.1 == nil) != (last.1 == nil) else { return nil }
        return first.1 != nil ? "\r" : "y"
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
            let hint = text.lowercased()
            if hint.hasPrefix("esc to cancel") || hint.hasPrefix("enter to select") || hint.hasPrefix("╰─") {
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
