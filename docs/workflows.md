# Workflows in omux

## Workspace and projects

**Workspace**, **Inbox** and **HQ** stay at the top of the rail when you hide the sidebar. Open **Workspace → Agents** to see sessions across projects. The project icons scroll independently. Press **⌘K** to jump to a project, session, tool or workflow by name. The profile menu at the bottom of the rail contains appearance, settings, statistics and recent conversations.

Choose **Home** above the session list to see pending decisions first. **Ready to start** suggests up to three backlog tasks with their prerequisites met. Tasks that unblock other work come first. Select a suggestion to inspect it on the board. You choose when to queue it.

**Continue working** puts live sessions ahead of stopped ones. Home also shows workflow progress and up to three unchecked items from the beginning of your project notes. Use **New session** to start work. Open **Workflows**, **Notes** or **Activity** from the tabs under the project name. Use the sliders in the sidebar to choose which tabs appear for each project. Selecting a project reopens its last active session. If the project has no unarchived sessions, it opens Home.

**Activity** shows estimated active time, recorded sessions, reported tokens by agent and a year of daily activity. Choose **Today**, **This week**, **This month**, **Last 30 days** or **All time** for the totals. The calendar always shows the last 365 days. The project loads these statistics in the background only when you open Activity. Use the refresh button for the latest data.

Active time uses readable Claude Code, Codex and Gemini histories for this local folder. Gaps over ten minutes split a session into separate stretches. Each stretch counts for at least one minute. Simultaneous work counts once in the project total, so agent times can add up to more. Missing, oversized or unmatched logs can leave gaps. Git totals include commits reachable from local branches and HEAD, grouped by committer date. Line changes exclude merge diffs and uncommitted edits.

**Workflows** remembers the last workflow and **Board** or **Canvas** view for each project. Both views show the same tasks. Use the list menu beside the workflow name to switch workflows, create one or open **All workflows…**. In a narrow window, use **View and export** to switch views.

Drag projects within the pinned or unpinned part of the rail. Use the sliders beside the project name to show names, edit the project icon or hide individual tools. Right-click a session to pin or archive it. Archived sessions can keep running. Expand **Archived** to restore one. Use the sliders in the Workspace header to move, resize or hide widgets.

## HQ

Open **HQ** for a dedicated conversation across local projects. Choose Claude Code, Codex or Gemini and click **Connect projects…**. Each project starts **Off**. Choose **Read** to share status, conversations, notes and workflows, or **Control** to also delegate tasks and edit workflows. Click **Save access**, then **Start HQ** when you're ready.

With multiple local projects, use **Select all** to set **Off**, **Read** or **Control** in one step. When you search, **Select all matches** changes only the matching projects. Adjust individual rows before clicking **Save access**. Projects added later start **Off**.

If the Claude Code or Codex terminal closes, click **Reconnect** or send a message to start it again. While the agent starts, **Cancel** or edit the draft to stop the pending send. **Not sent** means your draft is still in the composer. If you see **Delivery unconfirmed**, open **Terminal** to check whether the agent received the message before choosing **Restore draft**. Restoring the text leaves it in the composer for you to review.

Try asking “Which projects need my attention?” The side panel shows connected projects and recent delegated prompts. Open **Access** to change permissions or review activity. **Stop HQ** ends the agent process. **Revoke all** also removes access and queued prompts. Work already sent to another session can continue. See [Coordinator tools](cli.md#coordinate-local-projects-from-one-session).

Expand **Agent permissions** under a controlled project to see each target’s mode. Select a pending prompt in **Activity** to review it. For automatic approvals and full access, choose **Allow once** or **Deny**. If Omux cannot verify the mode, check the target’s settings before requeueing. Workflow changes show a notice and identify the coordinator that made them.

## Working with Claude Code, Codex or Gemini

Write a draft in Workspace and open **Auto team**. Under **Open a session with this draft**, choose **Claude Code**, **Codex** or **Gemini**, then **Open session**. You can review your draft and the available model and permission settings before sending. In an existing terminal session, the speech bubble in the header opens the composer for that session.

Use the puzzle piece in either composer to browse local agent tools. You can also type `/permissions`, `/plugins`, `/skills`, `/mcp`, `/hooks` or `/agents` on its own. Choose **Use** on a skill to insert a Claude Code `/skill`, a Codex `$skill` or a request for Gemini to use the named skill. Use the button below the list to open the corresponding management card in chat.

Workspace reads the selected project and user configuration. A connected Codex session can also report installed plugins, available skills, MCP connections and current permissions. Opening the Claude Code MCP card in chat checks server health. Remote sessions use the agent tools on the remote machine.

Review tool requests in the conversation, in **Inbox**, or by choosing **Review** next to a session. The card shows the available choices together. **Allow once** approves just this request. Check the scope before granting access for a turn, a session, or future requests. If omux cannot recognize a prompt, use the terminal icon to inspect it.

### Gemini in local projects

Choose **New Gemini Session** or open a draft with Gemini. omux uses the installed Gemini CLI through `gemini --acp`. If prompted, choose **Open Gemini CLI**, sign in there, return to the chat and choose **Retry**. The CLI supplies the available models, approval modes and choices for each tool request. Check the proposed command or diff before approving it. The Stop button interrupts an active turn.

Gemini calls its plugins **Extensions**. Use `/extensions` to inspect them. The MCP card reads Gemini's own settings. Add and remove servers for your user or project, then restart the session to pick up changes. Use `/mcp` inside the CLI to check connections. Settings stay separate for each provider.

After sending a message, use **Recent Conversations** (⇧⌘O) to reopen the chat by its Gemini session ID. On SSH projects you can run `gemini` directly in the remote shell. Choosing Gemini in a workflow runs a separate CLI task.

## Splits and switching sessions

Each pane has a number. The matching number in the composer shows which session will receive your input. Choose a different recipient there or select another pane. The pane menu offers a new shell to the right or below, maximize, balance and remove. Removing a pane keeps the session running. The inspector hides automatically if it would crowd a split.

| Shortcut | Action |
| --- | --- |
| Ctrl+Tab | Return to the last session. Hold Control and tap Tab to cycle through the list. |
| Ctrl+Shift+Tab | Cycle in reverse. Release Control to open the selected session or press Escape to cancel. |
| ⇧⌘Return | Send the current message and move to the next Inbox item. Stay here if nothing else is waiting. |
| ⇧⌥⌘] | Go to the next Inbox item without sending, approving or retrying anything. |
| ⌘K | Find a project, session, tool or workflow by name. |
| ⇧⌘F | Search prompts and replies across projects. This also works inside Quick Switch and keeps your query. |

Switching sessions keeps chat drafts separate. Unsent shell commands in the shared composer stay in memory for the life of the session. The switcher skips archived sessions and only selects a session when you release Control. Moving to a session never answers a permission request.

Inbox navigation follows the visible order. Workflow reviews and failed tasks come first, followed by sessions waiting for a decision. Selecting a task opens its inspector. Use the arrow there to move on, or use the shortcut from any session. Navigation wraps at the end.

## Finding a conversation

Press **⇧⌘F**, or choose **Search conversation text** in Quick Switch. Each result shows the latest matching message in one conversation. Use ↑ and ↓ to select a result and Return to open it. The search shows up to 100 conversations. Narrow the query to see more specific results.

Search reads local Claude Code, Codex and Gemini history, plus messages already loaded in omux, including loaded remote sessions. It skips tool output and private reasoning. Results appear as files are scanned. The app keeps a bounded cache in memory for one minute after searching. It saves no search index on disk.

Opening a result expands the matching card when the message is in the loaded transcript. Older messages still appear as excerpts in search. Use **Show in Finder** for the original file, including archived Codex histories. A warning icon flags unreadable files and oversized records. The reader skips individual JSONL records over 4 MiB and older single-file Gemini JSON histories over 16 MiB.

## Following background agents

**Agents** puts active sessions first. Select a child under its session or on a prompt card to see its details. Claude Code and Codex can expose child transcripts. For Gemini, omux shows the delegation status and the result that the CLI returns to the parent. A thinking step alone does not create an agent.

## Shared MCP servers

Open **Settings → Shared MCP → Add server** or choose **Shared MCP** in the composer's MCP panel. Name the server, choose **Command** or **HTTP**, then grant access to individual agents and local projects. Enabling all local projects includes future projects and excludes HQ.

- For a command, provide a trusted executable name or absolute path and one argument per line. The agent can start this program with your permissions. Arguments are stored as plain text, so keep secrets out of them.
- For HTTP, use HTTPS or a localhost HTTP endpoint. For bearer authentication, enter the **name** of an environment variable exported by the login shell. Omit the token itself. OAuth sign-in remains in each provider's native tools.
- Use literal commands, arguments and URLs. Omux rejects environment variable references in those fields. Importing from Claude to Codex asks for confirmation and skips servers with custom headers or environment values. Configure those directly in Codex.

Unsigned or externally modified settings disable shared servers. Open **Settings → Shared MCP** to recover any readable definitions as disabled drafts. Review each command, URL and project grant before enabling it again.

New and restarted local Claude Code, Codex and Gemini sessions receive enabled servers under the prefix `omux-`. Restart affected sessions to apply edits or revoke access. These grants do not change the providers' own settings. Separately installed servers may still be available through those settings. SSH sessions, plain terminals and standalone workflow commands use their own configuration.

Use **Settings → Chat & terminal** for fonts, text width, cards and density. **Sessions** contains startup preferences and Claude Code permissions. Use the Settings search field to find a page by option name.

## Planning a task

Choose a local project in the Workspace composer and describe a task. **Plan task** creates an editable workflow in Backlog. The default team uses Claude to plan, Codex to implement in a new worktree and Claude to review that work. Select one provider, mention providers in order with **@**, or reuse a workflow from the team menu. File mentions insert paths in the brief.

- **/plan** stages the described task. **/review** creates a read-only Codex review by default. **/test** prepares an isolated test run. Choose **/workflow** from the Workspace suggestions to browse workflows, or from a session composer to turn a draft into a plan.
- Local project **Notes** save to `notes-omux.md` in the project folder. Send selected text or the whole note to the board as one task or a three-step plan.
- **Catch me up** shows local activity and pending decisions. **Prepare Codex briefing** puts a snapshot in Backlog so you can inspect it before queuing it.

## Creative workflows

Choose **Templates** in the project's workflow list or **New workflow…** from the list menu in the editor. Pick a starting point, replace the example brief and check the task list. **Create workflow** opens the editable plan. Its tasks stay in Backlog. To start from Workspace, use **Auto team → From a brief or template** with a draft.

- **Marketing campaign** takes an audience and offer through positioning, copy, a channel calendar, an ad and a launch review. Publishing stays manual.
- **Short drama** starts with a series bible and a season arc. Set the episode count before creating the workflow. After approval each episode gets a script, a voice track and a portrait preview. The script review pauses the batch before rendering. The continuity report covers the whole season.
- **Social calendar**, **Short film** and **Story series** cover individual posts, preproduction and chapters. **Voiceover teaser** reads the brief aloud and combines it with a title card and music. Use a short line that fits in 12 seconds to try it without an agent account.
- **From a brief** can design a custom plan. **Generate plan** sends the brief to your installed Claude Code or Codex CLI in a temporary folder and uses that account. Review the proposed steps before creating the workflow. Choosing a built-in template builds the plan locally.

Try typing “A 6-episode vertical short drama about a missing key” or “A marketing campaign for our coffee subscription” in Workspace with Auto team selected. Recognized briefs start from a matching template. Selecting a specific session, agent or saved team takes priority.

### Editing and running a production

Use **Add task** or right-click empty canvas space. Drag a connection from an output dot to the task that should receive the result. A **Writing** task saves Markdown. **Approval** pauses dependent work until a person chooses **Approve**. To request changes, leave feedback, rerun the source and queue the check again. A **Loop** repeats connected tasks for 1–100 items. **Collection** reads the batch and writes one document. Pause and retry retain completed items.

Use `{{brief}}` for the shared brief, `{{item}}` for a label like “Episode 2”, `{{index}}` and `{{total}}` for numbers, and `{{input}}` for the first connected text excerpt. A repeated task gets the matching files for its item. A shared resource like a theme track can feed every item.

The local renderer creates portrait artwork, synthesizes music, uses macOS speech and assembles portrait videos from images, narration and music. For video, install FFmpeg and make it available on your login PATH. Put `---` on its own line between captions. These clips use still images. Select **Agent tools** to use generation tools already configured in that provider’s CLI. Check the agent's permissions, costs and instructions before queuing. The agent must save a playable file in the requested format.

Open the **Asset library** from the Workflows header or the canvas. Imports are copied to `omux-assets/References` in the project. Results go into `omux-assets/Outputs`. Select a card to preview its files, attach references or open the result in Finder. Other workflows in the same project can reuse them.

## Running a workflow

Open the project's **Workflows** page or choose **Session → Workflows** for the separate manager. In the project workflow list, choose **New workflow → Feature team** to try a four-role example. Write the goal in the shared brief. Creating a team leaves it in Backlog.

- In **Canvas**, select a task and check the roles it must wait for. The graph arranges itself. Successful tasks pass their output downstream immediately unless an Approval is in the way. A failure holds dependents until you rerun the step successfully.
- In **Board**, drag a card to Queued or Working to authorize a run, or use **Queue task**. **Queue all** starts the backlog. Pause returns queued cards to Backlog. Active commands continue. A scheduled card must be queued. Missed schedules run when omux next opens.
- The runner uses installed, signed-in CLIs with your provider accounts. Each task runs as a separate command, with up to four commands at once and one per folder. Runs time out after an hour. Claude and Codex offer restricted read tools. Gemini and OpenCode use their own CLI permissions. Review imported instructions and attachments before queuing.
- New worktrees start at the project's committed HEAD. Uncommitted changes and project setup commands are excluded. Turn off isolation to use the first dependency’s folder or the project itself. Other dependencies share text and paths. Omux does not merge branches automatically.
- **Conflicts** compares files across project and workflow worktrees. Identical hunk starts are highlighted. Shared files are potential conflicts, and separate edits can still conflict semantically.
- **Session → Review Session with Another Agent** sends recent loaded context and a diff excerpt to the other provider. The reviewer can inspect the local working tree. Matching file:line findings appear in Changes. Use **Send fixes** to request corrections. For a workflow task, corrections run as a new command with the original provider in the same folder.
- A checkpoint captures tracked Git content. Recovering creates a separate worktree. Recovery leaves the original folder alone. Checkpoint refs and worktrees remain after deleting a workflow.
- **Export team** saves task definitions, prompts and dependencies. Inspect prompts for private information before sharing. Import resets execution state, schedule, folder, outputs and attachments.
- The cost calculator uses your two rates and visible text length. It cannot predict actual billing.

## Editing a workflow

Double-click empty canvas space or right-click and select **Add task here**. Drag a card to position it. Right-click a task to add a dependent task, connect to an existing one, remove a connection, or restore automatic layout. **Connect to** on A with B as the target makes B wait for A. **Wait for** on B with A as the source does the same thing. A cycle is rejected. Unqueue a dependent before changing its links.

A link passes the upstream result and folder path. For example, have an architect plan a feature and an implementer build it in a new worktree. Connect two read-only reviewers to the implementer and turn off new worktrees for the reviewers. They inspect the implementation in its folder. Commands targeting the same folder run serially.

In **Board**, drag to reorder a column or right-click for move actions. Queuing authorizes an agent run. Dropping on Working queues the task until its prerequisites, start time and a runner slot are available. Return a queued task to Backlog to hold it. Working and Needs you reflect actual execution. Move a successful result from Review to Done to accept it, or back to Review to reconsider. A successful exit does not certify correctness.

## Removing a workflow

Open the list menu beside the workflow name on **Board** or **Canvas** and choose **Remove workflow…**. You can also use **•••** beside a workflow in the project workflow list or right-click its row in the Workspace widget.

If removal is disabled, use **Pause queue** and wait for running tasks to finish. Check the workflow name before confirming **Remove**. Omux removes the tasks and their saved results from the app. Files in the project, Git worktrees and checkpoints stay on disk.

## Navigating the graph

Drag the blue handle on a task onto a downstream card. The highlighted destination waits for the source task and receives its result. Drag the background to pan, pinch or use the plus and minus controls to zoom, and use Fit to bring every card back into view. Click the percentage to reset the camera. Auto-arrange clears manual positions.

Use the curved arrows alongside the shared brief to undo and redo edits in the open workflow. History is session-local and resets on execution status, result or checkpoint changes. Undo cannot cancel a command or reverse edits to a repository.

On running tasks, click the terminal icon to expand the latest 16 KiB of CLI output. Some CLIs buffer output. When the command exits, the panel switches to its saved result. Queued tasks show the dependency, schedule or runner they are waiting on.

The Workspace widget shows up to four recent workflows. Select a row to open it, then choose **All workflows…** from the list menu to see the full project list.
