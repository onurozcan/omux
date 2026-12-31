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

    /// Codex's own word for each of its servers, with what helps where one doesn't work.
    static func servers(_ items: [[String: Any]], local: Overview) -> Overview {
        var info = local, states = [String: AgentConfig.Health]()
        for item in items {
            guard let name = item["name"] as? String else { continue }
            let now = health(item)
            states[name] = now
            let i = info.rows.firstIndex { $0.name == name } ?? info.rows.endIndex
            if i == info.rows.endIndex {
                info.rows.append(Row(name: name, detail: item["httpOrigin"] as? String ?? "", note: (item["pluginId"] as? String).map { "Plugin " + $0 } ?? "Codex"))
            }
            let shared = info.rows[i].arg == AgentConfig.SharedServer.arg, own = info.rows[i].actions.contains("remove")
            var actions: [String] = switch now.state {
            case .signIn: ["login"]
            case .refused, .failed: ["retry"]
            case .off: own ? ["enable"] : []
            case .connected: item["authStatus"] as? String == "oAuth" && !shared ? ["logout"] : []
            default: []
            }
            if own { actions += now.state == .off ? ["remove"] : ["disable", "remove"] }
            // It works without, and may have more to offer with it.
            if now.state == .connected, item["authStatus"] as? String == "notLoggedIn" { actions.append("login") }
            (info.rows[i].state, info.rows[i].status, info.rows[i].advice, info.rows[i].actions) = (now.dot, now.words, now.advice, actions)
        }
        // Codex gets omux's servers as it starts, and names every one it got.
        for i in info.rows.indices where info.rows[i].arg == AgentConfig.SharedServer.arg && states[info.rows[i].name] == nil {
            states[info.rows[i].name] = .init(.apart)
            info.rows[i].joinsAfterRestart()
        }
        let known = info.rows.map { states[$0.name] ?? .init($0.state == "off" ? .off : .unknown) }
        info.rows = info.rows.indices.sorted { (known[$0].rank, $0) < (known[$1].rank, $1) }.map { info.rows[$0] }
        info.summary = AgentConfig.summary(known)
        return info
    }

    /// Codex's servers while no session runs. `items` is what its command says about them: who is
    /// signed in. Whether they work shows once Codex connects to them.
    static func resting(_ local: Overview, _ items: [[String: Any]] = []) -> Overview {
        var info = local
        for i in info.rows.indices {
            if info.rows[i].arg == AgentConfig.SharedServer.arg { info.rows[i].status = "Joins when the session starts"; continue }
            guard info.rows[i].state != "off", let item = items.first(where: { $0["name"] as? String == info.rows[i].name }) else { continue }
            switch item["auth_status"] as? String {
            // It may work without.
            case "not_logged_in": (info.rows[i].status, info.rows[i].actions) = ("Not signed in", ["login"] + local.rows[i].actions)
            case "o_auth", "oauth": (info.rows[i].status, info.rows[i].actions) = ("Signed in", ["logout"] + local.rows[i].actions)
            default: break
            }
        }
        if !info.rows.isEmpty { info.summary = "\(info.rows.count) set up. Codex connects to them when the session starts." }
        return info
    }

    private static func health(_ item: [String: Any]) -> AgentConfig.Health {
        let tools = (item["tools"] as? [String: Any])?.count ?? 0
        if item["authStatus"] as? String == "notLoggedIn", tools == 0 { return .init(.signIn) }
        switch item["runtimeStatus"] as? String {
        case "connected": return .init(.connected, tools: tools)
        case "authenticationRequired": return .init(.signIn)
        case "failed": return AgentConfig.failure(item["toolsError"] as? String ?? "")
        case "cancelled": return .init(.failed, reason: "it was stopped")
        case "disabled": return .init(.off)
        default: return tools > 0 ? .init(.connected, tools: tools) : .init(.unknown)
        }
    }

    /// What Codex runs at its events, and whether it may: one that is new or was changed waits
    /// until it is trusted in /hooks.
    static func hooks(_ result: [String: Any]) -> Overview? {
        guard let entries = result["data"] as? [[String: Any]] else { return nil }
        let rows = entries.flatMap { $0["hooks"] as? [[String: Any]] ?? [] }.compactMap { hook -> Row? in
            guard let event = hook["eventName"] as? String else { return nil }
            let matcher = hook["matcher"] as? String ?? "", trust = hook["trustStatus"] as? String
            let words = switch hook["handlerType"] as? String {
            case "mcpTool": "Uses \(hook["tool"] as? String ?? "a tool") from \(hook["server"] as? String ?? "a server")"
            case "prompt": "Asks a model"
            case "agent": "Asks an agent"
            default: AgentConfig.safe((hook["command"] as? String ?? "").replacingOccurrences(of: "\n", with: " "))
            }
            var row = Row(name: event.prefix(1).uppercased() + event.dropFirst() + (matcher.isEmpty || matcher == "*" ? "" : " · " + matcher), detail: words,
                          note: (hook["pluginId"] as? String).map { "plugin " + $0 } ?? hook["source"] as? String ?? "Codex", state: "on")
            if hook["enabled"] as? Bool == false { (row.state, row.status) = ("off", "Off") }
            else if trust == "untrusted" || trust == "modified" {
                (row.state, row.status) = ("ask", trust == "modified" ? "Changed: doesn’t run until you trust it again" : "Doesn’t run until you trust it")
            }
            return row
        }
        let waiting = rows.filter { $0.state == "ask" }.count
        return Overview(title: "Hooks", summary: AgentConfig.hookCount(rows) + (waiting > 0 ? " · \(waiting) not trusted yet" : ""), rows: rows, command: "/hooks", kind: "hooks")
    }

    @MainActor static func load(_ kind: String, project: String, provider: SessionProvider, tab: UUID) async -> Overview? {
        guard provider.isAgent else { return nil }
        var local = await Task.detached(priority: .userInitiated) {
            AgentConfig.overview(for: kind, project: project, provider: provider)
        }.value
        if kind == "mcp", provider != .claude, let current = local, let group = Store.shared.group(containing: tab) {
            local = withShared(current, servers: SharedMCP.shared.granted(to: provider, in: group))
        }
        if provider == .gemini, kind == "permissions", var info = local,
           let session = Store.shared.gemini[tab], session.ready {
            let mode = session.modes.first { $0.id == session.mode }?.name ?? session.mode
            info.rows.insert(Row(name: "This session", detail: mode, note: session.model, state: "on"), at: 0)
            return info
        }
        guard !Task.isCancelled, provider == .codex, let local else { return local }
        guard CodexManager.shared.isConnected(tab) else { return local.kind == "mcp" ? resting(local) : local }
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
            case "hooks":
                return try await hooks(connection.request("hooks/list", params: ["cwds": [project]])) ?? local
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
            Row(name: server.identifier, detail: server.kind,
                note: "Shared", arg: AgentConfig.SharedServer.arg)
        }
        info.rows.insert(contentsOf: shared, at: 0)
        info.summary = "\(info.rows.count) set up"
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
    /// Puts a list in the chat. The servers' one follows how they are from then on.
    func present(_ data: AgentConfig.Overview, adding: Bool = false, in store: Store) {
        var info = data
        info.opensForm = adding
        show(info)
        guard info.kind == "mcp" else { return }
        let id = tabID
        Task { await AgentDesk.shared.look(id, in: store) }
    }
}

extension Store {
    func configurationFolder(_ id: UUID) -> String {
        let path = tab(id)?.directory ?? group(containing: id)?.directory ?? runtime[id]?.cwd ?? NSHomeDirectory()
        return (path as NSString).expandingTildeInPath
    }
}
