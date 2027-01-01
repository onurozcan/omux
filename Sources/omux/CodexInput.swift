import Foundation
import Combine

/// The questions an agent asks at once and the user's answers so far, kept while the
/// user looks at another session. Answers never enter the prompt history, the clipboard, or the composer’s saved drafts.
@MainActor
class AgentQuestions: ObservableObject, Identifiable {
    struct Prompt: Decodable {
        struct Option: Decodable {
            let label: String
            let description: String?
        }

        let id: String
        let question: String
        let options: [Option]?
        let isSecret: Bool?
        let multiSelect: Bool?
        /// Only the answers listed count.
        var closed: Bool? = nil
        var optional: Bool? = nil
        var detail: String? = nil
        /// What an answer looks like.
        var hint: String? = nil

        var choices: [Option] { options ?? [] }
        var multiple: Bool { multiSelect == true }
        var secret: Bool { isSecret == true }
    }

    enum Reply: Equatable {
        case choices(Set<Int>)
        case text(String)
    }

    let prompts: [Prompt]
    let blocking: Bool
    /// An MCP server's request, whose fields are shown together.
    let form: McpForm?
    @Published private(set) var replies: [String: Reply] = [:]
    @Published var page = 0
    @Published var sending = false
    @Published var error: String?

    init(prompts: [Prompt], blocking: Bool, form: McpForm? = nil) {
        self.prompts = prompts
        self.blocking = blocking
        self.form = form
        replies = form?.suggested ?? [:]
    }

    func select(_ index: Int, for prompt: Prompt) {
        guard !sending, prompt.choices.indices.contains(index) else { return }
        var selected = Set([index])
        if prompt.multiple, case .choices(let previous) = replies[prompt.id] {
            selected.formSymmetricDifference(previous)
        } else if prompt.optional == true, replies[prompt.id] == .choices(selected) {
            // Nothing has to be chosen: a second click takes it back.
            selected = []
        }
        error = nil
        replies[prompt.id] = .choices(selected)
    }

    func type(_ text: String, for prompt: Prompt) {
        guard !sending else { return }
        if error != nil { error = nil }
        replies[prompt.id] = .text(text)
    }

    func text(for prompt: Prompt) -> String {
        if case .text(let text) = replies[prompt.id] { text } else { "" }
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

    /// Puts a whole answer in the place of what was there, as it comes from a phone.
    func take(_ picked: Set<Int>, _ text: String, for prompt: Prompt) {
        guard !sending else { return }
        type(text, for: prompt)
        let picked = picked.filter(prompt.choices.indices.contains)
        if !picked.isEmpty, text.isEmpty || prompt.multiple { replies[prompt.id] = .choices(picked) }
        else if text.isEmpty { replies[prompt.id] = nil }
    }

    /// Every question that needs one has an answer.
    var complete: Bool { prompts.allSatisfy { $0.optional == true || !answers(for: $0).isEmpty } }

    /// The values of a form, or nil with the reason under it.
    func formContent() -> [String: Any]? {
        do throws(McpForm.Problem) { return try form?.content(replies) } catch { self.error = error.words; return nil }
    }
}

/// One of Codex's requests for input.
@MainActor
final class CodexInput: AgentQuestions {
    let requestID: CodexRequestID
    let threadID: String
    let turnID: String
    let itemID: String

    /// An MCP server asks for something. Codex's own requests in this form carry marks of theirs
    /// and are approvals, or for its terminal.
    init?(form message: [String: Any], turn: String?) {
        guard message["method"] as? String == "mcpServer/elicitation/request",
              let request = CodexRequestID(message["id"]),
              let params = message["params"] as? [String: Any],
              let thread = params["threadId"] as? String, !thread.isEmpty,
              let turn = params["turnId"] as? String ?? turn, !turn.isEmpty, params["challenge"] == nil,
              (params["_meta"] as? [String: Any])?.keys.contains(where: { $0.hasPrefix("codex") }) != true,
              let form = McpForm(server: params["serverName"] as? String ?? "", message: params["message"] as? String ?? "",
                                 mode: params["mode"] as? String, url: params["url"] as? String,
                                 schema: params["requestedSchema"] as? [String: Any], order: params["fieldOrder"] as? [String] ?? []) else { return nil }
        requestID = request
        threadID = thread
        turnID = turn
        itemID = ""
        super.init(prompts: form.prompts, blocking: true, form: form)
    }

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
        super.init(prompts: questions, blocking: params["isBlocking"] as? Bool ?? true)
    }

    func result(skipping: Bool = false) -> [String: Any]? {
        if form != nil {
            if skipping { return ["action": "decline", "content": NSNull(), "_meta": NSNull()] }
            return formContent().map { ["action": "accept", "content": $0, "_meta": NSNull()] }
        }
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

/// Claude Code's AskUserQuestion. It names an answer by its question's text.
@MainActor
final class ClaudeInput: AgentQuestions {
    let request: UUID
    /// What was typed for a question with several choices: Claude Code takes it beside the ticks.
    @Published private var added: [String: String] = [:]

    init(_ request: ClaudeRequest) {
        self.request = request.id
        super.init(prompts: request.tool.questions.map { question in
            Prompt(id: question.text, question: question.text,
                   options: question.options.indices.map {
                       .init(label: question.options[$0], description: question.descriptions.indices.contains($0) ? question.descriptions[$0] : nil)
                   }, isSecret: false, multiSelect: question.multi, hint: question.multi ? "Add your own answer" : nil)
        }, blocking: true)
    }

    override func type(_ text: String, for prompt: Prompt) {
        guard prompt.multiple else { super.type(text, for: prompt); return }
        guard !sending else { return }
        if error != nil { error = nil }
        added[prompt.id] = text
    }

    override func text(for prompt: Prompt) -> String { prompt.multiple ? added[prompt.id] ?? "" : super.text(for: prompt) }

    override func answers(for prompt: Prompt) -> [String] {
        let own = (added[prompt.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return super.answers(for: prompt) + (own.isEmpty ? [] : [own])
    }

    var result: [String: String]? {
        guard complete else { return nil }
        return Dictionary(prompts.map { ($0.id, answers(for: $0).joined(separator: ", ")) }) { first, _ in first }
    }
}
