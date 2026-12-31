import Foundation

/// The PATH the user's interactive shell has, for the `codex` and `claude` omux runs itself:
/// launched from the Dock, omux gets the system's PATH, and tools installed by nvm, volta or a
/// line in .zshrc aren't on it. Read once from `$SHELL -ilc`, with the inherited PATH and the
/// usual tool folders added, so a slow or silent dotfile still leaves a working PATH.
public enum ShellPath {
    nonisolated(unsafe) private static var cached: String?
    private static let lock = NSLock()

    /// Blocks on the first call for as long as the shell takes to start; call it off the main thread.
    public static var current: String {
        lock.lock(); defer { lock.unlock() }
        if let cached { return cached }
        let value = resolve()
        cached = value
        return value
    }

    /// `current` for a program started in a repository: without relative folders such as
    /// `./node_modules/.bin`, which would be the repository's own.
    public static var absolute: String { absolute(current) }
    static func absolute(_ path: String) -> String {
        path.split(separator: ":").filter { $0.hasPrefix("/") }.joined(separator: ":")
    }

    /// Where the user's shell finds a command, nil when it isn't installed. Blocks as `current` does.
    public static func find(_ command: String, on path: String = absolute) -> String? {
        path.split(separator: ":").lazy.map { "\($0)/\(command)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    public static func load() async -> String {
        await Task.detached(priority: .userInitiated) { current }.value
    }

    /// Reads the shell's PATH ahead of the first Codex start.
    public static func warmUp() {
        Task.detached(priority: .utility) { _ = current }
    }

    private static func resolve() -> String {
        let home = NSHomeDirectory(), inherited = ProcessInfo.processInfo.environment["PATH"]
        var dirs = (readShellPath() ?? "").split(separator: ":").map(String.init)
        dirs += (inherited ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
        dirs += ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.volta/bin", "\(home)/.bun/bin", "\(home)/.npm-global/bin", "\(home)/.cargo/bin"]
        let node = "\(home)/.nvm/versions/node"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: node) {
            dirs += versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { "\(node)/\($0)/bin" }
        }
        return Self.joined(dirs)
    }

    /// The folders in order, each once, empty ones dropped.
    public static func joined(_ dirs: [String]) -> String {
        var seen: Set<String> = []
        return dirs.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: ":")
    }

    private static func readShellPath() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
        process.arguments = ["-ilc", "printf '\\n%s' \"$PATH\""]
        process.standardInput = FileHandle.nullDevice
        let result = ChildProcess.run(process, timeout: 8)
        // Dotfiles may print first; the PATH is the last line.
        let text = String(decoding: result.out, as: UTF8.self)
        guard result.status == 0, let last = text.split(separator: "\n").last?.trimmingCharacters(in: .whitespaces), last.contains("/") else { return nil }
        return last
    }
}
