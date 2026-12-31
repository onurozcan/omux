import Foundation
import OmuxCLIProtocol

/// `omux hook <Event>`, run by Claude Code. It must never get in Claude Code's way: whatever
/// goes wrong, it prints nothing and succeeds, and Claude Code carries on as without omux.
enum HookCommand {
    static func run(_ event: String) -> Never {
        signal(SIGPIPE, SIG_IGN)
        let input = FileHandle.standardInput.readDataToEndOfFile()
        guard let path = env["OMUX_SOCKET"], let token = env["OMUX_TOKEN"], let id = env["OMUX_TAB_ID"],
              var request = ClaudeHook.request(event: event, input: input, folder: env["CLAUDE_PROJECT_DIR"]) else { exit(0) }
        request.token = token
        request.from = id
        let asks = ClaudeHook.awaited.contains(event)
        // Claude Code shows a reply only after the hook has seen it, so the wait is short. The
        // first event may take longer: omux checks its own signature then.
        let patience: Int32 = asks ? -1 : event == "SessionStart" ? 4000 : 400
        guard let response = try? checkedExchange(request, socketPath: path, patience: patience, staysOpen: asks),
              asks, response.ok, let decision = response.result,
              let output = event == ClaudeHook.formAnswer ? ClaudeHook.formOutput(for: decision) : ClaudeHook.output(for: decision, input: input) else { exit(0) }
        FileHandle.standardOutput.write(output)
        exit(0)
    }
}
