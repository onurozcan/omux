import Foundation

/// Codex presents a single decision for an explicitly marked, field-free
/// MCP approval. A form asking for input needs the original client.
struct CodexElicitation: Hashable {
    let detail: String
    /// The first line of `detail`, when it says which tool is to be used.
    let heading: String?
    private let toolCall: Bool
    private let persistence: Set<String>

    init?(params: [String: Any]) {
        guard params["mode"] as? String == "form", params["url"] == nil, params["challenge"] == nil,
              let server = params["serverName"] as? String, !server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let message = params["message"] as? String, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let schema = params["requestedSchema"] as? [String: Any], schema["type"] as? String == "object",
              schema.keys.allSatisfy({ ["$schema", "type", "properties", "required"].contains($0) }),
              (schema["properties"] as? [String: Any])?.isEmpty == true,
              schema["required"] == nil || (schema["required"] as? [String])?.isEmpty == true,
              let meta = params["_meta"] as? [String: Any],
              meta["codex_requires_user_input"] as? Bool != true else { return nil }

        toolCall = meta["codex_approval_kind"] as? String == "mcp_tool_call"
        let consent = meta["codex_request_type"] as? String == "approval_request"
        guard toolCall || (consent && meta["codex_approval_kind"] == nil),
              meta["codex_request_type"] == nil || consent else { return nil }
        switch meta["persist"] {
        case nil: persistence = []
        case let mode as String: persistence = [mode]
        case let modes as [String]: persistence = Set(modes)
        default: return nil
        }
        guard persistence.isSubset(of: ["session", "always"]) else { return nil }

        var source = server
        if let environment = params["environmentId"] as? String { source += " · " + environment }
        var parts: [String]
        if toolCall, let tool = meta["tool_name"] as? String {
            heading = McpCall.title(server: source, tool: tool)
            parts = [heading!]
            // Codex's own wording says no more than that.
            if message != "Allow the \(server) MCP server to run tool \"\(tool)\"?" { parts.append(message) }
        } else {
            heading = nil
            parts = [source, message]
        }
        if let arguments = meta["tool_params"] ?? meta["tool_params_display"], !(arguments is NSNull) {
            guard JSONSerialization.isValidJSONObject(arguments),
                  let data = try? JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys, .withoutEscapingSlashes])
            else { return nil }
            if data.count > 2 { parts.append((arguments as? [String: Any]).map(McpCall.words) ?? String(decoding: data, as: UTF8.self)) }
        }
        detail = parts.joined(separator: "\n")
    }

    var additional: [(id: String, title: String)] {
        var options = [("accept", "Allow once")]
        if persistence.contains("session") { options.append(("accept_session", "Allow for this session")) }
        if persistence.contains("always") { options.append(("accept_always", "Always allow")) }
        if !toolCall { options.append(("decline", "Deny")) }
        options.append(("cancel", "Cancel"))
        return options
    }

    /// Match Codex's approval action response. Only the chosen scope is
    /// returned. No server metadata or tool arguments are echoed.
    func result(_ choice: PermissionChoice) -> [String: Any]? {
        guard case .other(let id) = choice, additional.contains(where: { $0.id == id }) else { return nil }
        var response: [String: Any] = ["action": "accept", "content": NSNull(), "_meta": NSNull()]
        switch id {
        case "accept": break
        case "accept_session": response["_meta"] = ["persist": "session"]
        case "accept_always": response["_meta"] = ["persist": "always"]
        case "decline": response["action"] = "decline"
        case "cancel":
            response["action"] = "cancel"
            if toolCall { response["_meta"] = ["codex_approval_cancellation_reason": "user"] }
        default: return nil
        }
        return response
    }
}
