import Foundation

/// What a Codex thread runs its next turn with, as its app-server reports it: the compose box
/// shows it and changes it, and a change made in Codex's own /permissions or /model shows too.
struct CodexSettings: Equatable {
    /// Codex's own permission presets. `custom` is any other combination of approval policy and
    /// sandbox, from config.toml or a named profile: shown as such, never picked.
    enum Permission: String, CaseIterable {
        case readOnly, ask, review, full, custom

        static let choices: [Permission] = [.readOnly, .ask, .review, .full]

        var label: String {
            switch self {
            case .readOnly: "Read only"
            case .ask: "Ask first"
            case .review: "Auto review"
            case .full: "Full access"
            case .custom: "Custom"
            }
        }

        /// What it lets Codex do, for the menu.
        var detail: String {
            switch self {
            case .readOnly: "Read only: asks before any edit"
            case .ask: "Ask first: edits in the project, asks for the rest"
            case .review: "Auto review: a reviewer agent answers the requests"
            case .full: "Full access: no sandbox, never asks"
            case .custom: "Custom, from Codex's configuration"
            }
        }

        var icon: String {
            switch self {
            case .readOnly: "eye"
            case .ask: "hand.raised"
            case .review: "checkmark.shield"
            case .full: "exclamationmark.triangle"
            case .custom: "slider.horizontal.3"
            }
        }

        /// The thread/settings/update that sets it; nil for `custom`.
        var update: [String: Any]? {
            switch self {
            case .readOnly: ["permissions": ":read-only", "approvalPolicy": "on-request", "approvalsReviewer": "user"]
            case .ask: ["permissions": ":workspace", "approvalPolicy": "on-request", "approvalsReviewer": "user"]
            case .review: ["permissions": ":workspace", "approvalPolicy": "on-request", "approvalsReviewer": "auto_review"]
            case .full: ["permissions": ":danger-full-access", "approvalPolicy": "never", "approvalsReviewer": "user"]
            case .custom: nil
            }
        }
    }

    var model: String
    /// nil when neither the thread nor the configuration names one: the model's own default.
    var effort: String?
    var permission: Permission
    var plan: Bool
    var folder: String?

    /// From the answer to thread/start or thread/resume, or the settings in thread/settings/updated,
    /// which name two of the fields differently.
    init?(_ raw: [String: Any]) {
        guard let model = raw["model"] as? String else { return nil }
        self.model = model
        effort = (raw["effort"] ?? raw["reasoningEffort"]) as? String
        plan = (raw["collaborationMode"] as? [String: Any])?["mode"] as? String == "plan"
        folder = raw["cwd"] as? String
        let sandbox = ((raw["sandboxPolicy"] ?? raw["sandbox"]) as? [String: Any])?["type"] as? String
        let reviewer = raw["approvalsReviewer"] as? String ?? "user"
        // A profile of the user's own reports the nearest sandbox; it isn't one of the presets.
        let profile = (raw["activePermissionProfile"] as? [String: Any])?["id"] as? String
        let named = profile.map { !$0.hasPrefix(":") } ?? false
        switch (sandbox, raw["approvalPolicy"] as? String, reviewer) {
        case _ where named: permission = .custom
        case ("readOnly", "on-request", "user"): permission = .readOnly
        case ("workspaceWrite", "on-request", "user"): permission = .ask
        case ("workspaceWrite", "on-request", "auto_review"), ("workspaceWrite", "on-request", "guardian_subagent"): permission = .review
        case ("dangerFullAccess", "never", _): permission = .full
        default: permission = .custom
        }
    }

    /// The thread/settings/update that has another thread run on the same model.
    var modelUpdate: [String: Any] {
        var change: [String: Any] = ["model": model]
        if let effort { change["effort"] = effort }
        return change
    }

    /// Plan mode on or off. Codex takes the model and effort along with it, so they stay as they are.
    func planUpdate(_ on: Bool) -> [String: Any] {
        ["collaborationMode": ["mode": on ? "plan" : "default",
                               "settings": ["model": model, "reasoning_effort": effort ?? NSNull(), "developer_instructions": NSNull()] as [String: Any]] as [String: Any]]
    }
}
