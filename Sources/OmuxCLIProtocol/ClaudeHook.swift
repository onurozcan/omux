import Foundation

/// What Claude Code tells omux through its hooks, on the way from `omux hook` to the app.
///
/// omux loads a small plugin into the Claude Code sessions it starts. Each event runs
/// `omux hook <Event>` with a JSON object on stdin, which this trims to what the app shows and
/// sends over the session's own socket. For a permission request the tool waits for the answer.
public enum ClaudeHook {
    public static let command = "hook"
    public static let permission = "PermissionRequest"
    /// An MCP server asked the user for something and was answered in the terminal. omux can put
    /// its own answer in the place of that one.
    public static let formAnswer = "ElicitationResult"
    /// The events whose answer Claude Code waits for.
    public static let awaited: Set<String> = [permission, formAnswer]
    public static let events = ["SessionStart", "UserPromptSubmit", "MessageDisplay", permission, "PermissionDenied",
                                "PostToolUse", "PostToolUseFailure", "Elicitation", formAnswer, "Stop", "StopFailure"]

    /// A file being written can be megabytes; the card shows its start.
    static let longestText = 40_000
    private static let fields: Set<String> = [
        "session_id", "agent_id", "agent_type", "prompt", "model", "context_window",
        "tool_name", "tool_input", "permission_suggestions",
        "message_id", "delta",
        "mcp_server_name", "message", "mode", "url", "requested_schema",
        "background_tasks", "source", "effort",
    ]

    /// The request `omux hook` sends for an event. nil for one omux doesn't listen to, or for
    /// input that isn't the JSON object Claude Code writes. `folder` is where the session was
    /// started: a card names a file by its place in there.
    public static func request(event: String, input: Data, folder: String? = nil) -> CLIRequest? {
        guard events.contains(event), let object = try? JSONSerialization.jsonObject(with: input) as? [String: Any] else { return nil }
        var kept = object.filter { fields.contains($0.key) }, isCut = false
        for (name, value) in kept {
            var cut = false
            kept[name] = shorten(value, &cut)
            if name == "tool_input", cut { isCut = true }
        }
        // Nobody should allow what they don't see all of without knowing it.
        if isCut { kept["shortened"] = true }
        if let schema = object["requested_schema"] as? [String: Any] { kept["field_order"] = fieldOrder(schema, in: input) }
        if event == permission { kept["folder"] = folder }
        // The other events belong to the conversation these two name.
        if ["SessionStart", "UserPromptSubmit"].contains(event) { kept["transcript_path"] = object["transcript_path"] }
        guard let data = try? JSONSerialization.data(withJSONObject: kept) else { return nil }
        return CLIRequest(command: command, text: String(decoding: data, as: UTF8.self), name: event)
    }

    /// The names of a form's fields as they stand in its JSON, which a dictionary doesn't keep.
    public static func fieldOrder(_ schema: [String: Any], in json: Data) -> [String] {
        let text = String(decoding: json, as: UTF8.self)
        guard let names = (schema["properties"] as? [String: Any])?.keys, !names.isEmpty,
              let start = text.range(of: #""properties""#)?.upperBound else { return [] }
        var places: [(name: String, at: String.Index)] = []
        for name in names {
            guard let found = text.range(of: "\"" + NSRegularExpression.escapedPattern(for: name) + #""\s*:\s*\{"#, options: .regularExpression, range: start..<text.endIndex) else { continue }
            places.append((name, found.lowerBound))
        }
        return places.sorted { $0.at < $1.at }.map(\.name)
    }

    private static func shorten(_ value: Any, _ cut: inout Bool) -> Any {
        switch value {
        case let text as String:
            guard text.count > longestText else { return text }
            cut = true
            return String(text.prefix(longestText)) + "\n…"
        case let list as [Any]:
            if list.count > 200 { cut = true }
            return list.prefix(200).map { shorten($0, &cut) }
        case let object as [String: Any]: return object.mapValues { shorten($0, &cut) }
        default: return value
        }
    }

    /// The user's answer to a permission request, as the app sends it back.
    public enum Decision: Equatable {
        /// `permissions` are the updates to apply with it, as JSON: rules to remember, a mode to switch to.
        case allow(permissions: Data?, answers: [String: String]?)
        /// `stop` ends the turn as well, as "No" in Claude Code's own prompt does.
        case deny(message: String?, stop: Bool = false)

        public var encoded: String {
            var object: [String: Any]
            switch self {
            case let .allow(permissions, answers):
                object = ["allow": true]
                if let permissions, let list = try? JSONSerialization.jsonObject(with: permissions) { object["permissions"] = list }
                if let answers { object["answers"] = answers }
            case let .deny(message, stop):
                object = ["allow": false, "stop": stop]
                if let message { object["message"] = message }
            }
            return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        }
    }

    /// omux's answer to an MCP server's request, as the app sends it back.
    public static func form(accept content: [String: Any]?) -> String {
        let object: [String: Any] = content.map { ["action": "accept", "content": $0] } ?? ["action": "decline"]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// What `omux hook ElicitationResult` prints for Claude Code.
    public static func formOutput(for answer: String) -> Data? {
        guard var result = try? JSONSerialization.jsonObject(with: Data(answer.utf8)) as? [String: Any], result["action"] is String else { return nil }
        result["hookEventName"] = formAnswer
        return try? JSONSerialization.data(withJSONObject: ["hookSpecificOutput": result])
    }

    /// What `omux hook PermissionRequest` prints for Claude Code. The tool's input is Claude
    /// Code's own, never the shortened copy the app was shown.
    public static func output(for decision: String, input: Data) -> Data? {
        guard let answer = try? JSONSerialization.jsonObject(with: Data(decision.utf8)) as? [String: Any],
              let allow = answer["allow"] as? Bool,
              let request = try? JSONSerialization.jsonObject(with: input) as? [String: Any] else { return nil }
        var result: [String: Any] = ["behavior": allow ? "allow" : "deny"]
        if allow {
            if let permissions = answer["permissions"] { result["updatedPermissions"] = permissions }
            // Claude Code takes an allowed question or plan as answered only with its input.
            if let tool = request["tool_name"] as? String, ["AskUserQuestion", "ExitPlanMode"].contains(tool),
               var original = request["tool_input"] as? [String: Any] {
                if let answers = answer["answers"] { original["answers"] = answers }
                result["updatedInput"] = original
            }
        } else {
            if let message = answer["message"] { result["message"] = message }
            if answer["stop"] as? Bool == true { result["interrupt"] = true }
        }
        return try? JSONSerialization.data(withJSONObject: ["hookSpecificOutput": ["hookEventName": permission, "decision": result]])
    }
}
