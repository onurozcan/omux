<h1 align="center">omux</h1>

<h3 align="center">Many agents. One workspace.</h3>

<p align="center">
  <a href="https://omux.app/">Website</a> ·
  <a href="https://omux.app/#tour">Try the interactive demo</a> ·
  <a href="docs/features.md">Features</a>
</p>

<p align="center">
  <a href="https://github.com/onurozcan/omux/releases/latest"><img src="https://img.shields.io/github/v/release/onurozcan/omux" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-blue" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Apple%20Silicon-native-black" alt="Apple Silicon">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/onurozcan/omux" alt="MIT licence"></a>
</p>

Run [Claude Code](https://claude.com/claude-code), [Codex](https://developers.openai.com/codex/cli) and [Gemini CLI](https://github.com/google-gemini/gemini-cli) side by side on your Mac. Answer them, review what they changed and start the next task, all in one native app.

![omux with three projects on the left, a conversation with Claude Code in the middle and the changes it made on the right](site/shots/chat@2x.webp)

![Home: what each session last said, a question with two choices, a command to allow, and a list of tasks and notes](site/shots/home@2x.webp)

[**Download the latest release**](https://github.com/onurozcan/omux/releases/latest) · signed and notarized · Apple Silicon, macOS 14+

This page describes the next release. What it adds to the one you can download today is under [Unreleased](CHANGELOG.md#unreleased) in the changelog.

---

## Why omux

Open a project and give Claude Code a bug report. Have Codex try a fix in its own worktree while Gemini drafts regression tests. You can follow each conversation separately and review the changes before merging.

- **See who needs you.** Each session shows whether it works, waits for you or is done. One shortcut goes to the next one waiting, and background agents open from their parent session.
- **Answer without switching.** Review permission choices from Claude Code, Codex and Gemini on Home, in the sidebar, above the message box, from the menu bar or on the notification itself.
- **Take a wrong turn back.** Go back to before any message you wrote: the chat, the files, or both.
- **Pick up where you left off.** Press ⇧⌘F to search conversation text across projects, or ⇧⌘O to reopen a recent conversation.
- **On your Mac or on another machine.** A project can run on a machine you reach with ssh; its sessions keep going when the Mac sleeps or omux quits.
- **Parallel work that stays apart.** A worktree session gets its own branch and folder. The pull request's checks and reviews appear next to it, and failing checks go to the agent in one click.
- **Review before you merge.** Read the diff, leave notes on lines, send them to the agent as one message.
- **Native and small.** SwiftUI and SwiftTerm, a small download, no telemetry.

---

## Features

| Feature | What it does |
| --- | --- |
| **Projects and sessions** | Pin projects, choose a default agent and switch between the current project’s sessions and notes. |
| **Home** (⇧⌘H) | All sessions in one conversation: answer whoever needs you, reply, start new work, and keep tasks and general notes. |
| **Project notes** | Type in Notes to save `notes-omux.md` in the project folder. Add selected text to your next prompt. |
| **Shared MCP** | Grant a server to specific local projects and agents in Settings. Restart the affected sessions to apply changes. |
| **Remote machines** | Edit Project › Machine, or File › New Remote Project… (⌃⌘N): sessions run on a machine you reach with ssh and survive the Mac sleeping or omux quitting. omux installs itself there over the same connection. Files, Changes, the transcript and Codex work as they do locally. Linux on Intel and ARM. |
| **Conversations that resume** | omux keeps the session IDs for Claude Code and local Gemini sessions and the thread ID for Codex. |
| **Live status** | Working, needs you or done, per session, with a line that says what its agent is doing, what it asks or what it did last. The Dock badge counts sessions waiting on you, and a notification brings you to the right one. |
| **Allow or deny from the sidebar** | Choose Review beside a session to see the request and the permission scopes the agent offers. |
| **Menu bar** | The number beside omux's mark is how many sessions wait for you. Click it to answer them, or to start something, from any app. |
| **iPhone** | See your sessions, answer what they ask and start new ones from your phone: at home directly, elsewhere through a server of your own. The app isn't in the App Store yet, so for now you build it yourself. [docs/ios.md](docs/ios.md) |
| **Go back to a message** | ↶ under each of your messages takes the chat, the files or both back to before it, with Undo. **Messages** (⌥⌘6) lists everything you wrote. |
| **Commit from the chat** | **Commit…** under an answer has the session's files ticked and a title suggested. Commit on the branch or a new one, push, or go on to the pull request. |
| **Panes** | Sessions of a project arranged in the window: a shell beside or below from a session's menu (⌘D, ⇧⌘D), the session you are in with ⌥⌘S, or drag one from the sidebar onto an edge; resize, move, maximize, and ⌥⌘ with an arrow to go to the next pane. One message box under them all writes to the active pane. One arrangement per project, saved. |
| **The `omux` command** | Programs in a session can list the project's sessions, read their screens, and start sessions of their own to send text to. Scoped to the project, children only, every action shown as a banner. Before an agent opens a shell or types into one, omux shows you the text and asks. [docs/cli.md](docs/cli.md) |
| **Subagents** | Every subagent of Claude Code or Codex listed with its current tool. Click one to read its transcript. |
| **Project defaults** | Each project can choose Terminal or Chat for its sessions, and the model and effort new sessions start with. A project can also start Claude Code without permission prompts (`--dangerously-skip-permissions`), off by default. |
| **Worktree sessions** (⌥⌘T) | A session on its own branch and folder, so parallel agents never touch each other's files. A per-project setup command runs first, like `cp "$OMUX_REPO/.env" . && npm install`. |
| **Pull request status** | With the [GitHub CLI](https://cli.github.com): checks, reviews and merges next to the session. Failing checks' logs sent to the agent in one click. Merged pull requests offer to clean up the worktree. |
| **Changes** (⌥⌘2) | The session's diff against its base branch. Click a line to leave a note, then send all notes to the agent in one message. |
| **Goals** | **+ › Work Towards a Goal**: Claude Code or Codex keeps going until what you wrote is true, within a limit you set. |
| **A second opinion** | **Review with Codex** or **Review with Claude Code** in Changes: the other agent reads the changes and lists what it would fix. Send what you agree with to the session. |
| **Try with Claude and Codex** | Both get the same task in their own worktrees, side by side. Keep the one you like. |
| **omux tools for agents** | Off by default, per project: agents can open local pages, show files, notify you, use the notes and work with the project’s other sessions. [docs/cli.md](docs/cli.md#tools-for-the-agents-in-a-project) |
| **Files** (⌥⌘1) | The project folder of the session, with previews of code, images, PDFs and anything Quick Look shows. Markdown opens as a page to read, with tables, pictures and links that open the file they name. Text files open in a small editor with syntax colors: make a change, ⌘S saves. ⌘-click a path in the terminal to open it. |
| **Chat** | Settings › Sessions shows every session as chat instead of the terminal. Your messages are bubbles and the answers plain text under the agent's name; the steps open from the time it worked, and the files changed stand under the answer. Older messages wait behind one line. Questions, permissions and plans show above the message box, and prompts sent while the agent works wait on a shelf on top of it. Read from Claude Code's transcript file or Codex's thread; the terminal keeps running underneath, and **Terminal** in the header shows it. |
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
| Find in terminal or conversation / next / previous | ⌘F / ⌘G / ⇧⌘G |
| Start or continue the session | ⇧⌘↩ |
| Find a project, session or notes | ⌘K |
| Next session waiting for you / send and go there | ⌥⇧⌘] / ⇧⌘↩ |
| Search conversation text | ⇧⌘F |
| Switch between recent sessions | Ctrl+Tab / Ctrl+Shift+Tab |
| Next / previous session | ⇧⌘] / ⇧⌘[ |
| Session 1–9 of the current project, in the order of the list | ⌘1 … ⌘9 |
| New shell to the right / below | ⌘D / ⇧⌘D |
| Show in panes / remove from panes | ⌥⌘S |
| Pane to the left / right / above / below | ⌥⌘← / ⌥⌘→ / ⌥⌘↑ / ⌥⌘↓ |
| Right panel / Files / Changes / Browser | ⌥⌘F / ⌥⌘1 / ⌥⌘2 / ⌥⌘3 |
| Reload the page in the Browser while it has the keyboard / without the cache | ⌘R / ⇧⌘R |
| Chat or terminal text bigger / smaller / default | ⌘+ or ⌘= / ⌘− / ⌘0 |

---

## Privacy

The omux app has no telemetry. Provider CLIs and MCP servers use the accounts, permissions and services you configure. omux can also check for updates, display usage limits, fetch pull request status and connect to your SSH hosts.

Read [Privacy](docs/privacy.md) for details on network connections, project files and local history.

---

## Contributing

Pull requests are welcome. The [changelog](CHANGELOG.md) lists what changed in each version, with its pull request.

omux is an independent project and is not affiliated with or endorsed by Anthropic or OpenAI. Claude and Claude Code are trademarks of Anthropic.

## License

[MIT](LICENSE)
