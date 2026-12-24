# Where Corc Keeps Its Data

Corc keeps little data of its own. Choose Help ▸ Show Data Folder, or the same button in Settings ▸ General, to show its folder in Finder.

| What | Where |
|---|---|
| Saved agent sessions, for Relaunch and Own copy records | `~/Library/Application Support/corc-the-cyborg/agent-sessions.json` |
| An empty folder for usage and sign-in checks | `~/Library/Application Support/corc-the-cyborg/usage-probe` |
| Each agent's sessions, readings and saved handoffs | `~/Library/Application Support/corc-the-cyborg/agents/<agent id>/` |
| Messages between agents, one folder per project | `~/Library/Application Support/corc-the-cyborg/messages/<project code>/` |
| The socket agents use to reach Corc | `~/Library/Application Support/corc-the-cyborg/run/` |
| Whether Corc wrote its file in each Codex folder | `~/Library/Application Support/corc-the-cyborg/codex-message-tools-file.json` |
| Corc's one file in a Codex folder, once Codex typing is on | `corc-message-tools.config.toml` in that folder, such as `~/.codex`. See **Codex File** in [Settings](settings.md) |
| What a Codex session showed at a usage limit | `~/Library/Application Support/corc-the-cyborg/codex-limit-screens/` |
| Usage-limit waits Corc keeps, so a session you relaunch can still resume after the reset | `~/Library/Application Support/corc-the-cyborg/limit-waits.json` |
| Recent projects and their editor tabs (file paths only, up to 30 each), Settings, usage choices, window size and the last Codex version check | `~/Library/Preferences/dev.commandos.app.plist` |
| Own copies, and the copies playbook runs use | Next to each repository, in `<repo>.worktrees`, with `cos/` branches in the repository |
| Playbooks | In each project, in `.commandos/playbooks/<folder name>/` |
| Which playbooks are on, and Pause All Schedules | `~/Library/Application Support/corc-the-cyborg/playbooks/state.json` |
| Playbook reports, findings and run logs | `~/Library/Application Support/corc-the-cyborg/playbooks/<project>-<code>/<folder name>/` |

## Saved agent sessions

`agent-sessions.json` is the only record of which agents ran and which Own copies Corc made. Do not delete it. Without it:

- Previous sessions and Relaunch forget every agent.
- Existing Own copies show "No saved session" in the Worktrees sheet and leave the Git panel's Showing: picker. You can still remove a clean one there, but its branch stays.

If the file cannot be read, Corc says so. It then makes no Own copies, and new agents are not saved for Relaunch.

## Agents, handoffs and messages

Each agent Corc launched has its own folder in `agents/`:

- `journal/lineage.log` records each session of the agent: which one is current, and each rotation step. History reads it.
- `signals.jsonl` holds what the agent's hooks and status line reported: its turns and its context readings. At 8 MB it rolls over once to `signals.1.jsonl`.
- `handoffs/` keeps every handoff, named by session number and UTC time, like `2-20261008-141503-120.md`. The first prompt a fresh session got ends in `-kickoff.md`. Show Handoff opens the newest handoff. These files never go in your project.
- `replies/` holds a session's final reply when Corc needs all of it: a handoff, or a fresh session's confirmation. Corc reads the file once, a few seconds later, then removes it. A file it never reads is removed later. The folder keeps 8 files at most.
- `agent.lock` makes sure only one copy of Corc writes the agent.

`messages/<project code>/ledger.log` keeps every message between the project's agents and its state. `<project code>` keeps projects apart.

`run/agent.sock` is how the `commandos` tool reaches Corc. If that path is too long, the socket is in `/private/tmp` instead.

Only your user can read these folders. Handoffs, replies and messages can hold your code and what agents wrote. See [Context and Rotation](context-and-rotation.md) and [Agent Messages](agent-messages.md).

## Codex limit screens

When a Codex session reports a usage limit, Corc saves one small text file in `codex-limit-screens/`. It holds what the session's pane showed at that moment and the limit lines of Codex's log, so Corc can learn what Codex's limit screen looks like. Corc saves it whether or not Codex typing is on, and it never types anything for it. A Claude session never makes one. Each session saves one or two files per limit, and a failed turn whose error names another limit, such as a rate limit, saves at most once an hour.

The file stays on this Mac, and Corc sends it nowhere. The rows can include whatever the session was showing, such as your prompt or your code. Only your user can read the file. Corc deletes each file after 30 days and keeps at most 40. You can delete them yourself at any time.

## Usage-limit waits

While a session waits for its usage limit to reset, Corc keeps that wait in `limit-waits.json`. If Corc quits, crashes or updates, or your Mac restarts, a session you relaunch can still resume after the reset. The file holds the session's agent and conversation ids, its account, and times. It holds no prompts or code. Only your user can read it. Corc removes a wait when it ends, when you close its pane, and a day after its reset.

## Playbook reports

The `playbooks/` folder holds:

- `state.json`, which keeps which playbooks are on. It is not in your project on purpose: turning a playbook on never changes your files, and an agent can't turn one on by editing a file.
- `scheduler.lock`, which makes sure only one copy of Corc runs the playbooks.
- A folder for each playbook, named after its project and its folder name. `<code>` keeps two projects with the same folder name apart.

In each playbook's folder:

- `ledger.json` keeps every finding across runs, with its id.
- `runs/` has one folder per run, named by its date and time. It holds up to five files: `report.md`, `findings.json`, `run.json`, `prompt.md` and `agent.log`. A skipped run has only `run.json`.
- `prompt.md` is the plain prompt. When Codex playbooks are on and the prompt has a `$`, a Codex run gets it with a note first and an invisible character (U+2060) after each `$`, so Codex does not read `$name` as a skill. `prompt.md` keeps the prompt without them.
- `agent.log` holds the agent's whole stream, including the text of the files it read.

Reports and logs can hold real paths, your code, and secrets that a security audit found. Only your user can read these folders. Corc never puts them in a repository. Each run sends the open findings' titles and locations to Claude again, in its prompt. Deleting a playbook's folder in the project does not delete its reports here. See [Playbooks](playbooks.md).

## What Corc does not keep

- No passwords, keys or Keychain items, except what a playbook's report or log copied from your code. Each CLI keeps its own sign-in: Claude Code in the macOS Keychain, and Codex in its folder, such as `~/.codex`, or in the system keyring. Corc writes one file to a CLI's folder, `corc-message-tools.config.toml` in Codex's, and only once Codex typing is on. It holds no sign-in. The CLIs it runs keep their own files there.
- No caches.

## The data folder's new name

Until the rename, the data folder was `~/Library/Application Support/CommandOS`. Corc's first start renames it to `corc-the-cyborg` in one step. It never copies or deletes anything:

- It leaves a link named `CommandOS` that points to `corc-the-cyborg`, so old paths still work. Do not delete the folder the link points to.
- It writes `migration/rename-2026.json` in the folder. It says when the folder moved, and lets Corc switch to the Corc theme once.
- If another copy of the app is open, it waits until the next start.
- If both names hold a folder, or the old name holds something it did not make, it moves nothing and tells you. With two folders, it uses the old one, unless `corc-the-cyborg` holds the record of the move. Otherwise it uses `corc-the-cyborg`, and makes a new, empty one if it is not there. If the old name is a link and your data is where it points, quit Corc and put that folder back at the old name. See [Troubleshooting](troubleshooting.md).

Installs keep their backups in `~/Library/Application Support/corc-the-cyborg-backups`. Backups from before the rename stay in `CommandOS Backups`; use the newest backup to go back.

## Logs

Corc writes a few messages to the macOS log. To see them, open Console and search for `Corc`, or for `dev.commandos.app`.
