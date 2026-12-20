import Foundation

extension AgentConfig {
    /// Read inventories without launching tools, running extension code or exposing
    /// server arguments, HTTP headers, environment variables or keys to the web view.
    public static func geminiOverview(for command: String, project: String, home: URL = GeminiHistory.home) -> Overview? {
        typealias Object = [String: Any]
        func settings(_ folder: String) -> Object { json(folder + "/settings.json") ?? [:] }
        func children(_ path: String) -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        }
        let user = home.path
        let configs = [(settings(user), "user"), (settings(project + "/.gemini"), "project")]
        let kind = command == "plugin" || command == "extensions" ? "plugins" : command
        var rows = [Row]()
        func overview(_ title: String, _ summary: String, form: String? = nil) -> Overview {
            Overview(title: title, summary: summary, rows: rows, command: "", form: form, kind: kind,
                     actionID: "gemini-cli", actionLabel: "Open Gemini CLI")
        }
        if kind == "permissions" {
            for (config, scope) in configs {
                if let mode = (config["general"] as? Object)?["defaultApprovalMode"] as? String {
                    rows.append(Row(name: "Default mode", detail: mode, note: scope))
                }
                if let tools = config["tools"] as? Object {
                    for key in ["allowed", "exclude", "core"] {
                        for name in tools[key] as? [String] ?? [] { rows.append(Row(name: name, detail: key, note: scope)) }
                    }
                }
            }
            for (dir, scope) in [(user, "user"), (project + "/.gemini", "project")] {
                for file in children(dir + "/policies") where file.hasSuffix(".toml") {
                    rows.append(Row(name: file, detail: "Policy file", note: scope))
                }
            }
            return overview("Permissions", "Use the mode picker in a connected Gemini session. Gemini CLI applies its own policies and project trust.")
        }

        let root = user + "/extensions"
        let config = json(root + "/extension-enablement.json") ?? [:]
        var extensions: [(path: String, name: String, manifest: Object, active: Bool)] = []
        for dir in children(root) {
            let path = root + "/" + dir
            guard let manifest = json(path + "/gemini-extension.json"), let name = manifest["name"] as? String else { continue }
            var active = true
            for rule in (config[name] as? Object)?["overrides"] as? [String] ?? [] {
                let pattern = rule.hasPrefix("!") ? String(rule.dropFirst()) : rule
                let base = pattern.hasSuffix("/**") ? String(pattern.dropLast(3)) : pattern
                if base == project || pattern == "*" || pattern == "**" || (pattern.hasSuffix("/**") && project.hasPrefix(base + "/")) {
                    active = !rule.hasPrefix("!")
                }
            }
            extensions.append((path, name, manifest, active))
        }
        let enabled = extensions.filter(\.active)
        switch kind {
        case "plugins":
            rows = extensions.map {
                Row(name: $0.name, detail: $0.manifest["version"] as? String ?? "", note: "Extension", state: $0.active ? "on" : "off")
            }
            return overview("Extensions", "\(enabled.count) of \(rows.count) Gemini extensions enabled locally. Use /extensions in Gemini CLI to manage them.")
        case "mcp":
            var servers = [String: Row]()
            let excluded = Set(configs.flatMap { ($0.0["mcp"] as? Object)?["excluded"] as? [String] ?? [] })
            func add(_ config: Object, _ scope: String, editable: Bool) {
                for (name, value) in config["mcpServers"] as? [String: Object] ?? [:] {
                    let transport = value["httpUrl"] != nil ? "HTTP" : value["url"] != nil ? "SSE" : "stdio"
                    servers[name] = Row(name: name, detail: transport, note: scope, state: excluded.contains(name) ? "off" : "on",
                                        actions: editable ? ["remove"] : [], arg: scope)
                }
            }
            for ext in enabled { add(ext.manifest, ext.name, editable: false) }
            for (config, scope) in configs { add(config, scope, editable: true) }
            rows = servers.keys.sorted().compactMap { servers[$0] }
            return overview("MCP servers", "\(rows.count) configured for Gemini. Restart the session after changes. Check connections with /mcp in Gemini CLI.", form: "gemini-mcp")
        case "skills", "agents":
            let isSkill = kind == "skills"
            var roots = [(project + "/.gemini", "project"), (user, "user")]
            if isSkill {
                roots.insert((project + "/.agents", "project"), at: 0)
                roots.insert((home.deletingLastPathComponent().path + "/.agents", "user"), at: 2)
            }
            roots += enabled.map { ($0.path, $0.name) }
            let disabled = Set(configs.flatMap { ($0.0["skills"] as? Object)?["disabled"] as? [String] ?? [] })
            var seen = Set<String>()
            for (root, scope) in roots {
                let parent = root + "/" + kind
                for file in children(parent) where isSkill || file.hasSuffix(".md") {
                    let path = parent + "/" + file + (isSkill ? "/SKILL.md" : "")
                    guard FileManager.default.fileExists(atPath: path) else { continue }
                    let name = frontmatter(path, key: "name") ?? (isSkill ? file : String(file.dropLast(3)))
                    guard seen.insert(name).inserted else { continue }
                    rows.append(Row(name: name, detail: frontmatter(path, key: "description") ?? "", note: scope,
                                    state: isSkill && disabled.contains(name) ? "off" : "on"))
                }
            }
            return overview(isSkill ? "Skills" : "Agents", isSkill ? "Choose a skill to request it in your prompt. Gemini decides when to activate it." : "Custom Gemini agents found locally.")
        case "hooks":
            let sources = configs + enabled.map { (json($0.path + "/hooks/hooks.json") ?? [:], $0.name) }
            for (config, scope) in sources {
                let hooks = config["hooks"] as? Object ?? [:]
                for event in hooks.keys.sorted() {
                    for group in hooks[event] as? [Object] ?? [] {
                        for hook in group["hooks"] as? [Object] ?? [] {
                            rows.append(Row(name: hook["name"] as? String ?? event, detail: event, note: scope))
                        }
                    }
                }
            }
            return overview("Hooks", "Gemini CLI applies trust and hook settings when the session starts.")
        default: return nil
        }
    }
}
