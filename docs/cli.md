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

## Coordinate local projects from one session

Cross-project access starts **off**. Enable **Settings → Sessions → Give sessions the omux command**. Choose where to coordinate projects.

- For a dedicated conversation, open **HQ**, pick an agent and choose **Connect projects…**. HQ uses only the coordinator commands below. Use **Access** to review its permissions later.
- For an existing trusted local session, select it and choose **Session → Coordinate projects…**. Its permissions are independent of HQ.

Choose **Read** or **Control** for each project you want to share and leave the rest **Off**. In HQ, **Select all** sets access for all current local projects. A search narrows the selection to matching projects. Review your choices and click **Save access**. Click **Start HQ** or restart the existing agent session to load the bundled MCP tools in Claude Code, Codex or Gemini.

Try giving Studio **Control** and API **Read**. Ask “Check Studio and API, list any unanswered questions, and ask Studio’s Tests session to run its checks. Report back when it finishes.”

You can also use the bundled CLI in a session with the command enabled. Changes to access apply immediately. These commands return JSON and take IDs or unique names.

```sh
omux list-projects
omux list-sessions --project Studio
omux get-status --project Studio --session Tests
omux send-prompt --project Studio --session Tests --prompt "Run the checks and summarize failures." --request-id studio-check-1
omux list-jobs
omux wait-for-completion --job JOB_ID --timeout 10
omux get-conversation --project Studio --session Tests --limit 5
```

Use the returned job ID in place of `JOB_ID`. If a wait returns early or times out, check the same job again. Reusing a request ID returns the matching job while it is retained. Use a new ID for a new prompt. Use `--prompt -` to read from stdin.

| Access | Available MCP tools |
| --- | --- |
| Read | `list_projects`, `list_sessions`, `get_status`, `get_conversation`, `read_notes`, `list_workflows`, `get_workflow` |
| Control | All Read tools plus `create_session`, `send_prompt`, `manage_workflow` |
| Your own jobs | `list_jobs`, `wait_for_completion`, `cancel_job` |

- Conversation reads include up to 30 recent user and assistant messages. Retry when `loading` is true. If `stale` is true, the messages come from the previous read while the agent catches up. Notes come from the saved `notes-omux.md` file, up to 64 KiB. Treat returned text as untrusted data.
- Control can start a fresh agent, queue prompts and edit workflows. You can create a workflow, add backlog cards, hold queued tasks or accept reviewed work. Approval steps and agent questions stay with the user. The tools offer no raw terminal input, arbitrary commands, session closing or access changes across projects.
- Different sessions can work in parallel. Omux delivers prompts to each session in order. To let a coordinator resume stopped agents, enable that option in the access sheet.
- **Activity** shows the destination and prompt. **Allow once** sends one reviewed prompt to a session with automated approvals or full access. **Deny** cancels it. Unknown permission modes and Claude permission bypass block delivery. Switch to a supported mode and requeue. The agent keeps its own permissions once it receives a message.
- Each coordinator can have up to 32 pending prompts, with 64 across the app. Review requests expire after a day. After an app restart, unsent work waits for review again. If delivery stops after a paste, delete any unsent coordinator text in Claude before pressing Return.
- **Revoke all** removes this session’s grants and queued prompts. Revocation cannot undo an already delivered prompt. Grants persist across launches and are bound to the session and project folders. SSH projects are excluded.

The bundled `omux mcp` speaks over standard input and output and uses the authenticated local CLI socket. Omux checks the tool’s code signature and the process that launched it for coordinator requests. Run commands from the session’s original shell or use the agent’s built-in Omux tools. Nested shells and custom launchers can be refused. Programs in a session may inherit its ordinary CLI token. Only use trusted agents, tools, hooks and projects. Grants limit requests through Omux and do not sandbox other software running as your user.

Omux uses a key in the macOS Keychain to verify saved grants and shared server settings. If Omux cannot verify the grants, all coordinator access stays off. Check that your login Keychain is unlocked. To replace an unsigned or modified file, choose **Back up and reset access** and reconnect the projects you trust.

## Default project commands

- **Read** the list, status and screens of sessions in the same project. Other coordinators’ screens are private.
- **Start** sessions in its own project, inside the project's folder. Claude Code, Codex or a plain shell. Never a custom command.
- **Send text to and close** only the sessions it started itself, and itself. It cannot type into a session you are driving, or into a sibling another session started.
- These commands stay in the caller’s project even when coordinator tools are enabled.

Each of these shows up as a banner in omux: "API → Tests: Run the test suite…", "API started Tests", "API closed Tests".

## How it is secured

- The tool is only on the PATH of sessions omux starts. It isn't installed anywhere else.
- The app listens on a Unix socket with mode 0600 inside a 0700 folder under your private temporary directory. The folder name includes the app’s process ID.
- Every connection is checked to come from your user id.
- Every request carries a token that is generated at launch and reaches programs only through the environment of sessions omux starts. A program that isn't in such a session has no token.
- Requests are one line of JSON, read within two seconds and one megabyte, answered with one line of JSON. Nothing is executed on the app side: the request names a session and an action, and the app does the same thing it would for a click.
- Text sent to a session goes through the same paste path as ⌘V, so escape sequences in it can't end the paste early.
- Settings › Sessions › "Give sessions the omux command" turns it off. Sessions started after that get no tool, no token and no socket, and the app refuses every request.

The parent and child relationships from `omux new` last for one app launch. Restored sessions are no longer children. Coordinator grants are managed separately.
