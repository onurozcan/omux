import Foundation

/// Where Claude Code keeps a project's conversations.
public enum ClaudePaths {
    /// Claude Code's folder name for a project: its path with everything but ASCII letters
    /// and digits turned into "-".
    public static func projectFolder(for directory: String) -> String {
        var path = (directory as NSString).expandingTildeInPath
        // Without a trailing slash or doubled ones, as Claude Code sees the folder it runs in.
        path = "/" + path.split(separator: "/").joined(separator: "/")
        return String(path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
    }

    /// ~/.claude/projects/<project> on this machine for a session's working folder.
    public static func projectURL(for directory: String) -> URL {
        URL(fileURLWithPath: projects() + "/" + projectFolder(for: directory))
    }

    /// The folder with every project's conversations. `config` is where Claude Code keeps everything
    /// when that isn't ~/.claude: CLAUDE_CONFIG_DIR, as for a second account.
    public static func projects(config: String? = nil) -> String {
        (config ?? NSHomeDirectory() + "/.claude") + "/projects"
    }

    /// That folder, by the path Claude Code gives for a conversation; nil for ~/.claude.
    public static func config(of transcript: String) -> String? {
        let projects = URL(fileURLWithPath: (transcript as NSString).expandingTildeInPath).deletingLastPathComponent().deletingLastPathComponent()
        // By their paths: the address of a folder that isn't there yet, as before the first
        // conversation on a Mac, has no slash at its end and would be another one.
        guard projects.lastPathComponent == "projects",
              projects.resolvingSymlinksInPath().path != URL(fileURLWithPath: Self.projects()).resolvingSymlinksInPath().path else { return nil }
        return projects.deletingLastPathComponent().path
    }
}
