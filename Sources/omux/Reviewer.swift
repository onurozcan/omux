import Foundation
import OmuxCore

/// Runs Claude Code or Codex once, without a terminal, to look at a folder: it can read and
/// nothing else, prints its answer and is gone.
enum Reviewer {
    struct Reply {
        var ok: Bool
        var text: String
    }

    /// `quick` is for a few words about what stands in the prompt: a small model, nothing to read,
    /// and no conversation left behind in the folder.
    static func arguments(for reviewer: SessionProvider, quick: Bool = false) -> [String] {
        switch (reviewer, quick) {
        case (.claude, false): ["claude", "-p", "--tools", "Read,Grep,Glob", "--permission-mode", "dontAsk"]
        case (.claude, true): ["claude", "-p", "--tools", "", "--permission-mode", "dontAsk", "--model", "haiku",
                               "--no-session-persistence", "--strict-mcp-config", "--disable-slash-commands"]
        case (_, false): ["codex", "exec", "--sandbox", "read-only", "-"]
        case (_, true): ["codex", "exec", "--sandbox", "read-only", "--ephemeral", "-c", "model_reasoning_effort=low", "-"]
        }
    }

    static func run(_ prompt: String, with reviewer: SessionProvider, in folder: String, searchPath: String = ShellPath.absolute,
                    timeout: TimeInterval = 1200, quick: Bool = false, began: (@Sendable (Process) -> Void)? = nil) -> Reply {
        guard prompt.utf8.count < 120000, !prompt.utf8.contains(0) else {
            return Reply(ok: false, text: "The changes are too large for one review, or contain a NUL character.")
        }
        let process = Process()
        process.currentDirectoryURL = URL(fileURLWithPath: folder)
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = arguments(for: reviewer, quick: quick)
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchPath
        env.removeValue(forKey: "CLAUDECODE")
        process.environment = env
        let pipe = Pipe()
        defer { try? pipe.fileHandleForReading.close() }
        process.standardInput = pipe.fileHandleForReading
        DispatchQueue.global().async {
            try? pipe.fileHandleForWriting.write(contentsOf: Data(prompt.utf8))
            try? pipe.fileHandleForWriting.close()
        }
        began?(process)
        let result = ChildProcess.run(process, timeout: timeout)
        let out = String(decoding: result.out.suffix(80000), as: UTF8.self)
        let ok = result.status == 0 && !out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let error = String(decoding: result.err.suffix(4000), as: UTF8.self)
        return Reply(ok: ok, text: ok ? out : failure(status: result.status, error: error, out: out))
    }

    /// A failed run's text: the exit status with what the command said last, a blank line, then
    /// all it printed. The reason goes first because a CLI prints it last: Codex echoes the prompt
    /// and logs its start-up before "ERROR: You've hit your usage limit", and only the echo showed.
    static func failure(status: Int32, error: String, out: String) -> String {
        func lines(_ text: String) -> [String] {
            text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        let said = lines(error)
        let named = said.last { $0.range(of: #"^(error|fatal)\b"#, options: [.regularExpression, .caseInsensitive]) != nil }
        let reason = status == 0 ? "the command printed no result" : named ?? lines(out).last ?? said.last
        return "Exit \(status)" + (reason.map { ": " + $0.prefix(300) } ?? "") + "\n\n" + error + "\n" + out
    }
}
