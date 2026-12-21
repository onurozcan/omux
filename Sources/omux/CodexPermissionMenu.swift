import Foundation

/// A live Codex approval overlay can arrive without an app-server request.
/// Recognize only complete menus with their displayed shortcuts. The caller
/// compares the entire menu again before sending one key to the same terminal.
struct CodexPermissionMenu: Equatable {
    struct Option: Equatable, Identifiable {
        let id: String
        let title: String
        let keys: String
    }

    let detail: String
    let options: [Option]
    private let screen: [String]

    init?(lines: [String]) {
        let text = lines.map { $0.trimmingCharacters(in: .whitespaces) }
        guard let end = text.lastIndex(where: { !$0.isEmpty }) else { return nil }
        let form = text[end] == "enter to submit | esc to cancel"
        guard form || text[end] == "Press enter to confirm or esc to cancel" ||
              text[end] == "Press enter to confirm or esc to cancel or o to open thread" else { return nil }

        let row = #/(›\s+)?([1-9])\.\s+(.+)/#
        guard let start = text[..<end].lastIndex(where: { $0.wholeMatch(of: row)?.2 == "1" }),
              let header = text[..<start].lastIndex(where: { Prompt($0) != nil }),
              let prompt = Prompt(text[header]), (prompt == .form) == form else { return nil }
        let body = text[(header + 1)..<start].filter { !$0.isEmpty }
        guard prompt.hasContext(body),
              !body.contains(where: { $0.wholeMatch(of: row) != nil || $0.hasPrefix("›") || $0.hasPrefix("Press enter to confirm") }),
              !text[header..<end].contains(where: { $0.contains("…") || $0.hasSuffix("...") }) else { return nil }

        var labels = [String]()
        var selected = false
        for i in start..<end where !text[i].isEmpty {
            if let match = text[i].wholeMatch(of: row) {
                guard Int(match.2) == labels.count + 1 else { return nil }
                if match.1 != nil {
                    guard !selected else { return nil }
                    selected = true
                }
                labels.append(String(match.3))
            } else {
                // Codex indents continuations under the numbered option.
                guard !labels.isEmpty, lines[i].hasPrefix("     "), !text[i].hasPrefix("›") else { return nil }
                labels[labels.count - 1] += " " + text[i]
            }
        }
        guard selected, labels.count > 1 else { return nil }
        var choices = [Option]()
        for (index, label) in labels.enumerated() {
            let number = String(index + 1)
            guard let choice = prompt.option(label, number: number),
                  !choices.contains(where: { $0.keys == choice.keys || $0.title == choice.title }) else { return nil }
            choices.append(choice)
        }
        guard let last = choices.last, last.title.hasPrefix("No,") || last.title.hasPrefix("Cancel ") || last.title == "Cancel" else { return nil }
        if form && choices.first?.title != "Allow" { return nil }
        screen = Array(lines[header...end])
        detail = ((form ? [] : [text[header]]) + body).joined(separator: "\n")
        options = choices
    }

    private enum Prompt {
        case command, input, edits, network, permissions, unsupported, form

        init?(_ title: String) {
            switch title {
            case "Would you like to run the following command?": self = .command
            case "Would you like to make the following edits?": self = .edits
            case "Would you like to grant these permissions?": self = .permissions
            case "Would you like to send input to the existing terminal?": self = .input
            case "Field 1/1": self = .form
            default:
                if title.wholeMatch(of: #/Would you like to send input to terminal [0-9]+\?/#) != nil { self = .input }
                else if title.wholeMatch(of: #/Do you want to approve network access to "[^"]+"\?/#) != nil { self = .network }
                else if title.hasPrefix("Codex cannot display this form from "), title.hasSuffix(".") { self = .unsupported }
                else { return nil }
            }
        }

        func hasContext(_ body: [String]) -> Bool {
            switch self {
            case .command: body.contains { $0.hasPrefix("$ ") }
            case .input: body.contains { $0.hasPrefix("Input: ") }
            case .edits: body.contains { $0.hasPrefix("Destination: ") }
            case .permissions: body.contains { $0.hasPrefix("Permission rule: ") }
            case .network: true // The host is in the heading.
            case .unsupported: body.contains { $0.hasPrefix("Server: ") }
            case .form: !body.isEmpty
            }
        }

        // Codex 0.179 approval_overlay.rs displays each decision's key.
        // A remapped, missing or mismatched binding is not actionable here.
        func option(_ label: String, number: String) -> Option? {
            if self == .form {
                guard let title = Self.formTitle(label) else { return nil }
                return Option(id: number, title: title, keys: number)
            }
            guard let match = label.wholeMatch(of: #/(.+) \((esc|[yarpdn])\)/#) else { return nil }
            let title = String(match.1), key = String(match.2)
            switch (self, key, title) {
            case (.command, "y", "Yes, proceed"), (.input, "y", "Yes, proceed"), (.edits, "y", "Yes, proceed"),
                 (.edits, "a", "Yes, and don't ask again for these files"),
                 (.network, "y", "Yes, just this once"), (.network, "a", "Yes, and allow this host for this conversation"),
                 (.network, "p", "Yes, and allow this host in the future"), (.network, "d", "No, and block this host in the future"),
                 (.permissions, "y", "Yes, grant these permissions for this turn"),
                 (.permissions, "r", "Yes, grant for this turn with strict auto review"),
                 (.permissions, "a", "Yes, grant these permissions for this session"),
                 (.permissions, "d", "No, continue without permissions"),
                 (.unsupported, "y", "Accept without optional fields"), (.unsupported, "n", "Decline and continue"),
                 (.unsupported, "esc", "Cancel this request"): break
            case (_, "a", "Yes, and don't ask again for this command in this session"),
                 (_, "a", "Yes, and allow these permissions for this session"):
                guard self == .command || self == .input else { return nil }
            case (_, "p", _):
                guard self == .command || self == .input,
                      title.wholeMatch(of: #/Yes, and don't ask again for commands that start with `.+`/#) != nil else { return nil }
            case (_, "d", "No, continue without running it"):
                guard self == .command || self == .input || self == .network else { return nil }
            case (_, "esc", "No, and tell Codex what to do differently"), (_, "n", "No, and tell Codex what to do differently"):
                guard self != .permissions && self != .unsupported else { return nil }
            default: return nil
            }
            return Option(id: number, title: title, keys: key == "esc" ? "\u{1b}" : key)
        }

        // mcp_server_elicitation.rs submits a numbered selection directly.
        // Only a single-field approval has these exact labels and descriptions.
        static func formTitle(_ label: String) -> String? {
            switch label.split(separator: " ").joined(separator: " ") {
            case "Allow Run the tool and continue", "Allow Allow this request and continue": "Allow"
            case "Allow for this session Run the tool and remember this choice for this session",
                 "Allow for this session Allow this request and remember this choice for this session": "Allow for this session"
            case "Always allow Run the tool and remember this choice for future tool calls",
                 "Always allow Allow this request and remember this choice for future requests": "Always allow"
            case "Deny Decline this request and continue": "Deny"
            case "Cancel Cancel this tool call", "Cancel Cancel this request": "Cancel"
            default: nil
            }
        }
    }
}
