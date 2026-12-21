import SwiftUI
import OmuxCore

/// Prefer the inventory of the connected app-server. Never start a provider to populate a menu.
enum HarnessCatalog {
    typealias Overview = AgentConfig.Overview
    typealias Row = AgentConfig.Row

    static func plugins(_ result: [String: Any]) -> Overview? {
        guard let markets = result["marketplaces"] as? [[String: Any]] else { return nil }
        var rows = [Row]()
        for market in markets {
            for plugin in market["plugins"] as? [[String: Any]] ?? [] {
                guard let name = plugin["name"] as? String, plugin["installed"] as? Bool != false else { continue }
                let details = [market["name"], plugin["localVersion"] ?? plugin["version"]].compactMap { $0 as? String }
                rows.append(Row(name: name, detail: details.joined(separator: " · "), note: "Codex",
                                state: plugin["enabled"] as? Bool == true ? "on" : "off"))
            }
        }
        return Overview(title: "Plugins", summary: "\(rows.count) installed in Codex. Manage them with /plugins.",
                        rows: rows, command: "/plugins", kind: "plugins")
    }

    static func skills(_ result: [String: Any], project: String) -> Overview? {
        guard let roots = result["data"] as? [[String: Any]],
              let root = roots.first(where: { $0["cwd"] as? String == project }),
              let skills = root["skills"] as? [[String: Any]] else { return nil }
        let rows = skills.compactMap { skill -> Row? in
            guard let name = skill["name"] as? String else { return nil }
            return Row(name: name, detail: (skill["shortDescription"] ?? skill["description"]) as? String ?? "",
                       note: (skill["pluginId"] ?? skill["scope"]) as? String ?? "Codex",
                       state: skill["enabled"] as? Bool == false ? "off" : "on")
        }
        return Overview(title: "Skills", summary: "\(rows.count) skills reported by Codex. Use $ to mention a skill.",
                        rows: rows, command: "/skills", kind: "skills")
    }

    static func servers(_ items: [[String: Any]], local: Overview) -> Overview {
        var info = local
        for item in items {
            guard let name = item["name"] as? String else { continue }
            let count = (item["tools"] as? [String: Any])?.count ?? 0
            let status = item["runtimeStatus"] as? String
            let note = [status, "\(count) tools"].compactMap { $0 }.joined(separator: " · ")
            let state = status == "connected" ? "on" : status == nil || status == "starting" ? "" : "off"
            if let i = info.rows.firstIndex(where: { $0.name == name }) {
                info.rows[i].note = info.rows[i].arg == "omux-shared" ? "Shared · " + note : note
                info.rows[i].state = state
            } else {
                info.rows.append(Row(name: name, detail: item["pluginId"] as? String ?? "Codex", note: note, state: state))
            }
        }
        info.summary = "\(items.count) servers reported by Codex. Configuration changes may require restarting the session."
        return info
    }

    @MainActor static func load(_ kind: String, project: String, provider: SessionProvider, tab: UUID?) async -> Overview? {
        guard provider.isAgent else { return nil }
        var local = await Task.detached(priority: .userInitiated) {
            AgentConfig.overview(for: kind, project: project, provider: provider)
        }.value
        if kind == "mcp", Persistence.workspaceEnabled, let current = local {
            let store = Store.shared
            let group = tab.flatMap { store.group(containing: $0) } ?? store.groups.first {
                !$0.isRemote && $0.workflowRoot == project
            }
            if let group {
                local = withShared(current, servers: SharedMCP.shared.projectServers(for: provider, group: group, headquarters: store.headquarters))
            }
        }
        if provider == .gemini, kind == "permissions", var info = local, let tab,
           let session = Store.shared.gemini[tab], session.ready {
            let mode = session.modes.first { $0.id == session.mode }?.name ?? session.mode
            info.rows.insert(Row(name: "This session", detail: mode, note: session.model, state: "on"), at: 0)
            return info
        }
        guard !Task.isCancelled, provider == .codex, let tab, let local, CodexManager.shared.isConnected(tab) else { return local }
        let manager = CodexManager.shared
        let connection = manager.connection(for: tab)
        do {
            switch local.kind {
            case "plugins":
                return try await plugins(connection.request("plugin/installed", params: ["cwds": [project]])) ?? local
            case "skills":
                return try await skills(connection.request("skills/list", params: ["cwds": [project]]), project: project) ?? local
            case "mcp":
                var params: [String: Any] = ["detail": "toolsAndAuthOnly", "limit": 100]
                if let thread = manager.thread(for: tab) { params["threadId"] = thread }
                var servers = [[String: Any]](), cursors = Set<String>()
                while !Task.isCancelled {
                    let result = try await connection.request("mcpServerStatus/list", params: params)
                    guard let page = result["data"] as? [[String: Any]] else { return local }
                    servers += page
                    guard let cursor = result["nextCursor"] as? String, !cursor.isEmpty, cursors.insert(cursor).inserted else { break }
                    params["cursor"] = cursor
                }
                return self.servers(servers, local: local)
            case "permissions":
                if let settings = manager.settings[tab] {
                    var info = local
                    info.rows.insert(Row(name: "This session", detail: settings.permission.detail, note: settings.plan ? "Plan" : "Live", state: "on"), at: 0)
                    return info
                }
            default: break
            }
        } catch {
            var info = local
            info.summary = "Live inventory unavailable. " + local.summary
            return info
        }
        return local
    }

    static func withShared(_ local: Overview, servers: [SharedMCPServer]) -> Overview {
        guard !servers.isEmpty else { return local }
        var info = local
        let shared = servers.map { server in
            Row(name: server.identifier, detail: server.transport == .http ? "HTTP" : "stdio",
                note: "Shared · configured", arg: "omux-shared")
        }
        info.rows.insert(contentsOf: shared, at: 0)
        info.summary = "\(shared.count) shared · \(local.rows.count) provider entries. Restart after changing access."
        info.empty = nil
        return info
    }

    static func skillToken(_ name: String, provider: SessionProvider) -> String? {
        guard provider.isAgent, name.range(of: #"^[\w.:-]+\z"#, options: .regularExpression) != nil else { return nil }
        if provider == .gemini { return "Use the \(name) skill." }
        return (provider == .codex ? "$" : "/") + name
    }
}

extension SessionTranscript {
    /// Check Claude's MCP connections only when opening the management card in chat.
    func presentTools(_ data: AgentConfig.Overview, project: String, replacing block: Int? = nil) {
        var info = data
        let live = provider == .claude && info.kind == "mcp"
        if live { info.summary = "Checking connections… " + info.summary }
        let id: Int
        if let block { id = block; update(info: block, with: info) }
        else { id = show(info) }
        guard live else { return }
        Task { [weak self] in
            let health = await AgentConfig.mcpHealth(project: project)
            let result = await Task.detached { AgentConfig.mcp(project: project, health: health) }.value
            guard let self, provider == .claude, blocks.contains(where: { $0.id == id && $0.info == info }) else { return }
            var checked = result
            let shared = data.rows.filter { $0.arg == "omux-shared" }
            if !shared.isEmpty {
                checked.rows.insert(contentsOf: shared, at: 0)
                checked.summary = data.summary
            }
            update(info: id, with: checked)
        }
    }
}

extension Store {
    func configurationFolder(_ id: UUID) -> String {
        let path = tab(id)?.directory ?? group(containing: id)?.directory ?? runtime[id]?.cwd ?? NSHomeDirectory()
        return (path as NSString).expandingTildeInPath
    }
}
