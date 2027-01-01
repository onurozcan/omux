# Privacy

omux has no telemetry. Its integrations use these network paths:

- **Usage limits.** To show your plan limits, omux reads Claude Code's login from the macOS Keychain (the `Claude Code-credentials` item, via `/usr/bin/security`) and sends it to `https://api.anthropic.com/api/oauth/usage`, the same endpoint Claude Code's `/usage` command uses. The token is never written to disk or logged. This endpoint is undocumented and may change or stop working at any time.
- **Pull request status.** If `gh` is installed, omux runs `gh pr view` for each worktree session's branch about once a minute and when you switch back to omux. Sending failing checks to a session runs `gh run view --log-failed` for those checks. gh uses its own login; omux never reads or stores your GitHub token.
- **Updates.** About once a day, omux fetches `https://omux.app/appcast.xml` to see whether a newer version exists, and downloads the update from GitHub only when you accept it. Nothing about you or your machine is sent.
- **Shared MCP.** You choose which local projects and agents receive access to a server. Enabled servers may run local commands or connect to external services. Use the [Shared MCP guide](sessions.md#shared-mcp-servers) to review grants, authentication and restarts.
- **Gemini.** omux starts the local Gemini CLI and communicates over its input and output pipes. The CLI connects to the services you configure.
- **Codex.** omux communicates with its owned Codex app-servers over authenticated loopback WebSockets. Codex itself connects to the model provider, tools, and services configured in your Codex settings. Usage is requested through `account/rateLimits/read`; accounts without supported plan limits display an unavailable message. omux starts its app-servers with analytics disabled.
- **iPhone.** omux listens for [your iPhone](ios.md) only while a code is on show in **Settings › Phone** or a phone is connected there, and only in your own network. There it can be found with Bonjour, under a number made from its key. If you enter [a server of your own](phone-server.md), omux keeps a connection to that address too. Your phone and your Mac encrypt for each other what they send, so nothing between them can read it.

Local files omux touches:

- `~/Library/Application Support/omux/workspace.json`: your projects and sessions (plus a `.bak` copy).
- `~/.claude/projects`: read to list recent conversations, to check whether a session's conversation exists, and to show a running session's subagents and their transcripts.
- `~/Library/Application Support/omux/Home.json` and `Notes/home.md` beside it: the last words of your sessions as Home shows them, and your general notes.
- `~/Library/Application Support/omux/Phone/Phones.json`: the phones you connected, with their names and public keys and when each was last there, and the address of your own server. It is signed with a key from the macOS Keychain, so a phone added from outside omux isn't let in.
- Project icons are copies kept in `~/Library/Application Support/omux/project-icons`. **Get icon** beside Website in Edit Project… fetches the home page and icon of the website you typed, when you press it; no other site is contacted and nothing about you or the project is sent.
- Worktree sessions run `git` in your repository, and creating a pull request runs `git push` through your login shell. Nothing else is pushed or committed unless you confirm it.
- The wand in the commit card gives the ticked changes, your last request and the latest commit titles to Claude Code or Codex, which sends them to its own service. Without it, the title is made on this Mac.
- Going back to a message writes a copy of the conversation, up to that message, beside the original in `~/.claude/projects`, or has Codex make one. The original isn't changed. Files the agent added since go to the Trash.
- Elements picked in the browser are saved under your temporary folder (`omux-picks`) so Claude can read them.
- Settings are stored in the standard macOS preferences.

## Conversation search in omux

Typing a query searches messages already loaded in omux and files in the providers’ local history folders. These include `~/.claude/projects`, the `sessions` and `archived_sessions` folders under `CODEX_HOME` (normally `~/.codex`), and the chat folders listed in Gemini’s `.gemini/projects.json`. Remote sessions contribute only messages already loaded on this Mac.

Search runs locally. It sends no query or result to a provider. Omux holds up to 32 MiB of extracted message data in a temporary cache and clears it after a minute without a search. It writes no search index to disk. Opening a saved result uses that provider’s usual session resume process.
