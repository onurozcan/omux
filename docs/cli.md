# The `omux` command

By default, omux puts the `omux` command on the PATH of local project sessions. Programs in the session, Claude Code and Codex included, use it to see other sessions in the project and start sessions of their own.

```
omux list                          sessions of this project, with their state
omux status [session]              one session's state (default: this one)
omux screen [session] [-n LINES]   the last lines on a session's screen (default 40, max 500)
omux send SESSION TEXT… [--submit] type text into a session you started; --submit presses Return
omux send SESSION - [--submit]     the text comes from stdin
omux new [--name NAME] [--dir DIR] [--provider claude|codex|shell]
                                   start a session in this project; prints its id
omux close SESSION                 close a session you started
omux wait [session] [--for STATE,…] [--timeout SECONDS]
                                   block until the session reaches one of the states
omux --json …                      machine-readable output
```

A session is addressed by its id or its exact name. States are the agent's `idle`, `working`, `done`, `blocked` and `error`, plus `running` for a shell with no agent status and `stopped` for a session nothing runs in. `wait` defaults to `blocked,done,error,stopped` and a timeout of 600 seconds.

An agent that wants a helper, for example:

```sh
id=$(omux new --name "Tests" --provider claude --json | jq -r .session.id)
omux send "$id" "Run the test suite and fix what fails. Don't touch files outside tests/." --submit
omux wait "$id"
omux screen "$id" -n 60
```

## Tools for the agents in a project

**Let agents use omux** in a project's settings gives its Claude Code and Codex sessions omux's own tools, over `omux mcp session`. It is off by default and only for projects on this Mac. Restart the sessions to apply a change.

- **Pages.** Open a page of a server on this Mac (`localhost`) or an HTML file of the project in the session's Browser, and read its title, text and script errors, or take a screenshot. Pages on the web are refused, and agents can't click or type in a page.
- **Showing you things.** Show a file of the project or the session's changes, and send a notification, at most one a minute. Nothing comes to the front while you look at another session.
- **Notes.** Read the project's notes and add to the end of them.
- **Sessions.** List the project's sessions, read their latest messages and wait for one to finish. An agent can start up to four sessions and send messages to the ones it started; the agent asks you before each. A session started this way can't start more.

## Default project commands

- **Read** the list, status and screens of sessions in the same project.
- **Start** sessions in its own project, inside the project's folder. Claude Code, Codex or a plain shell. Never a custom command.
- **Send text to and close** only the sessions it started itself, and itself. It cannot type into a session you are driving, or into a sibling another session started.
- These commands stay in the caller’s project.

## When omux asks you

An agent's permission rules cover the commands it runs, not what is typed somewhere else. So omux asks you itself, in the same card as the agent's own requests, before an agent:

- opens a shell,
- types into a shell or another program,
- sends an agent it started one of its commands, or a line for its shell (text that starts with `/`, `!`, `#` or `>`),
- writes in its own message box, where the text would read as yours.

The card shows the text exactly as it will be typed, with invisible characters written out. **Allow once** lets this one through. **Always allow in Server** stops the questions for that session until you quit omux. The command waits for your answer, up to ten minutes. When you deny it, the agent is told so.

omux doesn't ask a second time for words you have just read and allowed on the agent's own card, such as `omux send Server 'npm test' --submit`. It doesn't ask for commands you type at the prompt of a shell yourself. And a message to an agent goes through without a question: that agent follows its own permission rules with it. It gets the message once it is up, so nothing meant for an agent runs in its shell.

Each of these shows up as a banner in omux: "API → Tests: Run the test suite…", "API started Tests", "API closed Tests".

## How it is secured

- The tool is only on the PATH of sessions omux starts. It isn't installed anywhere else.
- The app listens on a Unix socket with mode 0600 inside a 0700 folder under your private temporary directory. The folder name includes the app’s process ID.
- Every connection is checked to come from your user id.
- Every request carries a token that is generated at launch and reaches programs only through the environment of sessions omux starts. A program that isn't in such a session has no token.
- Requests are one line of JSON, read within two seconds and one megabyte, answered with one line of JSON. Nothing is executed on the app side: the request names a session and an action, and the app does the same thing it would for a click.
- Text sent to a session goes through the same paste path as ⌘V, so escape sequences in it can't end the paste early.
- A request you were asked about is looked at again when you answer. If the session is another one by then, or its agent has quit meanwhile, nothing is typed.
- Settings › Sessions › "Give sessions the omux command" turns it off. Sessions started after that get no tool, no token and no socket, and the app refuses every request.

The parent and child relationships from `omux new` last for one app launch. Restored sessions are no longer children.
