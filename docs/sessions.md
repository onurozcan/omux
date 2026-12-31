# Working with sessions

## Projects and sessions

The strip on the left holds your projects: pinned ones, then the ones you work on, then those without activity for a few days, faded. Drag a project to reorder it within its part. Right-click it and choose **Move to Idle** or **Move to Active** to move it yourself. Drop a session on a project to move it there; both have to be on the same machine. Selecting a project reopens its last active session. A project without sessions shows a start screen for its first one.

Click the project's name above its sessions to switch to another project. Use the sliders beside it to edit the project and its icon or keep project names visible. In the layout with the strip, right-click a session to pin or archive it. Archived sessions can keep running. Expand **Archived** to restore one. Press **⌘K** to jump to a project, a session or notes by name. The profile menu at the bottom of the strip contains appearance, settings and recent conversations.

## Home

The house at the top of the strip (⇧⌘H) shows all sessions as one conversation: first who needs you, then who is working and what the others said last. Answer a request there, reply to a session, or open its changes. Its number is how many sessions wait for you.

The header counts your sessions. Choose **Needs you**, **Working** or **New** to list only those, and **All** to see everything again.

Write a message for the project named in the box, and a new session starts on it. Choose another project from the chips, or type **@** to name a project or a session. Switch the box to **Task** or **Note** to keep something instead of sending it. **Start** on a task hands it to a project's agent. Notes on Home belong to no project and are saved as you type.

## Working with Claude Code, Codex or Gemini

Type `/permissions`, `/plugins`, `/skills`, `/mcp`, `/hooks` or `/agents` on its own to see what the agent has at hand, or open them from the **+** menu in the message box. Each row says how it is and has the button that helps now. Choose **Use** on a skill to insert a Claude Code `/skill`, a Codex `$skill` or a request for Gemini to use the named skill. **Show in chat** puts the list in the conversation. **Manage in terminal** opens the agent's own page.

The lists are read from the project's and your own settings, and from the agent when it is running. Remote sessions use the agent tools on the remote machine.

### When an MCP server doesn't work

| It says | What to do |
| --- | --- |
| **Needs sign-in** or **Not signed in** | Choose **Sign in** and finish in your browser. The running session then connects by itself. If no page opens, choose **Copy link**. Connectors of claude.ai are connected on claude.ai. |
| **Not connected** | The reason stands next to it. **Try again** connects once more. |
| **Token refused** | The key or token in its settings isn't valid. Remove the server and add it again with a new one. |
| **Off** | Choose **Turn on**. |
| **Off: you said no** | It comes with the project and you turned it down. **Ask again** restarts the session, which asks once more. |
| **Joins after a restart** | It was added after the session started. Choose **Restart session**. |

Codex doesn't run a new or changed hook until you trust it. It asks when it starts, and `/hooks` in its terminal shows them later.

Review tool requests in the conversation or by choosing **Review** next to a session. The card shows the available choices together. **Allow once** approves just this request. Check the scope before granting access for a turn, a session, or future requests. If omux cannot recognize a prompt, open the terminal to inspect it.

### Gemini in local projects

Choose **New Gemini Session**. omux uses the installed Gemini CLI through `gemini --acp`. If prompted, choose **Open Gemini CLI**, sign in there, return to the chat and choose **Retry**. The CLI supplies the available models, approval modes and choices for each tool request. Check the proposed command or diff before approving it. The Stop button interrupts an active turn.

Messages you send while Gemini works are queued above the message box and sent one at a time as each turn ends. Point at one to move, edit or remove it. **Send now** interrupts the turn and sends the queue. **Stop** puts queued messages back in the box. Large images are scaled down before they are sent. If one can't be attached, the conversation says so and Gemini gets its file path.

Gemini calls its plugins **Extensions**. Use `/extensions` to inspect them. The MCP card reads Gemini's own settings. Add and remove servers for your user or project, then restart the session to pick up changes. Use `/mcp` inside the CLI to check connections. Settings stay separate for each provider.

After sending a message, use **Recent Conversations** (⇧⌘O) to reopen the chat by its Gemini session ID. On SSH projects you can run `gemini` directly in the remote shell.

## Going back to a message

Point at a message you wrote and choose **↶** under it, or pick one in **Messages** (⌥⌘6). A card shows what goes back before anything happens: the files with their lines, and the commands that also ran. Choose **Chat and files**, **Files only** or **Chat only**. Your words return to the message box, so you can change them and send again. **Undo** on the card brings everything back, until you write the next message or close it. `/rewind` in a Claude Code chat opens the same list.

omux takes back the edits the agent made with its own tools. Changes made since by you, another session or another program stay: if they are in other lines, only the agent's lines go back, and if they are in the same place, the card says which file keeps its change. Files the agent added go to the Trash.

Some things don't go back:

- What a command did, such as an install, a commit or a file it wrote.
- The chat of a Gemini session. Its files do.
- Sessions on another machine, and agents you started by typing their name into a plain shell.
- Messages from before `/clear`, or to an agent the session used earlier. In a very long conversation, only the part that is shown can go back.

The agent goes on in a copy of the conversation that ends before your message; the original isn't changed. A running agent starts again for that, which ends programs it left running. Claude Code then has the permission mode it had at that point.

## Committing what a session changed

Choose **Commit…** under the last answer, at the foot of **Changes** or in the Session menu. The files this session changed are ticked, and those of other sessions or your own are listed without a tick. The title comes from what you asked for; the wand has Claude Code or Codex write one from the ticked changes. Click a file to see its changes beside the card.

Commit on the current branch or on a new one. With a remote, **Commit and open PR** pushes the new branch and opens GitHub's page for its pull request. **Push** sends a commit you already made. **Undo** takes the commit back and leaves the files as they are, until it is pushed. When a hook says no, the card shows what it said and keeps your text.

## Splits and switching sessions

Each pane has a number. The matching number in the composer shows which session will receive your input. Choose a different recipient there or select another pane. The pane menu offers a new shell to the right or below, maximize, balance and remove from panes. A removed session keeps running. **Show in Panes** (⌥⌘S) adds the session you are in to the panes, or shows it beside the one you used last. The inspector hides automatically if it would crowd a split.

| Shortcut | Action |
| --- | --- |
| Ctrl+Tab | Return to the last session. Hold Control and tap Tab to cycle through the list. |
| Ctrl+Shift+Tab | Cycle in reverse. Release Control to open the selected session or press Escape to cancel. |
| ⇧⌘Return | Send the current message and go to the next session that waits for you. Stay here if none does. |
| ⇧⌥⌘] | Go to the next waiting session without sending, approving or retrying anything. |
| ⌘K | Find a project, a session or notes by name. |
| ⇧⌘F | Search prompts and replies across projects. This also works inside Quick Switch and keeps your query. |

Switching sessions keeps chat drafts separate. Unsent shell commands in the shared composer stay in memory for the life of the session. The switcher skips archived sessions and only selects a session when you release Control. ⌘1 to ⌘9 and the next and previous session follow the order of the list and skip them too. Moving to a session never answers a permission request.

The next waiting session is the next one down the list, across projects, whose agent needs a decision from you. The search starts again at the top after the last one. When no agent asks anything, it is the next one that finished or failed since you last looked.

## Finding a conversation

Press **⇧⌘F**, or choose **Search conversation text** in Quick Switch. Each result shows the latest matching message in one conversation. Use ↑ and ↓ to select a result and Return to open it. The search shows up to 100 conversations. Narrow the query to see more specific results.

Search reads local Claude Code, Codex and Gemini history, plus messages already loaded in omux, including loaded remote sessions. It skips tool output and private reasoning. Results appear as files are scanned. The app keeps a bounded cache in memory for one minute after searching. It saves no search index on disk.

Opening a result expands the matching card when the message is in the loaded transcript. Older messages still appear as excerpts in search. Use **Show in Finder** for the original file, including archived Codex histories. A warning icon flags unreadable files and oversized records. The reader skips individual JSONL records over 4 MiB and older single-file Gemini JSON histories over 16 MiB.

## Following background agents

The **Agents** tab (⌥⌘4) lists the session's agents. Select one there, under its session in the sidebar or in the conversation to see its details. Claude Code and Codex can expose child transcripts. For Gemini, omux shows the delegation status and the result that the CLI returns to the parent. A thinking step alone does not create an agent.

## Shared MCP servers

Open **Settings → Shared MCP → Add server** or choose **Shared MCP** in the composer's MCP panel. Name the server, choose **Command** or **HTTP**, then grant access to individual agents and local projects. Enabling all local projects includes future projects.

- For a command, provide a trusted executable name or absolute path and one argument per line. The agent can start this program with your permissions. Arguments are stored as plain text, so keep secrets out of them.
- For HTTP, use HTTPS or a localhost HTTP endpoint. For bearer authentication, enter the **name** of an environment variable exported by the login shell. Omit the token itself. A server with OAuth shows **Sign in** in the session's `/mcp` list.
- Use literal commands, arguments and URLs. Omux rejects environment variable references in those fields. Importing from Claude to Codex asks for confirmation and skips servers with custom headers or environment values. Configure those directly in Codex.

Omux uses a key in the macOS Keychain to verify these settings. Unsigned or externally modified settings disable shared servers. Open **Settings → Shared MCP** to recover any readable definitions as disabled drafts. Review each command, URL and project grant before enabling it again.

New and restarted local Claude Code, Codex and Gemini sessions receive enabled servers under the prefix `omux-`. Restart affected sessions to apply edits or revoke access. These grants do not change the providers' own settings. Separately installed servers may still be available through those settings. SSH sessions and plain terminals use their own configuration.

Use **Settings → Chat & terminal** for fonts, text width, layout and density. **Sessions** contains startup preferences and Claude Code permissions. Use the Settings search field to find a page by option name.
