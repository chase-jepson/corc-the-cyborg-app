# Troubleshooting

Find what you see, then follow the fix.

## Launch is greyed out

| Message | Fix |
|---|---|
| "Claude is signed out." or "Claude isn't signed in to a plan." | Launch is off while the form asks. Click **Sign In to Claude…**, or **Use Codex** when the form offers it. See "New Session asks you to sign in" below. To run the CLI anyway, launch a **Shell** and run `claude` there. It uses your Personal account folder by default. |
| "Claude isn't installed. Restart Corc after you install it." | Click **Install Claude…**, install the CLI where Corc looks, then restart Corc. Or click **Use Codex** when the form offers it. See [Agents and Accounts](agents-and-accounts.md). |
| "No Codex account on this Mac. Restart Corc after you set one up." | Click **Set Up Codex…**, run Codex once and sign in, then restart Corc. |
| "The folder of app is missing, so no session can start here." | Here app is the project's name. Reconnect the drive or move the folder back. See [Projects](projects.md). |
| "Creating copy…" or "Waiting for another copy to finish…" above the grid | Wait while git makes the Own copy. |
| "Enter a program name, like zsh." | Type one program name in the Command field. |
| "Program name only — no arguments or spaces." | Remove the arguments: use `zsh`, not `zsh -l`. For a command with arguments, launch `zsh` and type the command there. |
| "Program name only, not a path — zsh, not /bin/zsh." | Remove the path. Corc finds the program on your PATH. |

## "Couldn't find … on this Mac."

No program with that name is on your PATH. Check the spelling. If you just installed the program, restart Corc: it reads your PATH once, when it starts.

## New Session asks you to sign in

New Session and the Agents… sheet ask when Corc knows your provider is not ready. See [Agents and Accounts](agents-and-accounts.md).

| Message | What it means | Fix |
|---|---|---|
| "Claude is signed out." | The sign-in check found no one signed in. | Click **Sign In to Claude…**, then finish in that session and your browser. |
| "Claude isn't signed in to a plan." | The CLI is signed in with an API key only, or usage says it is not signed in to a plan. | Click **Sign In to Claude…** and sign in with the account that has your plan. |
| "Codex is signed out. This session stays on Claude." | Codex stopped being ready after the form opened, so **Use Codex** did not switch. | Sign in to Codex, or open the form again to see what it offers now. |
| "A Claude sign-in is already open in “app”." | That account's sign-in session runs in another project. | Click **Go to “app”** to finish it there, or **Start a New Sign-In Here**. |
| "The last Claude sign-in is still closing. Try again in a moment." | Corc is closing the old sign-in session for a new one. | Wait a moment, then click **Sign In to Claude…** again. If it never ends, quit the leftover `claude` process in Activity Monitor, or restart your Mac, then click **Sign In to Claude…** again. |
| "The old Claude sign-in in “app” didn't stop, so no new one started." | The old sign-in session did not end when Corc closed it. Corc holds new Claude sign-ins until its programs end. | Wait, then click **Sign In to Claude…** again. Until those programs end, it says "The last Claude sign-in is still closing." |

- To start this session on the other provider instead, click **Use Codex** (or **Use Claude**) when the form offers it. It shows only when that provider is ready.
- If you signed in from Terminal, open Settings ▸ Agents. Corc then checks again. With usage on, **Refresh Now** for usage checks again too.
- With an API key in your login environment, an agent may bill API credit instead of your plan. See [Agents and Accounts](agents-and-accounts.md).

## Codex says the model is not supported

Use a full model name, like `gpt-6-sol`, not a short name like `sol`. In Settings ▸ Agents, the Codex model picker offers full names only.

## Codex asks whether to trust a folder

A Codex agent can ask whether to trust its folder before it starts work. This can happen in a git repository Codex does not know yet. Answer it in the session before you type a prompt. Until you answer, your keys go to that question. Corc does not answer it for you.

- Codex 0.161.0 does not ask in a folder that is not a git repository.
- It trusts an Own copy, and any folder inside a repository, through the main repository. Once you trust the main repository, they do not ask. If an Own copy asks, your answer applies to the main repository.
- When a fresh Codex session takes over from another one, Corc starts it only where Codex's settings trust the folder or its main repository. The folder's own setting comes first, as in Codex: a folder Codex trusts starts even when its repository is set to untrusted, and a folder set to untrusted never starts. Anywhere else, the handoff stops and says "Open this folder once in Codex first." In a folder that isn't in a git repository, opening it in Codex can't help, so the handoff says what can: a git repository Codex trusts, or the folder listed as trusted in Codex's config.toml.
- Corc reads these settings where Codex 0.161.0 does: your Codex `config.toml`, the Mac's `/etc/codex/config.toml`, and the Mac's `/etc/codex/managed_config.toml`, which wins over both. If Corc can't read one of them, or a device management profile sets Codex's config, the handoff stops.
- A session that uses Corc's file also reads that file, and Codex saves a folder you trust there. See **Codex File** in [Settings](settings.md).

## Codex offers an update

Codex sessions that Corc starts skip Codex's update check, so no update dialog shows in them. Codex that you start yourself, for example by typing `codex` in a shell session, can still show the dialog as it starts. Until you answer, your keys go to that dialog. The update option upgrades Codex from inside that session, for example with Homebrew. Choose to skip it if you are in the middle of work. A new Codex version can change what Corc relies on, such as Relaunch, so update when you have time to check that a Codex session still relaunches.

## My PATH, alias or new CLI is missing

Corc reads your login environment and looks for CLIs when it starts. Restart Corc after you change `~/.zprofile` or `~/.zshrc`, or install a CLI. Aliases and shell functions do not work in the Command field. Launch `zsh` and use them there.

## Settings ▸ Agents shows a Login Shell note

To read your login environment, Corc starts your login shell when it starts. If the shell does not report its environment within 10 seconds, or fails, agents, shells and git use Corc's basic environment instead. Settings ▸ Agents then shows a **Login Shell** note that says why. PATH and your profile's exports may be missing.

If the shell was only slow, Corc tries once more in the background and gives it up to a minute. If that works, the note goes away. Agents, shells and git that start after that get your full environment. Sessions already open keep the basic one. Start a new session to get the full environment.

If the note stays, look in `~/.zprofile` and `~/.zshrc` for a step that is slow or fails, then restart Corc.

## macOS asks whether Corc the Cyborg can use a folder

macOS asks the first time Corc uses files in your Downloads, Documents or Desktop folder, or on a removable or network volume. Agents, their tools and shells that you start in Corc count as Corc the Cyborg, so the prompt often comes from an agent's command. Click **Allow** to let Corc and what you started in it use that place. **Don't Allow** keeps them all out of it: a command there fails, and nothing else changes. To change your answer, open System Settings ▸ Privacy & Security ▸ Files & Folders.

## No waiting notifications

- While Corc is in front, including its Help and Settings windows, they never come for sessions on screen. Agents in another project, hidden behind a maximized session or the Single layout, or in a minimized or closed window still send them.
- Only agents send them, and only after the agent was Working.
- The end of a turn Corc started for a rotation sends none. See [Context and Rotation](context-and-rotation.md).
- Check Settings ▸ Notifications & Usage ▸ **Notify when an agent is waiting**.
- Check System Settings ▸ Notifications ▸ Corc the Cyborg.

See [Notifications](notifications.md).

## Usage says unavailable, unknown or stale

- "Usage unavailable — not signed in": sign in with that CLI account. When New Session asks, **Sign In to Claude…** (or **Sign In to Codex…**) runs the CLI's own sign-in.
- "Usage unavailable — rate limited" or "no answer": wait. Corc tries again by itself, waiting longer each time.
- Grey bars mean the last reading is old. Click the refresh button next to Usage.

## An Own copy will not start

| Message | Fix |
|---|---|
| "This project folder isn't inside a git repository, so it can't get its own copy." | Use Your folder, or make the folder a git repository. |
| "This repository has no commits yet. Make a first commit, then try again." | Make a first commit. |
| "Your git (…) is too old. Own copies need git 2.36 or newer." | Update git. |
| "A folder already exists at …" or "Git won't accept … as a branch name." | Pick a different name. |

## A playbook did not run

Schedules run only while Corc is open. Select the playbook in the Playbooks window, then click its last run to see why.

| Message | Fix |
|---|---|
| "Usage is off. Scheduled runs skip until usage is on." | Click **Usage** in the toolbar, then **Show Usage**. |
| "Usage for Claude Personal is not fresh." | Check the account's usage row. See [Usage and Launch Advice](usage-and-launch-advice.md). |
| "Claude Personal is at 52% of its 5-hour window (limit 50%)." | Wait for the next scheduled time, or use Run Now. |
| "4 scheduled runs already ran today." | Wait until tomorrow, or use Run Now. |
| "Corc has not verified claude 2.2.0 for audits" | Claude Code updated to a version Corc has not checked. Playbooks can't run until Corc supports it. Each run counts as failed, so 2 in a row pause the playbook. |
| "Target not found at …" | A path in the `target` line is not in the last commit. Fix the line, or commit the path. Docs drift needs `docs/` and `README.md`. The run counts as failed. |
| "Copy not clean after create." | Something, like a git hook, changed the new copy. Check the kept copy, then remove it in the Worktrees sheet. |
| "The prompt is … KB, over the 400 KB limit." | Shorten the playbook or its reference files. |
| "This Mac has no account this playbook can use." | Set up the account the `account` line names, or use `account: auto`. |
| "Another copy of Corc runs the playbooks, so this one changes nothing. Use that one, or quit it and try again." | Use the other copy of Corc, or quit it. |

For a playbook that shows Invalid, the detail pane says what is wrong in its `PLAYBOOK.md`, with the line when there is one. If the window says "The Playbooks state file can't be read", click **Move Aside and Start Fresh**. See [Playbooks](playbooks.md).

## Relaunch fails

The red banner says why. Do what it says. Common causes: the conversation is already open in Corc or in another window, or its Own copy was removed.

## "Automation paused: Claude … changed in a way Corc can't read"

A Claude update changed what Corc reads from the session, and the pane names the change. Corc types nothing into that pane: no rotation, no messages. Rotation, Start Fresh Session and Hand Off are off there; Relaunch still starts the session over. The context meter still works, as an estimate. Each pane checks its own session, so other panes may keep working. Corc needs an update to read that Claude version. See [Context and Rotation](context-and-rotation.md).

## A rotation didn't finish

The banner says why, like "Rotation didn't finish: no handoff in 10 min. This session keeps working." The old session keeps working, with its conversation and messages. Click **Try Again**. After 2 failures in a row, automatic rotation waits for **Try Again**.

- "You typed in this session — rotation stopped." means you typed in the pane during the rotation. Click **Try Again** when you are done.
- "You have text typed in this session that isn't sent …" means the pane still holds text you typed. Send it, then click **Try Again**. Corc sees the empty input box: text you typed and then deleted stops holding the rotation a second later. Any other key you pressed there, like an arrow, Tab or Esc, holds it until you send your next message.
- "Waiting for git to finish in this folder." means a git command holds the folder's lock. The rotation goes on when git finishes.
- "Context is full." means Claude can't take more input. Click **Start Fresh Session**, or run `/compact` in the pane yourself.
- "this session ended during its handoff turn" means the old session's CLI exited before it wrote its handoff. Relaunch it.
- "Corc couldn't read this session's processes in time" means the last look before the switch got no answer, so nothing was stopped. Click **Try Again**.

## A message from another agent doesn't arrive

A message that never shows up is usually waiting. Point at `✉ 1` in the recipient's header to see why it waits. A new or relaunched session takes messages a few seconds after it starts, once Corc sees its empty input box. Messages to Codex sessions wait until you turn on **Type into Codex sessions** in **Settings** ▸ **Automation**. **Deliver Now** lets you manually send through your unsent text, Corc's earlier text still in the input box, an earlier input Corc couldn't confirm, the 10-turns-in-a-row hold, a Codex sub-agent Corc can't tell has ended, or a fresh session's Plan-mode wait. If text may already be in the box, Corc asks you to confirm that it can go with the message. If nothing else holds the message, open **Agents** ▸ **Messages** and click **Deliver Now**. See [Agent Messages](agent-messages.md).

## Claude asks before each commandos tool

Your own Claude setup may already define a tool server named `commandos`, for example in a `.mcp.json` file or in Claude's `.claude.json`. Corc then does not pre-approve its message tools, so Claude asks each time. **Agents** ▸ **Messages** says so. Corc does the same when it can't read those files. Rename or remove every `commandos` server in your setup — one under any project in `.claude.json` counts. Then relaunch the agent. The first relaunch may still use Corc's earlier check. If Claude still asks, relaunch it once more.

## Codex's /recap says "Could not generate a recap."

Corc's file in your Codex folder keeps `/recap` and conversation titles working in Codex sessions with Corc's message tools. See **Codex File** in [Settings](settings.md). Without that file, because you removed it, a different file has its name, or Corc can't write in that folder, `/recap` says "Could not generate a recap. Please try again." Codex's automatic recap, after half an hour away, fails the same way, without a word, and the session gets no conversation title. A recap and a title each run in a side conversation with every tool server turned off. Turning the servers off there also drops the `commandos` server that Corc adds at launch, so the side conversation can't start. No model runs, and no usage is spent. If you removed it, or Corc can't write there, **Add the File Again** in Settings ▸ Automation tries again. If a different file has its name, move that file away first. A file that defines its own `commandos` server also keeps the session from getting Corc's tools. A Codex session without Corc's message tools recaps as usual. See [Agent Messages](agent-messages.md).

## A session at its usage limit doesn't continue

Claude goes on by itself only if its own auto-continue setting is on. If the banner says "Claude is waiting at its limit screen — choose in the pane.", choose in the pane. Corc never types into a Claude session at its limit. After a Codex limit resets, Corc may type `continue` or `/goal resume` once. If the banner says Corc did not type the line, you can type it yourself in the pane. To resume a goal, type `/goal resume`. If Corc stopped before sending Return, check the input box for partial text. If Return was attempted but no turn was confirmed, check both the pane and its input box before trying again. See [Usage Limits](usage-limits.md).

## A project shows Folder Not Found

Reconnect the drive or move the folder back, then switch back to Corc. Or remove the project from the list. See [Projects](projects.md).

## The main window is gone

Choose Window ▸ Corc the Cyborg. Closing the window does not stop your sessions.

## Corc did not move its data folder

Corc's first start renames the data folder from `CommandOS` to `corc-the-cyborg`, in `~/Library/Application Support`. If that cannot run safely, Corc moves nothing and says why when it starts:

- **Another copy is open.** Quit the other copy of Corc, then start Corc again. It tries at every start.
- **It found two data folders.** Quit Corc. Click **Show in Finder** in the notice, or open `~/Library/Application Support` in Finder. Keep the one that holds your data. If both do, keep the newer one: compare the Date Modified of `agent-sessions.json` in each folder. Corc saves that file each time you launch an agent. Move the other one out of Application Support, to the Desktop for example. Do not merge them. Then start Corc again: with only `CommandOS` left, it renames it; with only `corc-the-cyborg` left, it makes the link.
- **`CommandOS` is not a data folder it made**, or **`corc-the-cyborg` is not a folder.** Corc never changes `CommandOS` or follows it. If you made it, quit Corc and move it out of Application Support. If `CommandOS` is a link and your data is where it points, put that folder back at `CommandOS`. If `corc-the-cyborg` is a link and your data is where it points, put that folder at `corc-the-cyborg` in its place. If Corc made a new, empty `corc-the-cyborg` meanwhile, move that one out first. Then start Corc again.
- **`CommandOS` points to `corc-the-cyborg`, but that folder is missing.** Quit Corc at once and put `corc-the-cyborg` back in Application Support. If Corc made a new, empty `corc-the-cyborg` meanwhile, move that one out first.
- **It could not move or read the folder.** Your data stays where it was. Corc tries again at the next start.

To undo the rename by hand, quit Corc. Delete the link named `CommandOS` (only the link, not the folder it points to), then rename `corc-the-cyborg` back to `CommandOS`. Or run the go-back line of the rename install's backup, which also puts the old app and settings back. See [Where Corc Keeps Its Data](data-locations.md).

## Report a problem

Choose Help ▸ Send Feedback… to open a new issue for Corc on GitHub, in your browser. You need a GitHub account. Corc fills in a short outline, its own version and your macOS version, and nothing else. Nothing is sent until you submit the issue.

**The issue is public.** Do not add session text, file paths, account names, keys or logs.

Help ▸ Report an Issue… opens the list of issues, so you can check whether someone already reported the problem.
