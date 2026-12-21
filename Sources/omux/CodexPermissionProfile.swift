import Foundation

/// A permissions request takes a scoped profile, not a command decision.
/// Retain the original, validated grants so a reply cannot broaden their scope.
struct CodexPermissionProfile: Hashable {
    let detail: String
    private let grants: Data

    init?(_ value: Any?) {
        guard let raw = value as? [String: Any] else { return nil }
        let profile = raw.filter { !($0.value is NSNull) }
        guard profile.keys.allSatisfy({ ["network", "fileSystem"].contains($0) }) else { return nil }
        var lines = [String]()
        if let network = profile["network"] {
            guard let options = network as? [String: Any], options.count == 1,
                  let enabled = options["enabled"] as? NSNumber, CFGetTypeID(enabled) == CFBooleanGetTypeID(),
                  enabled.boolValue else { return nil }
            lines.append("Network access")
        }
        if let files = profile["fileSystem"] {
            guard let fields = files as? [String: Any],
                  fields.keys.allSatisfy({ ["read", "write", "entries", "globScanMaxDepth"].contains($0) }) else { return nil }
            for key in ["read", "write"] {
                guard let raw = fields[key], !(raw is NSNull) else { continue }
                guard let paths = raw as? [String], paths.allSatisfy({ !$0.isEmpty }) else { return nil }
                lines += paths.map { key.capitalized + " " + String(reflecting: $0) }
            }
            if let list = fields["entries"], !(list is NSNull) {
                guard let entries = list as? [[String: Any]] else { return nil }
                for entry in entries {
                    guard entry.count == 2, let access = entry["access"] as? String,
                          ["read", "write", "deny"].contains(access),
                          let target = entry["path"] as? [String: Any], target.count == 2,
                          let label = Self.path(target) else { return nil }
                    let line = access.capitalized + " " + label
                    if !lines.contains(line) { lines.append(line) }
                }
            }
            if let depth = fields["globScanMaxDepth"], !(depth is NSNull) {
                guard let n = depth as? Int, n >= 0 else { return nil }
                lines.append("Glob depth \(n)")
            }
        }
        guard !lines.isEmpty, let data = try? JSONSerialization.data(withJSONObject: profile, options: [.sortedKeys]) else { return nil }
        grants = data
        detail = lines.joined(separator: "\n")
    }

    private static func path(_ target: [String: Any]) -> String? {
        switch target["type"] as? String {
        case "path": return (target["path"] as? String).map { String(reflecting: $0) }
        case "glob_pattern": return (target["pattern"] as? String).map { "pattern " + String(reflecting: $0) }
        case "special":
            guard let value = target["value"] as? [String: Any], let kind = value["kind"] as? String,
                  let name = ["root": "filesystem root", "project_roots": "project roots", "minimal": "minimal system paths",
                              "tmpdir": "$TMPDIR", "slash_tmp": "/tmp"][kind],
                  value.keys.allSatisfy({ $0 == "kind" || $0 == "subpath" }) else { return nil }
            if let subpath = value["subpath"], !(subpath is NSNull) {
                guard let path = subpath as? String else { return nil }
                return name + " / " + String(reflecting: path)
            }
            return name
        default: return nil
        }
    }

    static let additional = [(id: "strict", title: "This turn with strict review"),
                             (id: "session", title: "Allow for this session")]

    func result(_ choice: PermissionChoice) -> [String: Any]? {
        if choice == .deny { return ["permissions": [String: Any](), "scope": "turn"] }
        guard let permissions = try? JSONSerialization.jsonObject(with: grants) else { return nil }
        switch choice {
        case .allow: return ["permissions": permissions, "scope": "turn"]
        case .other("strict"): return ["permissions": permissions, "scope": "turn", "strictAutoReview": true]
        case .other("session"): return ["permissions": permissions, "scope": "session"]
        default: return nil
        }
    }
}
