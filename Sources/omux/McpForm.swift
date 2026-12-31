import Foundation

/// What an MCP server asks the user for while one of its tools runs: values for a few fields, a
/// page to open, or a plain yes. Claude Code and Codex pass the same request on.
struct McpForm: Equatable {
    struct Field: Equatable {
        enum Kind: Equatable {
            case text(format: String?, shortest: Int, longest: Int?)
            case number(whole: Bool, least: Double?, most: Double?)
            case yesNo
            case one([String])
            case several([String], least: Int, most: Int?)
        }
        let name: String
        let title: String
        let kind: Kind
        let required: Bool
    }

    let server: String
    let message: String
    /// The page it wants opened.
    let url: URL?
    let fields: [Field]
    let prompts: [AgentQuestions.Prompt]
    /// What the server suggests.
    let suggested: [String: AgentQuestions.Reply]

    static func == (a: McpForm, b: McpForm) -> Bool {
        a.server == b.server && a.message == b.message && a.url == b.url && a.fields == b.fields
    }

    /// nil for a form with something omux can't show faithfully: that is for the terminal.
    /// `order` is the order the server lists its fields in, which decoding loses.
    init?(server: String, message: String, mode: String?, url: String?, schema: [String: Any]?, order: [String] = []) {
        guard !server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        self.server = server
        self.message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if mode == "url" || url != nil {
            guard let link = url.flatMap({ URL(string: $0) }), ["https", "http"].contains(link.scheme?.lowercased() ?? ""), link.host?.isEmpty == false else { return nil }
            self.url = link
            fields = []; prompts = []; suggested = [:]
            return
        }
        guard mode == nil || mode == "form" else { return nil }
        self.url = nil
        let properties = schema?["properties"] as? [String: Any] ?? [:]
        let required = schema?["required"] as? [String] ?? []
        func place(_ name: String) -> (Int, Int, String) {
            (order.firstIndex(of: name) ?? .max, required.firstIndex(of: name) ?? .max, name)
        }
        var fields: [Field] = [], prompts: [AgentQuestions.Prompt] = [], suggested: [String: AgentQuestions.Reply] = [:]
        for name in properties.keys.sorted(by: { place($0) < place($1) }) {
            guard let raw = properties[name] as? [String: Any], let (kind, labels) = Self.kind(raw) else { return nil }
            let title = (raw["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? name
            let field = Field(name: name, title: title, kind: kind, required: required.contains(name))
            fields.append(field)
            var several = false
            if case .several = kind { several = true }
            prompts.append(.init(id: name, question: title, options: labels.map { .init(label: $0, description: nil) },
                                 isSecret: false, multiSelect: several, closed: !labels.isEmpty, optional: !field.required,
                                 detail: raw["description"] as? String, hint: Self.hint(kind)))
            suggested[name] = Self.reply(raw["default"], kind)
        }
        self.fields = fields; self.prompts = prompts; self.suggested = suggested
    }

    private static func kind(_ raw: [String: Any]) -> (Field.Kind, [String])? {
        /// Plain values, or values with a title each.
        func choices(_ raw: [String: Any]) -> (values: [String], labels: [String])? {
            if let titled = (raw["oneOf"] ?? raw["anyOf"]) as? [[String: Any]] {
                let values = titled.compactMap { $0["const"] as? String }
                guard values.count == titled.count, !values.isEmpty else { return nil }
                return (values, zip(titled, values).map { $0["title"] as? String ?? $1 })
            }
            guard let values = raw["enum"] as? [String], !values.isEmpty else { return nil }
            let names = raw["enumNames"] as? [String]
            return (values, names?.count == values.count ? names! : values)
        }
        switch raw["type"] as? String {
        case "string":
            if raw["enum"] != nil || raw["oneOf"] != nil || raw["anyOf"] != nil {
                return choices(raw).map { (.one($0.values), $0.labels) }
            }
            return (.text(format: raw["format"] as? String, shortest: raw["minLength"] as? Int ?? 0, longest: raw["maxLength"] as? Int), [])
        case "number", "integer":
            return (.number(whole: raw["type"] as? String == "integer", least: (raw["minimum"] as? NSNumber)?.doubleValue, most: (raw["maximum"] as? NSNumber)?.doubleValue), [])
        case "boolean": return (.yesNo, ["Yes", "No"])
        case "array":
            return (raw["items"] as? [String: Any]).flatMap(choices).map {
                (.several($0.values, least: raw["minItems"] as? Int ?? 0, most: raw["maxItems"] as? Int), $0.labels)
            }
        default: return nil
        }
    }

    private static func hint(_ kind: Field.Kind) -> String? {
        switch kind {
        case .text("email", _, _): "name@example.com"
        case .text("uri", _, _): "https://…"
        case .text("date", _, _): "2026-01-31"
        case .text("date-time", _, _): "2026-01-31T09:00:00Z"
        case .number(let whole, _, _): whole ? "A whole number" : "A number"
        default: nil
        }
    }

    private static func reply(_ value: Any?, _ kind: Field.Kind) -> AgentQuestions.Reply? {
        guard let value, !(value is NSNull) else { return nil }
        switch kind {
        case .text: return (value as? String).map { .text($0) }
        case .number: return (value as? NSNumber).map { .text($0.stringValue) }
        case .yesNo: return (value as? Bool).map { .choices([$0 ? 0 : 1]) }
        case .one(let values): return (value as? String).flatMap(values.firstIndex(of:)).map { .choices([$0]) }
        case .several(let values, _, _):
            let set = Set((value as? [String] ?? []).compactMap(values.firstIndex(of:)))
            return set.isEmpty ? nil : .choices(set)
        }
    }

    // MARK: The answer

    struct Problem: Error, Equatable { let words: String }

    /// The values to send, each of the kind the server asked for.
    func content(_ replies: [String: AgentQuestions.Reply]) throws(Problem) -> [String: Any] {
        var content: [String: Any] = [:]
        for field in fields {
            guard let value = try value(field, replies[field.name]) else {
                if field.required { throw Problem(words: "\(field.title) is still empty.") }
                continue
            }
            content[field.name] = value
        }
        return content
    }

    private func value(_ field: Field, _ reply: AgentQuestions.Reply?) throws(Problem) -> Any? {
        var text = "", picked: [Int] = []
        switch reply {
        case .text(let typed): text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        case .choices(let set): picked = set.sorted()
        case nil: return nil
        }
        switch field.kind {
        case let .text(format, shortest, longest):
            guard !text.isEmpty else { return nil }
            if text.count < shortest { throw Problem(words: "\(field.title) needs at least \(shortest) characters.") }
            if let longest, text.count > longest { throw Problem(words: "\(field.title) can have \(longest) characters at most.") }
            let fits = switch format {
            case "email": text.wholeMatch(of: #/[^\s@]+@[^\s@]+/#) != nil
            case "uri": URL(string: text)?.scheme != nil
            case "date": text.wholeMatch(of: #/\d{4}-\d{2}-\d{2}/#) != nil
            case "date-time": text.wholeMatch(of: #/\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})/#) != nil
            default: true
            }
            guard fits else { throw Problem(words: "\(field.title) should look like \(Self.hint(field.kind) ?? "the example").") }
            return text
        case let .number(whole, least, most):
            guard !text.isEmpty else { return nil }
            let number: NSNumber? = whole ? Int(text).map { $0 as NSNumber } : Double(text.replacingOccurrences(of: ",", with: ".")).flatMap { $0.isFinite ? $0 as NSNumber : nil }
            guard let number else { throw Problem(words: "\(field.title) should be a \(whole ? "whole " : "")number.") }
            if let least, number.doubleValue < least { throw Problem(words: "\(field.title) should be \(Self.plain(least)) or more.") }
            if let most, number.doubleValue > most { throw Problem(words: "\(field.title) should be \(Self.plain(most)) or less.") }
            return number
        case .yesNo: return picked.first.map { $0 == 0 }
        case .one(let values): return picked.first.map { values[$0] }
        case let .several(values, least, most):
            guard !picked.isEmpty else { return nil }
            if picked.count < least { throw Problem(words: "Choose at least \(least) for \(field.title).") }
            if let most, picked.count > most { throw Problem(words: "Choose \(most) at most for \(field.title).") }
            return picked.map { values[$0] }
        }
    }

    private static func plain(_ number: Double) -> String { number == number.rounded() && abs(number) < 1e15 ? String(Int(number)) : String(number) }
}

/// An MCP server's request as Claude Code reports it. Its own dialog is open in the terminal too.
@MainActor
final class ClaudeForm: AgentQuestions {
    let server: String
    let received: Date
    /// omux's answer, until Claude Code comes for it.
    var answer: String?

    /// Without a `form` for what omux can't show. It keeps its place in the row, for the terminal.
    init(_ payload: [String: Any], received: Date = Date()) {
        server = payload["mcp_server_name"] as? String ?? ""
        self.received = received
        let form = McpForm(server: server, message: payload["message"] as? String ?? "",
                           mode: payload["mode"] as? String, url: payload["url"] as? String,
                           schema: payload["requested_schema"] as? [String: Any], order: payload["field_order"] as? [String] ?? [])
        super.init(prompts: form?.prompts ?? [], blocking: true, form: form)
    }
}

/// A call of an MCP server's tool, in words.
enum McpCall {
    /// "Use lookup from demo".
    static func title(server: String, tool: String) -> String { "Use \(tool) from \(server)" }

    /// "mcp__demo__lookup" → ("demo", "lookup"); "mcp__demo" stands for all its tools.
    static func parts(_ name: String) -> (server: String, tool: String?)? {
        let parts = name.components(separatedBy: "__")
        guard parts.count >= 2, parts[0] == "mcp", !parts[1].isEmpty else { return nil }
        let tool = parts.dropFirst(2).joined(separator: "__")
        return (parts[1], tool.isEmpty || tool == "*" ? nil : tool)
    }

    /// Everything it is called with, a line each. A value that isn't one plain line stays as
    /// JSON, so nothing in it can pass for another line.
    static func words(_ arguments: [String: Any]) -> String {
        arguments.keys.sorted().map { key in
            let value = arguments[key]!
            if let text = value as? String, !text.isEmpty, text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil { return "\(key): \(text)" }
            let json = (try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes])).map { String(decoding: $0, as: UTF8.self) }
            return "\(key): \(json ?? String(describing: value))"
        }.joined(separator: "\n")
    }
}
