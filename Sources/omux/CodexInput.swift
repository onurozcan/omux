import Foundation
import Combine

/// One server request, shared by the session and Inbox. Answers never enter the
/// prompt history, the clipboard, or the composer’s saved drafts.
@MainActor
final class CodexInput: ObservableObject, Identifiable {
    struct Prompt: Decodable {
        struct Option: Decodable {
            let label: String
            let description: String?
        }

        let id: String
        let header: String?
        let question: String
        let options: [Option]?
        let isSecret: Bool?
        let multiSelect: Bool?

        var choices: [Option] { options ?? [] }
        var multiple: Bool { multiSelect == true }
        var secret: Bool { isSecret == true }
    }

    enum Reply: Equatable {
        case choices(Set<Int>)
        case text(String)
    }

    let requestID: CodexRequestID
    let threadID: String
    let turnID: String
    let itemID: String
    let prompts: [Prompt]
    let blocking: Bool
    @Published private(set) var replies: [String: Reply] = [:]
    @Published var page = 0
    @Published var sending = false
    @Published var error: String?

    init?(message: [String: Any]) {
        guard message["method"] as? String == "item/tool/requestUserInput",
              let request = CodexRequestID(message["id"]),
              let params = message["params"] as? [String: Any],
              let thread = params["threadId"] as? String, !thread.isEmpty,
              let turn = params["turnId"] as? String, !turn.isEmpty,
              let item = params["itemId"] as? String, !item.isEmpty,
              let raw = params["questions"] as? [[String: Any]], !raw.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: raw),
              let questions = try? JSONDecoder().decode([Prompt].self, from: data),
              Set(questions.map(\.id)).count == questions.count,
              questions.allSatisfy({ !$0.id.isEmpty && !$0.question.isEmpty && $0.choices.allSatisfy { !$0.label.isEmpty } })
        else { return nil }
        requestID = request
        threadID = thread
        turnID = turn
        itemID = item
        prompts = questions
        blocking = params["isBlocking"] as? Bool ?? true
    }

    func select(_ index: Int, for prompt: Prompt) {
        guard !sending, prompt.choices.indices.contains(index) else { return }
        var selected = Set([index])
        if prompt.multiple, case .choices(let previous) = replies[prompt.id] {
            selected.formSymmetricDifference(previous)
        }
        replies[prompt.id] = .choices(selected)
    }

    func type(_ text: String, for prompt: Prompt) {
        guard !sending else { return }
        replies[prompt.id] = .text(text)
    }

    /// A typed reply replaces the selection. Codex treats a note accompanying
    /// an option as a vote for that option, even if the note says otherwise.
    func answers(for prompt: Prompt) -> [String] {
        switch replies[prompt.id] {
        case .choices(let selected):
            return prompt.choices.indices.filter { selected.contains($0) }.map { prompt.choices[$0].label }
        case .text(let text):
            let value = prompt.secret ? text : text.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? [] : [value]
        case nil: return []
        }
    }

    func result(skipping: Bool = false) -> [String: Any]? {
        var payload: [String: [String: [String]]] = [:]
        if skipping {
            guard !blocking else { return nil }
        } else {
            for prompt in prompts {
                let values = answers(for: prompt)
                guard !values.isEmpty else { return nil }
                payload[prompt.id] = ["answers": values]
            }
        }
        return ["answers": payload]
    }
}
