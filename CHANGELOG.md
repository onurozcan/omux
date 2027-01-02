# Changelog

All notable changes to omux are listed here. Versions follow [Semantic Versioning](https://semver.org).

## [Unreleased]

A steadier chat, Claude Code and Codex connected directly instead of through their screens, and a page to read Markdown files on. Go back to any message, commit from the chat, and answer your agents from the menu bar. A new Home shows every session in one conversation. Workspace, Inbox, Statistics, HQ and Workflows are gone.

### Added
- **Home.** The house at the top of the strip (⇧⌘H) shows all your sessions as one conversation: who needs you, who is working on what, and what the others said last. Its header counts them and lists only those that need you, are working or have something new. Answer requests there, reply, or go to a session’s changes. Write to a project and a new session starts on it; choose others with **@**. Next to it are your **Tasks**, which you can hand to a project’s agent with **Start**, and general **Notes** that save as you type. Tasks from the old Home are there.
- **omux on your iPhone.** See your sessions, answer what they ask, read and write in the chat and start new ones from your phone. **Settings › Phone** shows a code to scan. At home the phone reaches your Mac directly, from anywhere else through a server you can set up yourself, and only the two can read what they send each other. Nothing on the phone can open a shell or make an agent ask less. The app isn’t in the App Store yet: [how to build it](docs/ios.md).
- **Work towards a goal.** Choose **+ › Work Towards a Goal** and write what should be true at the end, such as “all tests pass”. Claude Code and Codex keep going until it is, and a bar above the message box shows how far they are. Claude Code stops after 3, 5 or 9 rounds, Codex after the number of tokens you set.
- **A second opinion.** **Review with Codex** (or **Review with Claude Code**) in **Changes** has the other agent read your session’s changes. It can’t edit anything. What it finds is listed by severity and shown under the lines it is about. Untick what you don’t agree with and send the rest to your session.
- **Go back to any message.** **↶** under each of your messages takes the chat, the files or both back to before it. A card first shows which files go back and which commands ran as well. Later changes by you or another session stay. Your words return to the message box, and **Undo** brings everything back. **Messages** (⌥⌘6) lists everything you wrote in the session. In Gemini sessions only the files go back.
- **Commit from the chat.** **Commit…** under an answer opens a card with the files of this session ticked and a title suggested, and their changes beside it. Commit on the branch or a new one, push, or go on to the pull request. **Undo** takes a commit back until it is pushed.
- **omux in the menu bar.** The number beside its mark is how many sessions wait for you. Click it to answer them, to see what the others are doing, or to start something from any app. You can turn it off in **Settings › General**.
- **Answers on notifications.** Short requests and questions have their answers as buttons on the notification.
- **Try with Claude and Codex.** Write a task and choose it from the **+** menu: both agents start on it from the last commit, each in its own worktree, side by side. Then merge one, open a pull request or close the other.
- **omux tools for agents.** Turn on **Let agents use omux** in a project’s settings. Its agents can then open local pages in the session’s Browser, read their errors and take a screenshot, show you a file or the changes, notify you, use the project notes and see the other sessions. Starting or messaging a session always asks first. Web pages and files outside the project stay closed to them.
- **Codex: edit an earlier message.** Change a message you sent and continue from there in a new session.
- **Gemini: waiting messages and images.** Messages you send while Gemini works wait above the message box and go in order. It sees the images you attach, not only their file paths.

### Improved
- **A calmer chat.** Your messages are bubbles and the answers plain text in a column that is comfortable to read. What the agent did is one line per step in words, such as “Read a.swift”, with the command and its output a click away. A failed step is one line with the reason. Files changed, tests and pictures stand under the answer, a long message of yours shows its first lines, and older messages wait behind one line. **Quote** puts an answer, or what you selected in it, into the message box. The cards are still there: **Settings › Chat & terminal › Layout**.
- **Finding and reading in the chat.** ⌘F searches the conversation from the message box too, stays at its match while the agent writes, and Esc takes you back to the box. What you type with the conversation in front goes to the message box. An opened output, diff or answered plan can be read, selected and copied in full while the agent goes on, and steps and file names can be reached with the keyboard.
- **Whatever an agent asks is a card.** Permissions, questions, plans, the forms of MCP servers and what Claude Code asks on its own screen show above the message box, with their answers as buttons. So do the requests of background agents, with the agent’s name. A card shows the whole command or change and why Claude Code asks, and you can deny a request and say what to do instead. A plan has the choices Claude Code offers for it. What Claude Code or Codex asks before it starts, such as whether to use a project’s new MCP server or to trust a hook, is a card too and marks the session in the sidebar and on Home. ⌘. stops the agent then too. The cards are small, with the buttons beside the words where they fit, so several of them have room on Home.
- **Claude Code reports to omux directly.** Requests, plans and replies come from Claude Code itself instead of being read off its screen, so they appear sooner and in full. The chat follows `/clear`, `/branch`, `/resume` and `/rewind`, keeps the commands you run with `!`, shows retries and long errors, and says what is still running when a turn ends. This needs Claude Code 2.1.152 or later; older versions work as before.
- **Codex takes messages directly.** They reach a running Codex without its terminal, also in the middle of a turn. Command output, plans and task lists show while it works, and a plan has a button to approve it. Edits list every file, web searches and MCP tools say what they did, and up to about 1,000 messages and steps of a conversation show. `/review`, `/compact` and `/resume` work from the message box.
- **Starting is quick.** A message to a stopped session goes out the moment the agent is up, usually within a second. Messages you send meanwhile follow in order, also when you go to another session. One that can’t be sent comes back to the message box, after a restart of omux too. At launch the session on screen starts first and the others three at a time.
- **Switching the model or the agent.** Pick a model and it is set for this session, also while the agent works. The button shows the model and effort Claude Code really runs on. Pick one of the other agent, and omux switches when the turn ends: the new agent reads the conversation so far, or carries on at once with a request that was cut off.
- **MCP servers, skills, hooks and plugins.** Their lists in the **+** menu and in the chat show how each one really is: connected, needs sign-in, off, or not connected and why. What helps stands next to it, for Claude Code and Codex: **Sign in**, **Try again**, **Turn on**, or **Ask again** for a server you once said no to. Signing in opens your browser, and the running session connects by itself afterwards. That includes the servers omux shares between agents. A hook that Codex doesn’t trust yet says that it doesn’t run.
- **omux asks before an agent uses a shell.** With the `omux` command an agent can open a shell and type into it, where its own permission rules don’t reach. omux now shows you the exact text first, in the same card as other requests. Allow it once or for that shell. Messages to an agent wait until it is up, so they never run in its shell.
- **Simpler message box.** One button sends, and stops the agent when there is nothing to send. Skills, MCP servers, permissions, the larger box and **Send and Go to Next Waiting Session** are in the **+** menu.
- **Projects and sessions at a glance.** Each state has its own mark: needs you, failed, working, and done since you last looked. The line under a session says what its agent is doing and how far it is along its tasks, what it asks, or what its last turn changed. Shells show the program that runs in them and its port. Projects you work on come first, idle ones are faded below a line. Sessions take the title Claude Code gives the conversation, or the start of your first message in Codex. ⌘1 to 9, Next Session and the tabs follow the order of the list. Rename on the row, drop a session on a project to move it there, and click the project’s name above the list to go to another one.
- **Markdown files.** They open as a page in the chat’s look, with tables, task lists, notes, footnotes, pictures and highlighted code. ⌘F finds a phrase, **Contents** goes to a heading, and links open the file they name, with a way back. A file the agent writes while you read keeps your place and lights what changed. Select text to add only that to your prompt. The pencil opens the editor where you were reading.
- **Files.** The tab shows the project folder of the selected session, sorted by name, and a file opens under the list without moving it. Click a path such as `Store.swift:120` in the chat or ⌘-click it in the terminal, and it opens at that line. What you type into a file is kept when you go to another file or session, and omux asks before it quits. Saving never writes over a change made meanwhile, on another machine either. **Mentioned in session** is gone.
- **Changes.** The list is on top, like in Files. A diff stays where you are reading while the agent works, and notes stay with their line. It no longer says “Not a Git repository” before it has looked.
- **Browser.** ⌘R reloads the page while it has the keyboard. Links for a new tab, page dialogs and file choosers work, and downloads open in your default browser. A local server that a session prints or an answer names is found without opening Files first.
- **Terminal in one click.** The **Terminal** button above the chat shows the terminal behind it, and **Chat** goes back (⌥⌘P). Splits and the folder are in the **…** menu.
- **Closing asks first.** Closing a session or shell asks on its row in the sidebar and says when something is still running. Press ⌘W again to close it, or Esc to keep it. Restart and Kill ask too when they would stop something, and so does deleting a project.
- **Menus and dialogs.** Commands that have nothing to act on are grey. ⌘W closes the window in front, such as Settings, and never a session behind it. **Show in Panes** (⌥⌘S) works again. Dialogs for choosing a folder can make a new one, and **Open Recent Conversation** can be used with the arrow keys.
- **Projects on another machine.** They only offer what works there. A new shell starts in the right folder, and a file you save stays marked until it has arrived.
- **Easier to read and to use without a mouse.** States, changes and small grey text are readable on light themes. ⌘+ and ⌘− change the terminal or the chat, whichever is on show. omux follows **Reduce Motion**, and VoiceOver can open sessions, projects and files and names every button.
- **Less work for your Mac.** While an agent works, the chat only draws what changed, also after hundreds of messages, and switching sessions no longer looks at folders and conversations again.
- **Sessions open at once.** omux reads a conversation as the pointer comes to its row, so it is there when you click.

### Removed
- **Workspace, the old Home, Inbox, Statistics, HQ and Workflows.** The commands that let one session work across projects went with HQ. A project without sessions opens a start screen, and **Next Waiting Session** (⌥⇧⌘]) takes you to whoever needs you. Files that workflows saved in your projects, and what omux had stored for these pages, stay on disk.

### Fixed
- **Opening a session.** It opens at the newest message, no longer where you had scrolled to before. In long conversations with screenshots omux could start reading at the very first message: that took seconds, used a lot of memory and showed the oldest messages. And when an agent had written a lot since you last looked, the old end showed first.
- **Messages.** One sent right after another, after `/compact`, during a `!` command of yours, while Claude Code asked something or after it had crashed could get lost, go out twice or end up in the shell. A picture without words was taken for a command. The keyboard stays in the message box after the first message, and nothing omux does replaces your draft.
- **Waiting messages.** Moving or removing one could mix up, repeat or lose others. They are on the message box only, stand in the chat where the agent read them, and come back to the box when the agent stops.
- **Allow.** Claude Code’s requests for tools of an MCP server and for long commands had no **Allow**, and a click could be turned down with “The prompt changed” while a countdown ran.
- **The chat stays where it is.** The page jumped when the agent used a tool, at the end of a turn and when you had scrolled up a little. Text showed twice for a moment, and lines of the terminal such as “Running 2 shell commands…” showed as the answer. The steps so far can be opened while an agent waits for you. When the message box or a card grew again, it covered the last lines. On a busy Mac it went back to the end when you searched or scrolled just as a session opened, and stopped following the reply after you had scrolled back down.
- **Times in the chat.** They follow the 12 or 24 hour clock of your Mac.
- **Blank chat.** When memory ran short, macOS could end the page the chat is drawn on, and it stayed empty. It comes back by itself now.
- **Back to a working session.** The chat could lag up to ten seconds behind, hide sentences that were already there and count its time from zero.
- **Agents under the right message.** An agent that keeps working from an earlier request stood under every new message.
- **Switching agents.** “Switching to Codex…” could stay for good, and the new agent could do the finished request again.
- **Codex doesn’t start.** omux shows Codex’s own reason, such as a setting it no longer supports, instead of asking you to install it.
- **Hanging with many sessions.** When a dozen or more sessions started at once, omux could wait forever for its own helper commands: Codex stayed on “Connecting to Codex…”, a chat on “Loading the conversation…”, and Changes stayed empty until a restart.
- **Active projects come to the top again.** After one drag, the projects strip held every project in its place for good.
- **Dragging and renaming.** A session dragged past pinned, archived or stacked ones landed somewhere else, and a new name was often typed into the message box because its field didn’t have the keyboard.
- **Typing after leaving Files.** What you typed after going from the editor to another tab still went into the hidden file.
- **Claude Code sessions.** The context display is right after `/compact` and with models that hold a million tokens. **Continue latest in folder** no longer opens a conversation that another session is using. Sessions with their own `CLAUDE_CONFIG_DIR` show their chat and can be started again. The agents of a running workflow are listed while they work.
- **Edits.** A file that Claude Code wrote anew counted all its lines as added; the chat and the session list now show only what changed. In files with Windows line ends, unchanged lines counted as changed. An edit by Gemini far down in a file wasn’t in the step you opened.
- **Sessions on another machine.** When several connections dropped and came back at once, something meant for one session could reach another. If omux’s part on that machine was killed, a program left running there could keep it from starting again.
- **New shells open as a terminal.** With sessions shown as transcripts, a new shell opened as a message box.
- **Models.** Picking a model or an effort in the message box also changed the default of every new Claude Code session.

## [0.13.3] - 2026-12-24

Brings back the **Allow** button for Claude Code 2.1.358, fixes two freezes and makes the message box steadier.

### Improved
- **Message box.** The `/` and `@` menus open over the conversation instead of inside the box, which kept changing its height as you typed. New lines, attachments and sent messages change its height in one short movement, and a saved draft opens at its full height. **Stop** has its own place, so the buttons beside it no longer move when an agent starts.
- **Commands.** Return sends a command you typed in full. It used to take two.

### Fixed
- **Freezing.** omux could stop responding for seconds while an iPhone simulator or a large build started. It no longer waits for the list of every process on your Mac.
- **Freezing on the way to the chat.** Switching a session from its terminal to the chat could hang omux while the terminal had the keyboard.
- **Conversation behind the message box.** The newest lines stay in view as the box grows, and the conversation keeps following the reply.
- **Allow button.** Claude Code 2.1.358 changed the wording of its prompts, and omux showed only **Deny** on permission requests. **Allow once** and the other choices are back, and so are **Authenticate** and **Reconnect** for MCP servers.
- **Agent questions.** The message box stays in place when an agent asks something, with your text, cursor and undo history. Return doesn't send until you've answered.
- **Long prompts.** Typing in a prompt of several pages is quicker.
- **Files.** The panel lists only files of the project you're in. **Mentioned in session** also listed paths from other projects and folders, and briefly kept the previous session's.

## [0.13.2] - 2026-12-22

Coordinate your local projects from one conversation in **HQ**, and open a project’s **Home** to see what needs you. This release also closes four security issues, so update when you can.

### Security
- **Clipboard.** Programs in a session, on another machine too, can no longer read your clipboard through the terminal.
- **Opening a folder.** Looking at a project's changes no longer runs commands named in that folder's own Git settings, filters or hooks. Commits, merges and new worktrees still run your hooks.
- **Links in the terminal.** ⌘-click opens web addresses, mail addresses and file previews only. A link can no longer start a script or another app.
- **Files sent to another machine.** Pasted images and attachments are readable only by your account there.

### Added
- **HQ.** Ask Claude Code, Codex or Gemini about several local projects at once and have it hand tasks to their sessions. Every project starts **Off**. Choose **Read** or **Control** for the ones you want to share. Prompts to sessions with automatic approvals or full access wait for you to allow them.
- **Project Home.** See pending decisions, tasks that are ready to start, sessions to continue and unchecked items from your notes.
- **Project Activity.** Estimated active time, sessions, reported tokens by agent and a year of daily activity, read from the histories on your Mac.
- **Remove a workflow** from the list menu on Board or Canvas. Files in the project stay on disk.

### Improved
- **Permission requests.** Conversations, Inbox and the sidebar’s **Review** button show the choices the agent offers for that request, with their scope.
- **Project navigation.** Selecting a project reopens its last active session. Choose which tabs appear under each project’s name. **Agents** is now inside Workspace.
- **Shared MCP.** omux verifies saved server settings with a key in your Keychain. If the file is unsigned or was changed outside omux, shared servers stay off until you review them in Settings.

### Changed
- Uncommitted work inside a Git submodule no longer shows in Changes. A submodule that moved to another commit still does.

### Fixed
- **Long prompts.** Typing and moving the cursor stay responsive in long text, and while an agent is working. Thanks to SoftGrafik (#95, #97).
- **Right panel.** Dragging its edge is smoother and follows the pointer. Thanks to SoftGrafik (#96).
- **Panes.** Closing the selected pane selects one that stays. Thanks to Onur Ugur (#92). A session moved to another project leaves its old project’s panes. Thanks to Ersin KOÇ (#91).

## [0.13.1] - 2026-12-21

Answer agent questions in chat or Inbox without losing your draft. When you stop a reply, omux keeps the text you’ve received and shows **Interrupted**.

### Improved
- **Agent questions.** Answer Codex and Claude Code questions, review your choices and edit earlier answers. Switch between the session and Inbox while you decide. Gemini permission requests use the same layout, with actions within reach in smaller panes.
- **Permission changes.** Codex shows which permissions apply to the current turn and which will take effect on the next one. Claude Code confirms each mode change in the terminal. Gemini lets you change approval mode once the current reply finishes.

### Fixed
- **Stuck Sending cards.** In long Codex sessions, a new prompt could push an older one out of the loaded history and leave a duplicate card stuck on **Sending**. Repeated prompts now appear once per submission.
- **Stopping a reply.** Codex, Claude Code and Gemini show when you interrupt a turn, even before the first word arrives. Stopping also cancels delayed Return keystrokes so a prompt won’t be submitted again by mistake.
- **Drafts and approvals.** A delayed Return from the composer can no longer answer an open question or approve a tool request. Resolved requests clear from Inbox.

## [0.13.0] - 2026-12-20

Many agents. One workspace.

Run Claude Code, Codex and Gemini side by side on your Mac. Visit **Workspace** to start a session, **Inbox** to see what needs your attention, or **Agents** to follow background work.

### Added
- **Project workspaces.** Rearrange widgets, pin projects and keep the rail visible with the sidebar closed. Open a project’s Board, Canvas, Notes or Workflows from the same place.
- **Workflows and templates.** Connect tasks on Canvas, drag cards on the Board and add approval steps. Start with a feature team, marketing campaign or short drama. New plans stay in Backlog until you queue them.
- **Gemini CLI for local projects.** Choose a model, answer tool requests and reopen Gemini conversations. Install and sign in to the CLI first.
- **Shared MCP.** Choose which local projects and agents can use each server in Settings. Restart affected sessions to apply changes.
- **Session navigation.** Hold Control and press Tab to switch sessions. Press ⇧⌘F to search local conversation text. Split panes show which session will receive your next message.
- **Project notes.** Start typing to create `notes-omux.md` in the project folder. Turn selected notes into a task or plan.
- **Codex controls.** Change effort, permissions and plan mode from the composer. Resume the latest conversation in a folder directly from a shell.

### Improved
- Prompt cards expand more smoothly as responses arrive. Review a diff beside its conversation or switch to Focus for reading.
- Track child agents from a session, a prompt card or the Agents view. The settings search helps you find provider controls.
- The sidebar, inspector and composer adapt to narrow windows. Files load in the background, and the theme previews fit their tiles.

### Fixed
- Large images in Codex history and live responses could disconnect the transcript. Gemini also handles large image updates while continuing to receive events.
- Codex preserves the conversation when it starts a short-lived helper thread. Stopped sessions show their last conversation, and the first message waits for startup questions to be answered.
- Linux session hosts for Intel and ARM now go through a reconnect and output replay check before packaging.

### Installation
- Download the DMG for an Apple Silicon Mac running macOS 14 or later. Open it and drag omux to Applications. The ZIP contains the same app.
- Upgrading keeps the regular omux workspace. The separate omux Beta profile stays independent.

## [0.12.7] - 2026-11-29

### Security
- **Each session has its own `omux` token.** Every session shared one, so a session could name a sibling in `OMUX_TAB_ID` and type into it. A token now only works for the session it was made for. Thanks to Samet Samyeli (#83).
- **Review notes are no longer run by the shell.** Sent from Changes to a session whose agent had quit, the notes were typed at the shell prompt, which ran `$(…)` in a note or a file name. They now wait for the agent, starting it first if needed. Thanks to Samet Samyeli (#76).
- **Adding an MCP server asks first.** The Add server form now confirms in omux's own window, showing the command or address in full, before anything is added.

### Added
- **Statistics: a range and Share.** 24 hours, 7 days, 30 days or a month, with everything on the page following it. Share makes a card to post or a full report, with a choice of projects and switches to hide project names, session titles and commit messages; copy it as an image or Markdown, or save a PNG or PDF. Thanks to Hasan Emir Yıldırım (#63).
- **Migrate from Muxy.** Settings › Migration brings over Muxy's projects, with their pictures, and the settings omux has a counterpart for. Muxy's files are only read. Thanks to ZgrK (#86).
- **Follow the system's light or dark appearance.** Settings › Appearance › Match system appearance, with a theme of your choice for each. Off by default. Thanks to Ahmet Bedir (#85).
- **A colour-blind friendly status palette.** Settings › Appearance › Status colours switches working, needs you, done, failed and subagent to the Okabe–Ito colours. Thanks to Yunus Emre Özbucak (#72).
- **The Vesper theme.** Thanks to Anıl Soylu (#77).
- **Terminal keys.** ⌘⌫, ⌘← and ⌘→ edit the line, ⌘F searches the scrollback (⌘G and ⇧⌘G for next and previous), and Session › Clear Terminal (⇧⌘K) empties it. Thanks to Anıl Soylu (#78).
- **Panes from the keyboard.** ⌘D and ⇧⌘D open a shell to the right or below; ⌥⌘ with an arrow goes to the pane on that side. Thanks to Anıl Soylu (#79).
- **An update button in the sidebar** once a newer version has been found, so "Remind Me Later" doesn't hide it until the next day. Thanks to Anıl Soylu (#80).
- **A pull request that conflicts with its base says so**, with "Ask Session to Resolve Conflicts" in its popover and the session's menu. Thanks to Anıl Soylu (#81).
- **Mark files as viewed in Changes.** The mark goes away when the file changes again. Thanks to Anıl Soylu (#82).

### Fixed
- **A workspace omux can't read is kept, not saved over.** An unreadable `workspace.json` was replaced by "Default" and its backup a save later. The file is now copied aside first, one bad session no longer takes every project with it, and a notice says where the copy is. Thanks to Samet Samyeli (#75).
- **An `omux` command that hangs up early no longer quits omux.** The guard from 0.12.5 missed the case where the tool was gone before omux picked up the connection. Thanks to Anıl Soylu (#84).
- **A Codex conversation redraws only what changed**, not every finished command every five seconds. Thanks to Samet Samyeli (#74).
- **Subagents follow the conversation `claude` is on.** The Agents tab and the sidebar count looked for subagents under the conversation omux started the session with, so after a `claude --resume` typed into the session, or a /resume or /clear, they showed "No agents in this session" while agents ran. They now follow the running `claude`, as the transcript view does. (#88)
- **The running `claude` is found when it runs with `CLAUDE_CONFIG_DIR` set.** Claude Code then keeps its process record in that folder instead of `~/.claude`, where omux looked, so the transcript view stayed on the session's first conversation. omux now reads the folder from the process's environment. Thanks to Ozan Bilgili (#89).

## [0.12.6] - 2026-11-22

### Security
- **Text in a reply can no longer become part of the conversation page.** A reply, a thinking block or an image record could carry markup that the page drew as real elements, and a click on them could add an MCP server, add a permission rule or type a command into the session. The text could come from anything the agent read: a web page, a README, an issue. Replies now pass an allowlist, pictures are checked where they are read and where they are drawn, and omux only acts on a request from the page when it matches what omux itself put there. Thanks to Yusuf Karan (#73).

## [0.12.5] - 2026-11-21

### Added
- **A project's icon from its website.** Edit Project… takes a website next to the icon: "Use Site's Icon" fetches the largest icon the site declares and keeps a copy, like a chosen picture. omux contacts only the site you typed, and only when you press the button.

### Changed
- **The open tab shows only the session's name.** What the session is doing moved to the tab's tooltip; the dot still shows its state.

### Fixed
- **A file named by part of its path opens.** A path in a reply like `Store/review-notes.txt` was a link that did nothing unless the file sat right under the session's folder. It is now also looked for under the project's folder, among the files the agent wrote in the conversation, and anywhere in the project; when it can't be found, the compose box says so.
- **Changing the model or effort keeps what you were writing.** The chips sent their command the way a message is sent, which emptied the box.
- **↑ brings back your last message.** A slash command sent earlier, the chips' included, counted as the newest entry and came back first.
- **A stuck helper command can't freeze omux.** git, gh, ssh and the agent CLIs are waited on until they exit, not until every process they left behind lets go of their output, and what runs in the background has a time limit. A commit hook or dotfile that leaves a process behind no longer freezes the window on ⌘W or stops pull request badges, diff stats and the Changes list from updating. (#66, thanks Anıl Soylu)
- **The `omux` command can't take the app down.** A tool that hung up before its reply made the app exit, with every session in it. (#66)
- **Closing a worktree session, committing and sending images don't hold the window.** The git checks before the close and commit questions, and the thumbnails of images in a prompt, are made off the main thread. (#71)
- **A file from another machine stays in its own folder here.** A path with ".." in it could put the copy anywhere on this Mac. (#70)
- **Save in the file editor writes what the editor holds.** Save and "Save mine" wrote the text from the last ⌘S, or nothing. (#67)
- **The conversation follows `/clear`.** The panel stayed on the cleared conversation, or caught up only every ten seconds. (#69)
- **A Codex that restarts after updating itself stays in the background,** and a slow shutdown blocks one restart, not every one after it. (#68)
- **Double-clicking the window's top strip fills the screen,** or minimizes, as System Settings says. (#65)

## [0.12.4] - 2026-11-19

### Added
- **Home is a bento box.** Its cards are tiles of different sizes on a grid: two large figures for today's prompts and tokens, the week's bars, models and projects in tiles of their own, beside the sessions that need you, the to-dos, limits and pull requests. Four columns on a wide window, two on a narrow one.
- **Tools on Home.** A card lists what your agents have on this Mac: MCP servers, plugins, skills, subagents, commands and hooks, each with a count, a filter for long lists, and a switch between Claude Code's and Codex's. It shows what is set up for you, so there in every session.
- **Statistics.** A page on your work with Claude Code, from the chart button on the rail or ⇧⌘Y: active time, days, sessions, tokens and commits for a month, a calendar of the last year by time or tokens, a bubble per project and session sized by its tokens, hours per day, and a log of each day's sessions with what was asked and what was committed. Click a day, a project or a session to narrow the whole page to it. Thanks to Hasan Emir Yıldırım (#61).
- **Project icons.** Edit Project… takes a picture for the project; it shows on its rail tile in place of the initials. omux keeps its own small square copy, so the original can move. Thanks to Mücahit ŞEN (#62).
- **Skip permission prompts.** Claude Code can start without asking before commands and edits, for every project (Settings › Sessions › "Start Claude Code in bypass permissions mode", #62) or for one (Edit Project… › "Skip permission prompts"; such a project carries a crossed shield next to its name). Both are off unless you turn them on, apply to sessions started afterwards, and leave alone a command that names its own permission mode.

### Fixed
- **Claude's limits on Home.** Home's card and the rail's ring each asked for the limits, and the second was turned away with "Usage unavailable"; they now share one reading.

## [0.12.3] - 2026-11-18

### Added
- **Home.** The first tile on the project rail opens a screen with the sessions that need you and the ones at work, a to-do list whose items can be sent to a session or a new one, this week's prompts and tokens per day, per project and per model across Claude Code and Codex, both agents' plan limits and pull requests. The share button on the week's figures makes a picture of today or the week, sized for X at 1600×900 with omux.app in its corner, to copy or save; project names stay off it unless you tick them. Settings › General › Home turns it off.
- **Links can open in your default browser.** Settings › General › Links chooses where a web link clicked in a conversation or a terminal opens: omux's browser beside the session, as before, or the browser macOS opens links with.

### Changed
- **The request stays at the top of a long turn.** While you scroll through a turn card, its request is held at the top of the conversation, so the card's sides end in its own rounded top instead of running off the page like a window border. It slides away as the card ends; a request longer than a few lines isn't held.
- **The panels are cards.** The session list, the conversation and the right panel are each a rounded card with a faint edge on a darker backdrop, like the tiles of the project rail; their header rows sit on the backdrop above them.
- **The rail's spacing is even.** Tiles have the same margin on both sides, and the limits ring, history and settings at the foot are the same width.
- **Idle projects fold back when the pointer leaves the rail.** Listed from their "+N" tile, they stay only while the pointer is on the rail; an idle project that is on show keeps the list open.
- **Starting Claude Code is one line.** The card with the terminal's last lines is a single quiet line above the message box, and it shows only after a message was sent to a session that has to start. A stopped session no longer shows it.

### Fixed
- **A message sent to a stopped session arrives.** A session whose agent had ended could show "Starting Claude Code" and hold the message; omux now checks whether the agent is still there before it waits, and starts it again when it isn't.
- **Allow answers the prompt it is shown for.** The Allow and Deny buttons checked a stale reading of whether the agent was running and could do nothing.

## [0.12.2] - 2026-11-16

### Added
- **A split button in the session header.** One button opens a menu: a new shell to the right or below, or another session of the project beside this one. The same choices stay in a session's own menu, and each pane keeps its buttons.

### Changed
- **The message box is as wide as the conversation.** The cards and the box under them share their edges, and with the transcript set to Wide or Narrow the box and the cards that ask something narrow with it. The band behind the box and the line over it are gone: it stands on the panel itself.
- **No scroll bar and no dots beside the conversation.** The row of dots that jumped between prompts and the scroll bar are gone, and the cards take the room. Folded turns and ⌘F find an earlier prompt.
- **The right panel is one surface.** Files, Changes, Browser and Agents sit on the conversation's own background, where the file tree and the list of changes were a lighter grey. Its tabs are drawn as the session header draws its sessions, on the same strip at the same height.

## [0.12.1] - 2026-11-16

### Changed
- **The rail has colour of its own.** Each project's tile is dark with a faint sheen, and its initials are in a colour that belongs to the project, taken from its name so it is the same on every launch. The project on show fills softly with that colour. What needs you is a dot on the tile's corner again: amber for a session that waits, red for one that failed, blue for one at work.
- **A project click goes back to where you were in it.** Picking a project on the rail switches the window to it, on the session that was open when you last left that project; it is remembered across launches. A project not visited yet shows the session that waits for you, else the one worked in last.
- **The rail opens after a good second.** Resting the pointer on it for 1.2 seconds shows the names, where a third of a second did; a click on a tile is still immediate.

### Fixed
- **A working card keeps its outline.** Beside a Thinking row the outline of the turn at work fell back to the fainter colour, and every block that joined the card slid in from below, opening a gap in the outline for a moment each time the Working line changed. Blocks of a card now arrive in place and share one outline.

## [0.12.0] - 2026-11-16

### Added
- **Projects on a rail.** The sidebar's projects are tiles on a narrow strip, each in the colour of what most needs you: amber when a session waits, red when one failed, blue while one works, grey when nothing is going on. A bar marks the project on show, and the list beside the strip holds that project's sessions. Resting the pointer on the strip opens it over the list with every project's name and what its sessions are doing. Idle projects fold into one tile. Settings › General › Sidebar › Projects brings back the single list.
- **Sessions as tabs.** Closing the session list (⌃⌘S) keeps the rail and turns the project's sessions into tabs along the top of the window: agents on the left, the open one wide enough to say what it is doing, and shells apart on the right. A tab whose agent waits for you blinks slowly. Arrows, a sideways swipe or the mouse wheel move a row that doesn't fit.
- **Turn cards.** In the transcript view each request, its work and its answer are one card. The request is its header, and a foot says how many steps it took, how long, and which files it changed, each one a way into Changes. The two latest turns show in full; older ones fold to their header and open with a click. Settings › Appearance › Transcript › Turns goes back to the plain stream.
- **One message box for panes.** With several panes on screen no pane has a box of its own: the one under them all writes to the active pane and names it. A pane showing its terminal gets a line that types a command into it.
- **A queue you can see.** Prompts sent while the agent works wait on a shelf on top of the message box, in order, where they can be moved earlier or later, taken back into the box to change, removed, or all sent now. It replaces the strip that floated over the transcript.
- **How full the context is.** The session header shows the model and a small meter of the context against the model's window, such as "65k of 1M", amber from three quarters and red from nine tenths.
- **Machines have a place in omux.** File › New Remote Project… (⌃⌘N) makes a project on another machine in one step: pick the machine from the ones you've used or the names in `~/.ssh/config`, or type one; browse its folders; and Test says before anything is created whether it can be reached, what system it is, whether Claude Code is there and whether the folder exists. A mistyped name is caught there, not in a session that won't connect. Settings › Machines lists every machine with how it is and what runs on it, where a session can be closed, a session started by omux on another Mac can be opened here, and omux can be taken off a machine. The sidebar marks a project whose machine can't be reached and says why. A machine name ssh would read as an option is refused.
- **Machines from the compose box.** `/machines` shows the machines projects run on as a card in the transcript, each with how it is and what uses it; `/machine` shows the one this session runs on; `/remote devbox ~/code/app` opens New Remote Project with the machine and folder filled in and looked at. In a session on another machine, `@` offers that machine's files, a pasted image or attached file is copied there first so the agent can read it, and `/mcp`, `/plugins` and the like go to the agent's own dialog, since the settings that count are the machine's.
- **Projects on another machine.** A project can name a machine you reach with ssh (Edit Project › Machine): a name from `~/.ssh/config` or `user@address`. Its sessions run there and keep running when the Mac sleeps or omux quits; open omux again and each session is as it was left, its screen restored. omux sets itself up on the machine the first time, over the same SSH connection, with nothing to install by hand, and one connection per machine is shared so a password or passphrase is asked for once. The terminal, the status in the sidebar, the transcript view and the subagent list work as they do for local sessions: the conversation's files are copied to the Mac as they grow. A dropped connection reconnects by itself and picks up where it was. Closing a session in omux closes it on the machine. The Files tab lists the machine's folder and opens its files from a copy kept fresh, saved back in place when you edit; the Changes tab shows the checkout's changes and diffs there. Codex runs on the machine too: its app-server is started there and reached through an SSH tunnel, so its transcript, approvals and status work as they do locally. Not yet for remote projects: Git worktrees, and opening a pull request from omux. Linux on Intel and on ARM. Updating omux updates the machine too, without touching what runs there: a session started under the older version carries on under it, and the newer one takes over once nothing is running.
- **More commands in the compose box.** Typing `/` now offers `/remote-control` and the rest of Claude Code's commands that were missing from the list, such as `/add-dir`, `/fast`, `/code-review`, `/security-review`, `/export` and `/tasks`, along with the commands and skills of installed plugins, named as Claude Code names them. They could be typed in full before, but nothing suggested them.

### Changed
- **Whatever the agent asks is a proper card.** Permissions, questions, plans, a folder to trust and a model switch share one layout above the message box: a mark for the kind of prompt, the question as its title, the detail under it, and full-size buttons with the main answer filled.
- **The question card is tighter.** Each choice is one line, its name followed by what it means, and the field for an answer in your own words looks like the message box, with its send button inside.
- **The right panel's tabs are one control.** Files, Changes, Browser and Agents are a segmented control the width of the panel, level with the session header; in a narrow panel only the open tab keeps its name.
- **Files gives the folder the whole panel** until a file is open, and an open file has a close button that brings it back. Folders you opened stay open when the tree refreshes.
- **Changes reads lighter.** Added and removed lines carry a coloured bar in the gutter, a new file is no longer washed green from top to bottom, and each file in the list shows five squares for its balance of added and removed lines.
- **The Browser's address is one field,** with a mark for the kind of page (this Mac, https, a file) and reload inside it.
- **Selection is soft everywhere.** The session list, Changes and Files draw a quiet rounded highlight where the system drew a solid bar; the arrow keys still walk Changes and Files, and in Files right and left open and close a folder.
- **Usage limits are rings on the rail,** one inside the other, with the figures beside them when the rail is open. They stay in view when the session list is closed.
- **The compose box says what the next turn runs with.** Model, effort and permission mode are chips with a mark and a chevron: "Fable 5.1", "Auto effort", "Auto mode".
- **One button for the terminal behind a transcript.** An eye in the session header shows the session's terminal and, lit, goes back to the conversation. The two split buttons left the header: a shell beside or below a session is in the session's menu, and on each pane.
- **Black and Neutral are the defaults.** A new install starts on the Black theme with the Neutral accent, and with the transcript at 12 pt; the request at the top of a card is 13 pt, the size of the message box.
- **Links open in the session's browser.** A web address clicked in the transcript, or ⌘-clicked in the terminal, shows in that session's Browser tab, beside the conversation it came from, where it used to open the default browser in another window. The Browser tab's button still takes the page to the default browser. Mail addresses and other apps' links go to the system as before.
- **Neutral reaches the transcript's working colour.** With the Neutral accent, the Bash tag, running tool rows, spinners, the reply's caret, the Working dot and the starting cards are grey too. The sidebar and the session header keep the working blue.

### Fixed
- **A single question shows its choices again.** Claude Code now draws a one-question dialog with a single chip where it had a row of tabs, and omux, finding no tabs, showed only a field to type in. The card reads the new dialog and offers the options as before.
- **A prompt reaches a resumed Claude Code that never reported in.** The message box waited for Claude Code to say it was ready, and a resumed session that didn't say so kept the prompt for two minutes and then handed it back. Its prompt box, steady on the screen for five seconds, now counts as ready.
- **The starting card goes away once Claude Code is up.** It stayed over the message box while Claude Code was already waiting at its own prompt.
- **Queued prompts are matched to Claude Code's records more reliably.** A prompt and its record are compared after the same clean-up on both sides and by the start of the text with spacing evened out, so a very long prompt, or one with an image path in it, is recognised as queued and as taken. A prompt handed to the agent under either of the reasons Claude Code records counts as delivered.
- **A prompt can no longer be stuck on "Queued".** Once the agent has been idle for five seconds, any prompt still shown as queued is settled as sent: an agent with something in its queue starts on it at once, so by then it was taken. A record omux fails to match now costs a short delay, not a label that stays until restart.
- **A pasted prompt no longer stays "Queued" after the agent takes it.** A prompt that was pasted, sent while the agent worked and picked up mid-turn kept its Queued label for good, because Claude Code records pasted text in a wrapper omux mistook for a system message.

## [0.11.2] - 2026-11-13

### Changed
- **Pages open in the Browser tab.** Choosing an `.html` file in Files, or a page the agent mentions, shows it rendered in the session's browser, with the project folder readable so its stylesheets, scripts and images load, instead of as markup in the editor.
- **A project moves to the top of the sidebar when it is activated.** That is when an agent starts in it, or starts a turn after an hour without one; the active projects then sit in the order they were activated, the latest first. Prompting a project at work doesn't move it, so the list holds still through a conversation. Move to Active puts a project at the top too.
- **The sidebar closes.** A button at the left of the session header, Sidebar in the View menu, or ⌃⌘S hides the project list and brings it back, like the right panel; it stays as you left it across launches.
- **Agents have their own tab.** The right panel gains Agents (⌥⌘4), beside Files, Changes and Browser: the session's subagents with what each is doing, a count of those still running on the tab, and the transcript of the one you pick. Clicking an agent anywhere opens it there; Files keeps the file you were looking at.
- **A Neutral accent.** Settings › Appearance › Accent has a Neutral choice: the send button, the compose box's focus ring, pickers, prominent buttons, selection and links go grey, links told apart by an underline, while the sidebar keeps the system's colour.
- **Your prompts sit in a neutral bubble in dark themes.** The blue-grey tint is gone; the bubble is a plain lighter shade of the background.
- **Less redrawing while agents work.** A session's status line used to redraw every view of every session each time it changed, many times a turn; now it redraws that session's row, header and transcript only, and the rest of the window hears just what matters to it, such as a session starting work or asking for you. The question card parses the terminal only when its screen changes, the scan for mentioned files runs only while the Files list is in view, and the count on the Agents tab no longer redraws the whole right panel.
- **Smoother motion in the transcript.** The Working card updates in place as the reply streams, so its dots and pulse keep their beat instead of restarting with every line. New messages, new tool rows and the Done row ease in, and a project moving to the top of the sidebar slides there.

### Fixed
- **Done no longer shows before the reply.** Claude Code reports a turn over a moment before it writes the reply to the transcript, so Done appeared over a blank and the text landed after it. The card now stays on Working, with the last of the reply read off the screen, until the reply is in; then Done and the message arrive together.
- **The question card reads as a choice list.** Options are rows with a radio mark for a one-answer question or a box for a many-answer one, the title says "choose one" or "choose any", a click shows at once, and the row the dialog's highlight is on is tinted. A many-answer question's confirm button carries the dialog's own wording, Next or Submit; it was missing when more questions followed, so the card couldn't move on. The question is found on screen with or without the bar Claude Code sometimes draws before it.

## [0.11.1] - 2026-11-11

### Added
- **The model chip lists what Claude Code knows.** The Claude Code models in the compose box come from the installed Claude Code itself, which carries every model id it knows: the newest Fable, Opus, Sonnet and Haiku are offered, so a new model is listed the day Claude Code learns of it, with no omux update. Read again whenever Claude Code updates itself. A model not in the list can still be set with `/model <id>` and shows in the chip once the session reports it.

### Changed
- **Building from source no longer re-asks permissions.** `./build.sh` signs the app with the Developer ID certificate when the keychain has one, the same identity releases carry, so a dev build and a release can replace each other in /Applications without macOS starting the Accessibility, Screen Recording and folder grants over. Without that certificate it falls back to Apple Development, then an ad-hoc signature, as before.
- **A prompt just sent looks like any other prompt.** The dashed "Sending" bubble is gone; the prompt shows as sent and its record takes its place when it lands. Queued prompts still say so.

### Fixed
- **Done no longer shows over a blank before the reply.** The reply omux reads off the screen while the agent writes used to vanish the moment the status turned to Done, and the text came back a beat later when its record was read and rendered. It now stays under Done until the record takes its place.

## [0.11.0] - 2026-11-09

### Added
- **Pin a project to the top.** Pin to Top in a project's right-click menu keeps it above the projects at work, in the order pinned, and out of the idle stack however long it's quiet; a small pin marks it. Unpin puts it back among the others.

### Changed
- **Questions are answered the way the terminal asks them.** When Claude Code asks several questions at once, the card shows the one the dialog is on, with its tabs along the top, and moves on as you answer, then shows the review page with Submit answers. Multi-select questions get ticks and a Done button instead of "pick more in the terminal", a typed answer goes through "Type something", and "Chat about this" hands the questions back so you can reply below. The card reads the dialog off the screen and drives it with the arrow keys and Return, so it never answers the wrong question.
- **The conversation and subagents follow their files instead of a clock.** omux already woke on appends to the transcript; it now also watches the project folder, so a new session's first record and the new conversation after /clear show the moment they are written rather than on the next two or ten second tick. Subagent rows and their progress follow the subagent folders and files the same way, and a subagent's own transcript follows its file. The timers behind all of these are a once-in-ten-seconds safety net now, so the app sits quiet between writes. A change that arrives while a read is in flight is read as soon as that read lands, where it used to wait for the next tick.
- **Active projects sit in the order they were started, and stay put.** A project coming out of the idle stack joins the active block after the projects already at work; prompting a project that is already there no longer moves it to the top. Dragging a project or Move Up/Down holds. Move to Active puts the project after the ones at work too.

### Fixed
- **omux no longer spends a fifth of a core while an agent works.** The breathing status dots were SwiftUI animations, which re-rendered the whole window at the display's refresh rate for as long as any agent was working. They are Core Animation layer animations now, played by the render server, so the main thread does nothing per frame.

## [0.10.1] - 2026-11-07

### Changed
- **Projects in the sidebar sit in the order they were last put to work.** When an agent starts a turn in a project, after a prompt, an answered permission or its start, the project moves to the top and the others shift down. Status ticks during a turn don't reorder, so two projects working side by side hold their places. Dragging a project or Move Up/Down still works and holds until the next turn starts somewhere.
- **▶ in a plain shell of a project with history resumes its latest conversation.** A new shell in a project whose sessions were all closed used to start Claude Code from nothing; it now picks up the folder's newest conversation, skipping one that another session holds. New sessions made from the + button still start fresh.

### Fixed
- **A prompt sent while the agent starts leaves the box right away** and shows as sending. It used to stay in the box until the agent was up, looking stuck, and Return again sent it a second time, so the agent got it twice, or several times, at once. A prompt the agent never took comes back to the box.
- **Prompts held behind a Claude Code dialog go out one at a time** once it closes, instead of pasted together as one prompt. Queued prompts now say what they wait on: Claude Code reads its queue when the running tool call returns, not only at the end of the turn.
- **A subagent stopped with TaskStop no longer stays listed as running** under its session for half an hour. Claude Code never marks it finished; once the session is idle and lists no such child, omux shows it as done and drops it after the usual while.
- **A refused /restart is done by omux.** Claude Code can't restart itself while Remote Control is connected; when it says so, omux exits it and resumes the conversation, as the message asks. Run /remote-control again afterwards.
- **An attached image no longer stays in the compose box after sending** when the message went out later: once the agent was up, or once a dialog was answered.
- **omux no longer redraws the window ten times a second while an agent works.** Claude Code and Codex animate a spinner in the terminal title; each frame counted as a title change and re-rendered everything. With a dozen sessions open that kept the app busy enough to stop answering Accessibility.
- **Picking "default" in the permission-mode chip** cycled past it and landed back where it started: Claude Code's status line says nothing in the default mode, and the chip only knew the named ones.

## [0.10.0] - 2026-11-06

### Added

- **Edit files in the Files panel.** Text files under 1 MB open in a small editor with syntax colors, line numbers, indentation that follows the file, and ⌘S to save. A file the agent changes while you look updates in place; one that changes while you have unsaved edits shows a notice with Reload and Save mine. Markdown stays rendered until the pencil switches it to the editor.
- **Transcript view, under the hood.** Conversations are kept per session while the app runs, so switching sessions doesn't reread the file; a model's pane stops reading while it isn't shown. Only the block that changed is re-encoded and sent to the page, which redraws by revision, so a change costs its own size, not the conversation's. Each session keeps about 6 MB of rendered conversation: past that, the oldest tool outputs, diffs, images and thinking are dropped from the view (the terminal keeps them) while the conversation text stays. A terminal covered by a transcript no longer draws. Switching projects no longer flashes blank panes: each pane shows the tail of its conversation natively from the cached model until its page has painted, long conversations paint their newest blocks first and fill in the rest in idle time, and every page shares one WebKit process pool. The six most recently shown pages stay alive, so coming back to a session is instant. A prompt sent from the compose box shows at once and becomes the agent's own record when it arrives; prompts sent mid-turn gather in an "Up next" strip along the bottom of the chat, where each can be moved earlier or later or pulled back (the arrows show on hover), until the agent takes them. The strip follows Claude Code's own queue records, so a prompt typed in the terminal shows there too, one the agent reads in the middle of its turn becomes a prompt at that moment, and several taken together become the one message the agent saw. Idle projects sort by last activity, and a project goes idle after three quiet days rather than the moment nothing runs; the activity time is saved with the workspace. The newest queued prompt can be pulled back with an × on hover, which uses Claude Code's own ↑ and ⌃U. The model and effort chips remember the choice per session and pass it when the session starts, so it holds across restarts. Each view keeps one page and redraws it for whichever session it shows, with what you opened and where you scrolled remembered per session, so clicking between sessions no longer loads a page. Clicking a session never reorders the sidebar: a stacked shell or idle project opens its stack instead, and the keyboard follows the selected pane rather than the other way round. Slash commands read as what they did: "Effort changed to max", "Model changed to claude-fable-5-1", or the command's own first line. Claude Code's synthetic notices no longer show up as a model named <synthetic>. The permission card's "Allow for session" shows only when the prompt's second option is a don't-ask-again. The stop button sends Escape to Codex as well, which is its interrupt key.
- **Per-project defaults.** A project can choose Terminal or Transcript for its sessions, and the model and effort new sessions start with (Claude Code's `--model` and `--effort`, Codex's config overrides).
- **Transcript view, more.** The reply streams in from the terminal screen while the agent writes; edits show the line they landed on; images tools return show inline; long outputs fold to head and tail; a summary strip at the top gives start time, turns, files changed, tokens and branch; `/status` shows the Claude Code version and account. The compose box has a stop button while the agent works (⌘.), a dictation button, and drafts that survive a relaunch. Attached files show as chips above the field, images with a thumbnail, and can be dropped onto the box or pasted; a pasted image is written to disk off the main thread. Prompts and the agent's status row use their own tones: a slate bubble for yours, a plain row for the agent's. Sessions can be dropped onto a transcript pane to split it, and ⌥⌘P shows the terminal behind the transcript. Status dots breathe while an agent works.
- **Active projects first.** The sidebar lists projects with something going on at the top, in your order, and folds idle projects into one "Idle projects" row at the bottom. Within a project, two or more idle shells fold into an "Idle shells" row. Click either row to list them. The selected pane on the canvas gets a light border.
- **Transcript view (beta).** Settings › Session View shows every session in the main panel as chat instead of the terminal: prompts, replies, tool calls with results, and the permission card when the agent is waiting. The terminal keeps running underneath and comes forward for dialogs that slash commands open, or on demand. `/mcp`, `/plugins`, `/skills`, `/agents`, `/hooks`, `/permissions` and `/commands` show overviews read from Claude Code's files in the conversation instead, where MCP servers can be added, removed and signed in to, plugins enabled, disabled and uninstalled, and permission rules added and removed. Replies render as markdown with highlighted code and a model and token footer, thinking folds under the reply, edits expand into diffs, commands into their output, failed calls open by default, long tool runs fold, todo lists show as checklists, and subagent rows show live progress with a click through to their transcripts. File paths open the preview, ⌘F finds in the conversation, and a pill jumps to the latest message. Permission cards show the pending edit's diff with an allow-for-session option; plans and multiple-choice questions get buttons. The compose box offers / commands and @ files, takes pasted images, recalls earlier prompts with ↑, keeps a draft per session, and shows the permission mode. Claude Code sessions are read from their transcript file, Codex sessions from their thread. A box at the bottom types into the terminal and starts the agent if the session isn't running. 
- **Compose box keys.** ⇧⏎ makes a new line (⌥⏎ still does), Escape interrupts the agent like the stop button, from the box or the conversation, and ⌘V attaches an image or files from the clipboard. Long pastes no longer show Claude Code's `<pasted_content>` wrapper. Dragging a file onto a pane no longer leaves the pane's drop highlight behind.
- **MCP servers, live.** `/mcp` in the transcript shows every server the session can see, with its real state: connected, needs sign-in, or failed with the reason, including claude.ai connectors, plugin servers and built-ins. Sign in and Reconnect act in the session's own /mcp dialog, so the server connects in the running session; the terminal shows while it happens. The buttons on Claude Code's overview didn't do anything before.
- **Themes and transcript style.** Seven more themes: Catppuccin Mocha and Latte, Tokyo Night, Monokai, Rosé Pine, Everforest and GitHub Light, chosen from swatches in Settings › Appearance. An accent colour for the whole app: the system's, the theme's own blue, or a fixed colour. The transcript gets its own font (system, serif, rounded, or the terminal's), size, width (full, wide, narrow), density, a style for your messages (tinted, outline, plain) and a switch for the time under them. Changes apply to every open transcript at once.
- **Agent and model picker.** The model chip in the compose box is now one menu for both agents: Claude Code's models under the Claude mark, Codex's under the OpenAI mark, with Codex's list read live from `codex app-server`. Picking a model of the session's own agent sets it; picking one of the other agent switches the session to that agent, resuming the Claude conversation or the Codex thread. In a plain shell the chip starts the agent you pick. A working agent has to be stopped first.
- **Codex replies as they come.** A Codex session's transcript follows the app-server's own events: the reply streams in as Codex writes it, items show the moment they start and complete, and the turn's end no longer shows before its answer, which used to wait for the next three-second read. Switching a session to the other agent resumes that agent's own conversation when the session has one, and the hand-off then carries only what happened meanwhile; a first switch still hands over everything. The hand-off prompt waits until Codex's TUI is at its prompt, instead of landing in the shell while omux was still connecting.
- **↑ recalls the conversation's prompts.** The compose box's history held only prompts sent since the app started, so ↑ did nothing in a session opened after a relaunch, or one whose prompts were typed in the terminal. It now walks the conversation's own prompts, newest first, with prompts and slash commands sent from the box added after them.
- **Allow and Deny on every tool prompt.** Claude Code labels some permission prompts just "permission prompt", with no "approve Bash: …" description, as it did for a long Bash command. Those showed "answer in the terminal" instead of the card and the sidebar buttons. They get both now; plans and questions still get their own cards.
- **Codex MCP servers.** `/mcp` in a Codex session says that Codex keeps its own list, separate from Claude Code's, and offers one click to copy Claude Code's user servers into Codex (stdio ones with their command and env, HTTP ones by URL; ones with custom headers are named for adding by hand).
- **File editor.** The line the caret is on is marked: its number lit in the gutter and a bar behind the text. The highlighted text sat one line below the caret, from highlight.js's own padding; it lines up now. Switching a session to the other agent starts its transcript over from that agent's conversation instead of reading it on top of the old one. The agent-and-model chip is as small as the other chips.
- **Queue, looked at properly.** A prompt sent mid-turn shows as on its way until Claude Code records it as queued, and only then can it be reordered or pulled back, so a reorder can't duplicate it. The strip shows while the agent waits on a dialog too, not only while it works. A prompt sent while a permission dialog is up is held, since Return there would answer the dialog, and goes once the dialog is answered. Send now interrupts the turn and sends the queue at once (Claude Code's ⌃X ⌃S). Reorder, pull back and Send now are Claude Code only; a Codex queue just lists. A multi-line queued prompt isn't pulled back with ⌃U, which clears one line. Switching a session to the other agent now hands the conversation over: the turns so far go to a file the new agent reads first, and they stay in view above a "Continued with…" line. Echoes in a Codex session no longer reuse an existing block's id.
- **Settings in tabs.** General, Sessions, Notifications and Updates, each with a line under the settings that need one.
- **Lighter transcript view.** Dates are parsed with one formatter instead of one per record; a long run of tool calls continues in a new block past 80 rows, so a result costs its own block rather than the whole run; a session nothing has shown for ten minutes lets go of its conversation and reads it again when shown; the page keeps its status and summary rows when they haven't changed, so the working dots no longer restart on every tick; the git check is made once per folder rather than on every redraw.
- **Session links.** `omux://reveal?tab=<id>` brings a session forward, so notifications and agent monitors in other apps can take you to it. A session can also be found by its Claude Code session id or Codex thread id. A link only selects a session.

### Fixed

- **Codex's self-update no longer eats the first prompt.** When a new Codex is out, its TUI installs it on launch and quits with "Please restart Codex." omux now waits for the input box before typing a prompt into a starting Codex, starts Codex again after the update, and puts a prompt Codex quit on back into the compose box instead of leaving it at "Sending".
- **A crashed omux no longer blocks its Codex conversations.** The Codex app-server omux runs now follows omux out, even after a force quit. One left behind held its conversation's writer lock, and the next omux could only report "thread already has an active writer"; that message now says what to do.
- **Prompts typed while an agent starts arrive in order.** A hand-off and a prompt typed right after a switch raced each other into the agent; now they go one after the other, once the agent is up. An agent that quits before taking a prompt says so instead of leaving the prompt at "Sending".
- **Switching back and forth no longer nests hand-offs.** The "carry on from the last request" line named the previous hand-off prompt; it names the last thing you asked.
- **A prompt sent while Claude Code asks "Switch model?" no longer answers the dialog.** It is held, like behind a permission card, and goes once the dialog is answered. Same for the effort and trust-folder dialogs.
- **Codex from the Dock.** Codex sessions failed with "Couldn't connect to Codex" when omux was launched from the Dock or Finder and `codex` was installed by nvm or another tool that only an interactive shell puts on the PATH; the same PATH broke `claude mcp` and `claude plugin` behind the `/mcp` and `/plugins` actions and the Codex model list. omux now reads the PATH from your interactive shell once at launch and uses it for the tools it runs itself.
- **A prompt typed onto the previous one.** A prompt sent from the compose box while the agent's TUI was busy could have its Return read as a line break, so it stayed in the input box and the next prompt was typed onto it, which is how "restartrestart beta" reached the agent. omux now checks the input box a moment after sending and presses Return again if the prompt is still there.
- **`/remote-control` shows its link.** Claude Code's remote-control status, "active · continue on your phone or at …", is shown in the transcript in place of "Ran /remote-control", with the link clickable, and on its own when a session starts with it on.
- **Opening a folder quit omux.** Finder's "Open in omux", a folder dropped on the Dock icon, `open -a omux <folder>` and `omux://` links made omux quit on macOS 26 (Tahoe), right after adding the folder. SwiftUI closes the main window to route an open event, and closing the main window is how omux quits. The window scene now leaves open events to the app delegate, and a window that was never shown can't quit the app.

## [0.9.1] - 2026-11-01

### Added

- **What ▶ starts.** Settings › Sessions chooses the agent ▶ starts in a plain shell session (Claude Code or Codex); the shell becomes that agent's session. A second setting decides what an agent with no saved conversation does: start fresh, or continue the folder's latest conversation (`claude --continue`). A saved conversation is always resumed exactly.

### Changed

- ▶ brings the session forward and focuses its terminal instead of starting it in the background.
- The ▶ and ■ buttons are smaller and centred on the session's name line.

## [0.9.0] - 2026-11-01

### Added

- **Panes.** Sessions of a project can be arranged in the main area: split a pane right or down with the buttons on its header (a shell in the same folder), drag a session from the sidebar onto a terminal's edge, or right-click it › Show in Pane. Dividers drag; a pane's header drags onto another pane's edge to move it; maximize shows one pane with the layout remembered; closing a pane only closes that pane. Each project has one arrangement, saved with the workspace and restored on launch. View › Tidy Panes evens them out, Clear Panes (⌥⇧⌘S) empties them, ⌥⌘S adds the selected session beside the current one. A new pane always gets usable space: a pane too small to halve sends the new one to the top level as its own column or row. Up to six.
- **The `omux` command in sessions.** Programs in a session can run `omux list`, `status`, `screen`, `new`, `send`, `close` and `wait` to see the project's other sessions, read their screens, and start and steer sessions of their own. A session can send text only to sessions it started, and only inside its own project; every such action shows a banner. The tool talks to the app over an owner-only Unix socket with a per-launch token, and session processes never inherit its descriptors. Settings › Sessions turns it off. See [docs/cli.md](docs/cli.md).
- A session's folder is asked for before an agent starts in a project that has none, and New Project starts with the folder picker. A project with no folder shows one quiet notice instead of an error per session.

### Changed

- The + next to a project opens a shell in the project's folder.
- The right panel opens as narrow as the sidebar and remembers the width you drag it to.
- In pane mode the top bar names the project; each pane carries its own session header.

## [0.8.0] - 2026-10-31

### Added

- **Sessions named after their conversation.** A session that still has a made-up name ("Session 3") takes the topic Claude Code gives the conversation, the way iTerm shows it in the tab. Renaming a session, in the sidebar or the Edit Session sheet, keeps your name from then on. ([#41](https://github.com/onurozcan/omux/pull/41))
- **Close a session from the sidebar.** Hovering a session row turns its status dot into a close button. Worktree sessions still ask before closing. ([#42](https://github.com/onurozcan/omux/pull/42))
- **⌘-click on `Foo.swift:12:4`** opens the file in the preview, the way plain paths do, instead of handing it to the default editor. ([#39](https://github.com/onurozcan/omux/pull/39))

### Changed

- **Closing the main window quits omux**, with the usual confirmation, instead of leaving every session running with no window. The close, minimize and zoom buttons also stay visible on newer macOS, where hiding the toolbar hid them too. ([#43](https://github.com/onurozcan/omux/pull/43))
- **Claude Code and Codex no longer start on their own in the home folder.** An agent started in `~` treats all of it as its project and reads Downloads, Documents, Pictures and Music, so macOS asked for access to each in omux's name. A session without a project folder now opens a shell and shows a banner pointing to Edit Session; starting the agent by hand still works. ([#45](https://github.com/onurozcan/omux/pull/45))
- **Allow picks Claude Code's "Yes"** wherever the highlight is in the prompt. It used to press Return, which took the highlighted row, so a moved highlight could switch the session to "accept edits" or deny the tool. Allow and Deny now appear only for tool prompts, not for plan approval or peer messages, whose first option isn't a plain yes. ([#36](https://github.com/onurozcan/omux/pull/36))
- Review notes that couldn't be sent because the session isn't running are kept, with a banner, instead of dropped. ([#28](https://github.com/onurozcan/omux/pull/28))
- A ⌘-clicked folder or app bundle is shown in Finder instead of opened. ([#39](https://github.com/onurozcan/omux/pull/39))

### Fixed

- A worktree branch name starting with `-`, such as `-D`, made git run `git branch -D <base>` and delete the base branch. Names git rejects are refused before anything runs, and a branch whose folder is already in use (`feat/x` and `feat-x` share one) no longer leaves a stray branch behind. ([#26](https://github.com/onurozcan/omux/pull/26))
- The browser's element picker accepted messages from any page or frame at any time and typed them into the session. It now takes a pick only while you're picking, from the page itself, with control characters removed. ([#34](https://github.com/onurozcan/omux/pull/34))
- A file name with a newline in it could end the typed line and run what followed: in review notes, where the name comes from git, and in files dropped or pasted into a session. Both are escaped now. ([#35](https://github.com/onurozcan/omux/pull/35), [#38](https://github.com/onurozcan/omux/pull/38))
- Invisible Unicode (tag characters, bidi overrides, zero-width spaces, variation selectors) is removed from pasted check logs, so what you read before sending is what the agent gets. ([#40](https://github.com/onurozcan/omux/pull/40))
- A double-click on Codex's Allow also accepted the next pending approval, which you hadn't seen. The buttons now answer only the request they showed. ([#37](https://github.com/onurozcan/omux/pull/37))
- Recent Conversations titled a session started with a skill's slash command after the skill's instructions ("Base directory for this skill: …") instead of what you typed. ([#27](https://github.com/onurozcan/omux/pull/27))
- A pull request result arriving for a session closed while gh ran left a Dock badge nothing could clear. ([#29](https://github.com/onurozcan/omux/pull/29))
- Saving the Edit Session sheet put a Codex session's thread back to the one from when the sheet opened, so a restart resumed the wrong conversation. The ids are written only when "Start a fresh conversation" was pressed. ([#30](https://github.com/onurozcan/omux/pull/30))
- Pressing Start right after New Session or Restart typed the startup command twice, and the second copy became the agent's first prompt. ([#31](https://github.com/onurozcan/omux/pull/31))
- Subagent transcripts showed Claude Code's own reminders as agent text, and forks had no task line. ([#32](https://github.com/onurozcan/omux/pull/32))
- The byte order mark gh puts before a failed log's first line kept that line's timestamp and `##[group]` marker in the pasted log. ([#33](https://github.com/onurozcan/omux/pull/33))

## [0.7.0] - 2026-10-30

### Added

- **Send failing checks to a session.** When a worktree session's pull request has failing checks, "Send Failing Checks to Session" in the pull request chip and the session menu fetches the failed steps' logs of each GitHub Actions check through gh, trims them to the last lines and pastes them into the session without submitting, so you can read them before the agent acts on them. Other checks are listed with their links. ([#6](https://github.com/onurozcan/omux/pull/6))
- **Line counts in the sidebar.** Worktree sessions show their added and removed lines next to the branch. The selected session updates as its files change, the others about once a minute and when you come back to omux.
- **Terminal font size from the keyboard.** ⌘+ (or ⌘=), ⌘− and ⌘0 in the View menu. ([#17](https://github.com/onurozcan/omux/pull/17))

### Changed

- Errors and results of Git actions appear in a banner over the terminal instead of an alert, so they no longer stop what you're doing. Errors stay until dismissed and their text can be selected; results go away on their own. Questions that need an answer are still alerts.

### Fixed

- The Changes tab missed commits and resets in worktree sessions and in sessions in a subfolder of a repository, because Git's files are outside the session's folder there. It also now notices when `git init` runs in a session's folder.
- Four more Changes tab bugs: sessions in a subfolder of a repository got a blank diff, file names that look like patterns (`a*`, `:x`) were read as patterns, staged files before a repository's first commit didn't show, and an untracked symlink to a big file was read in full on every refresh. ([#19](https://github.com/onurozcan/omux/pull/19))
- A worktree setup command ending in `;` or `&` was a shell parse error, so neither the setup nor the session ran. ([#20](https://github.com/onurozcan/omux/pull/20))
- Closing a worktree session whose base branch had been deleted or renamed said the worktree had nothing new, right above the Delete button. It now says the commits couldn't be compared. ([#21](https://github.com/onurozcan/omux/pull/21))
- Text pasted into a session can no longer end the paste early: escape characters are removed inside a bracketed paste, so a file name from a cloned repository can't submit lines after it as commands. ([#22](https://github.com/onurozcan/omux/pull/22))
- The browser's Try Again now loads the address that failed, so it works once a dev server comes up. ([#23](https://github.com/onurozcan/omux/pull/23))
- A missing or crashing `codex` showed a bare CancellationError instead of the message saying to install Codex CLI. ([#24](https://github.com/onurozcan/omux/pull/24))
- A Codex rate limit update with a null field cleared the known 5-hour window and its reset time until the next full read. ([#25](https://github.com/onurozcan/omux/pull/25))
- Opening a folder whose project was saved as `~/code/app` or with a trailing slash created a second project instead of reusing the first. ([#13](https://github.com/onurozcan/omux/pull/13))
- A dropped or pasted file whose name contains `!` failed in the shell with "event not found". ([#15](https://github.com/onurozcan/omux/pull/15))
- `build.sh` kept going after a failed `swift build` and reinstalled the previous binary. It now stops, and a macOS CI workflow builds and tests every pull request. ([#16](https://github.com/onurozcan/omux/pull/16))

## [0.6.1] - 2026-10-30

### Added

- **Drop images into a session from any app.** Dropping image data, or a file promise as Photos and browsers send, saves the image and pastes its path, which Claude Code and Codex read as an attachment. Until now only files could be dropped. ([#8](https://github.com/onurozcan/omux/pull/8))

### Fixed

- A value from a newer version in `workspace.json`, such as an unknown session provider or color, made the whole workspace fail to load and get overwritten with an empty one. Unknown values now decode as unset. Recent conversations with non-ASCII text near the 128 KB read limit no longer go missing from the list. ([#12](https://github.com/onurozcan/omux/pull/12))
- A commit hook that printed more than 64 KB to stderr froze omux for good. Diffs for a file that changed between a symlink and a regular file showed a second file header as content. Session names with `..` or `//` produced branch names git rejects. ([#9](https://github.com/onurozcan/omux/pull/9))
- Option typed the Meta prefix instead of the keyboard layout's character, so ⌥Q on a Turkish layout didn't give "@". Option now composes the layout's character and stays Meta only on keys without one: arrows, ⌥⏎, ⌥⌫, Escape and Tab. ([#11](https://github.com/onurozcan/omux/pull/11))

## [0.6.0] - 2026-10-30

### Added

- **Updates.** omux checks for new versions about once a day with [Sparkle](https://sparkle-project.org) and offers to install them; Help › Check for Updates… checks now. Updates are signed and must pass notarization before they're installed.

## [0.5.1] - 2026-10-30

### Changed

- **Notarized, and a disk image.** Releases are signed with a Developer ID certificate, use the hardened runtime and are notarized by Apple, so the download opens without the right-click › Open step. Each release ships `omux-<version>.dmg` (drag omux to Applications) and the same build as a zip. `./build.sh --dist` makes both.

## [0.5.0] - 2026-10-30

### Added

- **Worktree setup.** A project can have a setup command that runs in each new worktree before the session starts, such as `cp "$OMUX_REPO/.env" . && npm install`, so the files Git ignores and the dependencies are in place before Claude begins. The session's command only starts if setup succeeds. Set it in the New Session in Worktree sheet or in Edit Project. `$OMUX_REPO` points to the main checkout in every worktree session. ([#5](https://github.com/onurozcan/omux/pull/5))
- **Welcome sheet** on first launch, and under Help › Welcome to omux: checks that Claude Code and Codex are installed, turns on notifications, checks the usage limits with an explanation of what they need, and opens a first project.
- **Paste images and drop files into a session.** ⌘V with an image on the clipboard saves it and pastes its path, which Claude Code and Codex read as an attachment; ⌘V with files, or dropping files on the terminal, pastes their paths.
- **Notification style and sound.** Settings › Notifications can play a sound without a banner, and pick which macOS sound.

### Changed

- The usage bar says what's wrong when it can't show limits (no Claude login, API key login, Keychain access denied, login expired) and clicking it retries. The old text was "Not signed in to Claude Code" for all of them.

## [0.4.0] - 2026-10-30

### Added

- **Codex sessions.** A project or session can run [Codex](https://developers.openai.com/codex/cli) instead of Claude Code: pick the agent in the project or session settings, in the worktree sheet, or with File › New Codex Session. omux starts a private Codex app-server per session, so a Codex session keeps its conversation across relaunches, shows its status, Allow/Deny for command and file-change approvals, its subagents and their transcripts, recent Codex conversations (⇧⌘O) and Codex usage limits. Needs Codex CLI 0.165 or later as `codex`. ([#7](https://github.com/onurozcan/omux/pull/7))
- **Beta builds.** `./build.sh --beta` installs "omux Beta" next to the release app, with its own preferences and workspace, for trying a branch. It starts with the release app's settings.

### Changed

- Pressing ▶ on a Claude session that has no conversation yet starts one pinned to the session's id, instead of continuing the folder's most recent conversation.

### Fixed

- The sidebar's new session, open folder, recent conversations and settings buttons didn't respond to clicks: the session list extended up under them.
- The session header and the right panel's tabs sat below the title bar instead of level with the sidebar's buttons.
- 0.3.0 kept an invisible window toolbar so the window buttons show on every macOS version, which pushed the content down. The toolbar is hidden again and the buttons are kept visible directly.

## [0.3.0] - 2026-10-29

### Added

- **Pull request status** for worktree sessions, through the GitHub CLI. The sidebar and header show the pull request's number and state (checks running or failing, changes requested, approved, merged), the header chip lists each check, and the session asks for your attention when checks fail, a review arrives or the pull request is merged. Without `gh`, nothing changes. ([#2](https://github.com/onurozcan/omux/pull/2))
- **Clean up merged worktrees.** When a worktree session's pull request is merged, the sidebar, the session menu and the pull request chip offer to close the session and delete its worktree and branch. Closing a merged session says so instead of listing commits that a squash merge leaves behind. ([#3](https://github.com/onurozcan/omux/pull/3))
- **Notifications.** A macOS notification when a session you aren't looking at needs you, such as a tool permission. Clicking it opens the session. Optional notifications when a session finishes, and for notifications programs send with OSC 9 or OSC 777, such as Claude Code's (and its plugins') when its notification channel is `ghostty` or `iterm2`. Each kind can be turned off in Settings › Notifications. ([#4](https://github.com/onurozcan/omux/pull/4))

### Fixed

- The window's close, minimize and full screen buttons were missing on some macOS versions.
- Scanning a session's output for file paths and local URLs read the terminal from a background thread ([#1](https://github.com/onurozcan/omux/issues/1)).

## [0.2.0] - 2026-10-28

### Added

- **Worktree sessions** (⌥⌘T). A session can get its own Git branch and folder, next to the repo in `<repo>.worktrees/<branch>`, so parallel sessions don't touch each other's files. A project setting makes it the default for new sessions. Right-click a worktree session to create a pull request, merge it into its base branch or open its folder. Closing one asks whether to keep or delete the worktree.
- **Tabs in the right panel:** Files (⌥⌘1), Changes (⌥⌘2) and Browser (⌥⌘3).
- **Changes tab.** Shows the session's diff: against the base branch for worktree sessions, uncommitted changes otherwise. Click a line to leave a note, then send all notes to Claude in one message.
- **Browser tab.** A web view per session that opens the local server the session prints, such as `localhost:3000`. The pick button adds an element's HTML, styles and a screenshot to the prompt.
- **Allow and Deny** in the sidebar and the session header when Claude asks for a tool permission, so you can answer without switching sessions.
- **Subagents.** The selected session lists its running subagents and what each one is doing. Other sessions show a count. The header's agents button lists them all, and clicking one opens its live transcript.

### Fixed

- Restarting a session could mark it as stopped when the old terminal's exit arrived after the new one started.

## [0.1.0] - 2026-10-27

First public release.

- Projects and sessions in a sidebar, with drag to reorder, rename and colors.
- Claude conversations that resume after you quit and reopen omux.
- Live status for each session (working, needs you, done) and a Dock badge for sessions waiting on you.
- Files panel that previews Markdown, code and text, images, PDFs, audio, video and anything Quick Look can show.
- Recent Claude conversations (⇧⌘O), Claude plan usage limits in the sidebar, themes, terminal font settings and a quick switcher (⌘K).
- Open folders from Finder's "Open in omux" service, the Dock icon or `open -a omux <folder>`.

[0.6.1]: https://github.com/onurozcan/omux/compare/v0.6.0...v0.6.1
[0.6.0]: https://github.com/onurozcan/omux/compare/v0.5.1...v0.6.0
[0.5.1]: https://github.com/onurozcan/omux/compare/v0.5.0...v0.5.1
[0.5.0]: https://github.com/onurozcan/omux/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/onurozcan/omux/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/onurozcan/omux/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/onurozcan/omux/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/onurozcan/omux/releases/tag/v0.1.0
