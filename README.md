<h1 align="center">omux</h1>

<h3 align="center">Many agents. One workspace.</h3>

<p align="center">
  <a href="https://omux.app/">Website</a> ·
  <a href="https://omux.app/#tour">Try the interactive demo</a> ·
  <a href="docs/workflows.md">Explore workflows</a>
</p>

<p align="center">
  <a href="https://github.com/onurozcan/omux/releases/latest"><img src="https://img.shields.io/github/v/release/onurozcan/omux" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-blue" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Apple%20Silicon-native-black" alt="Apple Silicon">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/onurozcan/omux" alt="MIT licence"></a>
</p>

Run [Claude Code](https://claude.com/claude-code), [Codex](https://developers.openai.com/codex/cli) and [Gemini CLI](https://github.com/google-gemini/gemini-cli) side by side on your Mac. Plan workflows, approve commands and review changes in one native app.

![An omux project with a conversation and the Changes inspector](site/shots/workspace-review.png)

<table>
<tr>
<td width="50%"><img src="site/shots/workspace-projects.png" alt="Projects and sessions in the expanded rail"><br><sub>Switch projects and find sessions that need you.</sub></td>
<td width="50%"><img src="site/shots/workspace-split.png" alt="Two sessions with a shared composer"><br><sub>Work in split panes and choose which session gets your message.</sub></td>
</tr>
</table>

[**Download the latest release**](https://github.com/onurozcan/omux/releases/latest) · signed and notarized · Apple Silicon, macOS 14+

---

## Why omux

Open a project and give Claude Code a bug report. Have Codex try a fix in its own worktree while Gemini drafts regression tests. You can follow each conversation separately and review the changes before merging.

- **Workspace, Inbox and Agents.** Rearrange your workspace, see pending decisions in one queue and open a background agent from its parent session.
- **Plan on Canvas, track on Board.** Connect tasks, pass results between steps and pause for review. Try a [workflow template](docs/workflows.md#creative-workflows) or build your own. Tasks start in Backlog. Queuing a task authorizes a run.
- **Answer without switching.** Claude Code permissions and Codex approvals have Allow and Deny buttons right on the session, and questions show their choices as a card above the message box. A notification takes you to the session that needs you.
- **Pick up where you left off.** Press ⇧⌘F to search conversation text across projects, or ⇧⌘O to reopen a recent conversation.
- **On your Mac or on another machine.** A project can run on a machine you reach with ssh; its sessions keep going when the Mac sleeps or omux quits.
- **Parallel work that stays apart.** A worktree session gets its own branch and folder. The pull request's checks and reviews appear next to it, and failing checks go to the agent in one click.
- **Review before you merge.** Read the diff, leave notes on lines, send them to the agent as one message.
- **Native and small.** SwiftUI and SwiftTerm, a small download, no telemetry.

---

## Features

| Feature | What it does |
| --- | --- |
| **Projects and sessions** | Pin projects, choose a default agent and switch between the current project’s sessions, notes and workflows. |
| **Project notes** | Type in Notes to save `notes-omux.md` in the project folder. Turn selected text into a task or plan. |
| **Shared MCP** | Grant a server to specific local projects and agents in Settings. Restart the affected sessions to apply changes. |
| **Workflows** | Connect tasks on Canvas, drag cards on the Board, and add approval steps. [Getting started](docs/workflows.md) |
| **Remote machines** | Edit Project › Machine, or File › New Remote Project… (⌃⌘N): sessions run on a machine you reach with ssh and survive the Mac sleeping or omux quitting. omux installs itself there over the same connection. Files, Changes, the transcript and Codex work as they do locally. Linux on Intel and ARM. |
| **Conversations that resume** | omux keeps the session IDs for Claude Code and local Gemini sessions and the thread ID for Codex. |
| **Live status** | Working, needs you or done, per session. The Dock badge counts sessions waiting on you, and a notification brings you to the right one. |
| **Allow or deny from the sidebar** | Claude Code tool permissions and Codex approvals answered without switching sessions. Deny lets you tell the agent what to do instead. |
| **Panes** | Sessions of a project arranged in the window: a shell beside or below from a session's menu (⌘D, ⇧⌘D), or drag from the sidebar onto an edge; resize, move, maximize, and ⌥⌘ with an arrow to go to the next pane. One message box under them all writes to the active pane. One arrangement per project, saved. |
| **The `omux` command** | Programs in a session can list the project's sessions, read their screens, and start sessions of their own to send text to. Scoped to the project, children only, every action shown as a banner. [docs/cli.md](docs/cli.md) |
| **Subagents** | Every subagent of Claude Code or Codex listed with its current tool. Click one to read its transcript. |
| **Project defaults** | Each project can choose Terminal or Transcript for its sessions, and the model and effort new sessions start with. A project can also start Claude Code without permission prompts (`--dangerously-skip-permissions`), off by default. |
| **Worktree sessions** (⌥⌘T) | A session on its own branch and folder, so parallel agents never touch each other's files. A per-project setup command runs first, like `cp "$OMUX_REPO/.env" . && npm install`. |
| **Pull request status** | With the [GitHub CLI](https://cli.github.com): checks, reviews and merges next to the session. Failing checks' logs sent to the agent in one click. Merged pull requests offer to clean up the worktree. |
| **Changes** (⌥⌘2) | The session's diff against its base branch. Click a line to leave a note, then send all notes to the agent in one message. |
| **Files** (⌥⌘1) | The session's folder, with previews of code, Markdown, images, PDFs and anything Quick Look shows. Text files open in a small editor with syntax colors: make a change, ⌘S saves. ⌘-click a path in the terminal to open it. |
| **Transcript view** | Settings › Sessions shows every session as chat instead of the terminal. Each request, its work and its answer are one card, with the steps, the time and the files changed at its foot; older turns fold to a line. Questions, permissions and plans are cards above the message box, and prompts sent while the agent works wait on a shelf on top of it. Read from Claude Code's transcript file or Codex's thread; the terminal keeps running underneath, and the eye in the header shows it. |
| **Browser** (⌥⌘3) | A web view per session that opens the local server the session prints. Pick an element to send its HTML, styles and a screenshot to the prompt. |
| **Images and files in the prompt** | Paste an image or drop files onto the terminal, and the agent gets their paths as attachments. |
| **Recent conversations** (⇧⌘O) | Reopen Claude Code, Codex and local Gemini conversations as sessions. |
| **Usage limits** | The selected provider's plan limits at the bottom of the sidebar. |
| **Open folders from anywhere** | Finder's "Open in omux", a folder dropped on the Dock icon, or `open -a omux <folder>`. |
| **The rest** | Notifications with the macOS sound of your choice, themes, terminal fonts, a quick switcher (⌘K), signed automatic updates. |

Details for every row are in [docs/features.md](docs/features.md). Codex sessions have [their own page](docs/codex.md).

---

## Install

Download `omux-<version>.dmg` from the [latest release](https://github.com/onurozcan/omux/releases/latest), open it and drag omux to Applications. The app is signed with a Developer ID and notarized, so it opens without a warning.

You can also choose one of these commands in Terminal.

| Method | Command |
| --- | --- |
| [Homebrew](https://github.com/onurozcan/homebrew-tap) | `brew install --cask onurozcan/tap/omux` |
| [Shell installer](site/install) | `curl -fsSL https://omux.app/install \| sh` |
| [Bun](https://www.npmjs.com/package/@oozn/omux) | `bunx @oozn/omux` |
| [npm](https://www.npmjs.com/package/@oozn/omux) | `npx @oozn/omux` |

If Homebrew asks for trust, review the [cask](https://github.com/onurozcan/homebrew-tap/blob/main/Casks/omux.rb) and use `brew trust --cask onurozcan/tap/omux` to trust that package. The [shell, Bun and npm installers](docs/install.md) check the downloaded archive and app signature and leave existing copies in place.

To build from source and install into `/Applications`, run

```sh
./build.sh
open /Applications/omux.app
```

Beta builds, distribution builds and tests are in [docs/building.md](docs/building.md).

### Requirements

- A Mac with Apple Silicon running macOS 14 or later
- [Claude Code](https://claude.com/claude-code) installed as `claude` for Claude sessions. Plain shell sessions work without it.
- Codex CLI 0.165.0 or later installed as `codex` for Codex sessions
- [Gemini CLI](https://github.com/google-gemini/gemini-cli) installed as `gemini` with ACP support for local Gemini chats
- To build from source: Swift 6.2 or later (Xcode 26 or the Command Line Tools)

---

## Keyboard shortcuts

| Action | Shortcut |
| --- | --- |
| New session / new shell / new project | ⌘T / ⇧⌘T / ⇧⌘N |
| New session in a worktree | ⌥⌘T |
| Open folder / recent conversation | ⌘O / ⇧⌘O |
| Close session | ⌘W |
| Rename / edit session | ⌘R / ⌘I |
| Restart session | ⇧⌘R |
| Interrupt (Ctrl-C) | ⇧⌘. |
| Clear terminal and its scrollback | ⇧⌘K |
| Delete to line start / line start / line end (terminal) | ⌘⌫ / ⌘← / ⌘→ |
| Find in terminal / next / previous | ⌘F / ⌘G / ⇧⌘G |
| Start or continue the session | ⇧⌘↩ |
| Find a project, session or workflow | ⌘K |
| Search conversation text | ⇧⌘F |
| Switch between recent sessions | Ctrl+Tab / Ctrl+Shift+Tab |
| Next / previous session | ⇧⌘] / ⇧⌘[ |
| Session 1–9 in the current project | ⌘1 … ⌘9 |
| New shell to the right / below | ⌘D / ⇧⌘D |
| Pane to the left / right / above / below | ⌥⌘← / ⌥⌘→ / ⌥⌘↑ / ⌥⌘↓ |
| Right panel / Files / Changes / Browser | ⌥⌘F / ⌥⌘1 / ⌥⌘2 / ⌥⌘3 |
| Terminal font bigger / smaller / default | ⌘+ or ⌘= / ⌘− / ⌘0 |

---

## Privacy

The omux app has no telemetry. Provider CLIs, workflow tasks and MCP servers use the accounts, permissions and services you configure. omux can also check for updates, display usage limits, fetch pull request status and connect to your SSH hosts.

Read [Privacy](docs/privacy.md) for details on network connections, project files and local history.

---

## Contributing

Pull requests are welcome. The [changelog](CHANGELOG.md) lists what changed in each version, with its pull request.

omux is an independent project and is not affiliated with or endorsed by Anthropic or OpenAI. Claude and Claude Code are trademarks of Anthropic.

## License

[MIT](LICENSE)
