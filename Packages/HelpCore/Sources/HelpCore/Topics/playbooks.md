# Playbooks

A playbook is a saved audit of a project. An agent reads the code from one point of view, like security or docs, and writes a report with findings. A playbook can run on a schedule while Corc is open.

## What a playbook is

- A folder in your project, `.commandos/playbooks/<folder name>/`, that holds a `PLAYBOOK.md` file.
- The file says who the reviewer is, what to look at, when to run, and which account and model to use. The rest of the file is the job, in plain words.
- Other files in the folder are reference files. Corc adds them to the agent's prompt under their names, up to 256 KB in total. They must be plain text files. A link or a folder there makes the run fail. Hidden files are left out.
- The files are part of your repository: edit, commit and share them like code. Whether a playbook is on is kept in Corc, not in the file.

The folder name is the playbook's id: lowercase letters, digits and single dashes, up to 31 characters, like `security` or `api-review`.

## Open Playbooks

Click **Playbooks** in the main window's toolbar, or choose Window ▸ Playbooks. The window lists the playbooks of every recent project, with the open project first. Each row shows the name, a state, the next run and the last result, like "2 new · 5 open".

## Add the starter playbooks

1. Open the project in the main window.
2. In the Playbooks window, click **Add Starter Playbooks…**.
3. Clear any you don't want, then click the Add button, like **Add 4 Playbooks**.

The starters are Architecture and scalability, Security, New-engineer logic review and Docs drift. Once you turn them on, they run weekly at 08:00, one each on Monday, Tuesday, Wednesday and Thursday. Corc never overwrites a folder that is already there. The starters start Off. They are files in your project, so commit them to keep them.

## The PLAYBOOK.md file

The file starts with a header between two `---` lines. The job comes after it.

```text
---
name: Security
role: Application security reviewer
target: .
schedule: weekly tue 08:00
provider: claude
account: auto
model: default
time-limit: 30m
---
Read the code as someone who wants to break it.
```

| Key | Required | Values | Default |
|---|---|---|---|
| `name` | No | Up to 60 characters | The folder name |
| `role` | Yes | Who the reviewer is, up to 200 characters | None |
| `target` | No | Paths to focus on, relative to the project, separated by commas | `.`, the whole project |
| `schedule` | Yes | `manual`, `daily HH:MM`, `weekdays HH:MM` or `weekly <day> HH:MM`, with a day from `mon` to `sun` | None |
| `provider` | No | `claude` or `codex` | `claude` |
| `account` | No | `auto`, `personal` or `work` | `auto` |
| `model` | No | `default` or a model name, like `sonnet` | `default`, which means `opus` |
| `time-limit` | No | `5m` to `120m` | `30m` |

- Times use your Mac's time zone and the 24-hour clock.
- `target` tells the agent where to look. It is not a fence: the agent can read the rest of the copy too. A target that does not exist in the audited commit makes the run fail.
- `model: default` means the audit default: `opus`, the latest Opus model. It is not the model you pick for agents in sessions.
- A model name Corc does not know shows "Not a known model" beside it in the detail pane, and in the Turn On and Run Now confirms. For Claude, Corc knows `haiku`, `sonnet`, `opus` and `fable`, and full names like `claude-opus-5-5`, with or without a suffix like `[1m]`. For Codex, it knows the models in the account's model list. The playbook is still valid and still runs, because a new model can come out before Corc knows it. If the CLI does not know the name either, the run ends as Model not found, and an On playbook pauses.
- `account: auto` uses the account with the most room in its 5-hour window. On a tie, or when usage has no reading, it uses Personal.
- The header is strict. An unknown key, a key set twice, a bad value, a missing `role` or `schedule`, a missing `---` line, or no job text below the header makes the playbook Invalid. The detail pane says what is wrong, with the line when there is one. An Invalid playbook never runs, not even with Run Now.
- Each header line is `key: value`. Blank lines are fine. Comments are not.

**Edit Playbook** in the detail pane opens `PLAYBOOK.md` in the main window's editor when its project is open and no sheet is up. Otherwise it shows the file in Finder.

## States

| State | Meaning |
|---|---|
| Off | Every new playbook starts Off, whoever added the file: you, Add Starter Playbooks, a `git pull` or an agent. It runs only with Run Now. |
| On | It runs on its schedule. |
| Paused | You paused it, or Corc paused it after 2 failed runs in a row, a fence breach, or a run whose model was not found. |
| Needs review | Its schedule, provider, account, model or time limit changed after you turned it on, in its file or in one of the Corc defaults it uses. For example, when the audit default model changes, a playbook with `model: default` needs review. It does not run on its schedule until you approve the change. If it was paused, the detail pane still says why, and approving keeps it paused. |
| Invalid | `PLAYBOOK.md` has an error. It never runs. |
| Missing | Its folder is gone. Its runs and findings are kept. Put the folder back to use it again. |
| Codex off | A Codex playbook. It never runs. |
| Unknown | Corc can't read its playbook state, so it does not know if the playbook is On. Nothing runs. See "Fix unreadable playbook state" below. |
| Running 3:12 | A run is in progress, with its time so far. |

A change to the name, role, target or job text needs no approval. It applies from the next run.

## Run, stop and schedule

Select a playbook to see its buttons:

- **Run Now** runs it once, now, whatever its schedule. It first shows the account, the model, the time limit and that account's usage. Run Now ignores the spend limits. If the playbook's schedule, provider, account, model or time limit changes after that and before the run starts, the run does not start: it shows as skipped, with the reason.
- **Stop** ends the run and its process. A stopped run sends no notification and does not count as a failure. Stop also cancels a run that is waiting to start.
- **Turn On** puts it on its schedule. It first shows the account, the model and the time limit each run uses, the schedule and the spend limits. A `manual` playbook can't be turned on: it runs only with Run Now.
- **Pause** stops its schedule for now. **Resume** puts it back on its schedule, whatever paused it.
- **Turn Off** takes it off its schedule.
- **Approve Changes** shows for Needs review. It accepts the new schedule, provider, account, model or time limit. A playbook that was On goes back on its schedule. One that was paused stays paused: approving clears only the review, so click **Resume** when you want it on its schedule again. Approve first shows what each run will use, and says when nothing in the file changed (a Corc default moved).

**Pause All Schedules** in the window's toolbar stops every schedule: no scheduled run starts. A run in progress goes on. Run Now still works.

Only one playbook runs at a time. A Run Now waits for the run in progress, then starts.

Turn On, Resume, Approve Changes and turning Pause All Schedules off never run a past time at once. The schedule counts from now.

## What the agent can do

A run never touches your project folder. Corc makes a throwaway copy of the project's last commit, next to your repository, on a branch named `cos/playbook-<folder name>`. While a kept copy holds that name, the next copy gets `-2`, `-3` and so on. The agent works in the copy.

- The agent can only read and search files. Claude gets the Read, Grep and Glob tools and nothing else. It can't edit files, run commands or open web pages.
- It can read only the files inside the copy.
- Hooks, your plugins, MCP servers and Claude's memory are off for the run. Only the plugins built into Claude Code itself stay on.
- Corc removes API keys from the run's environment. A run uses your Claude subscription and never bills API credit.
- Only the last commit is audited. Uncommitted changes and ignored files, like `.env`, are not in the copy. An uncommitted change to the playbook's own folder does apply.
- Before Claude's first turn, Corc checks how it started: its tools, model, plugins, permission mode and folder. If anything differs from what Corc asked for, or Claude calls a tool it was not given, that is a fence breach: Corc stops the CLI at once.
- A model name the CLI does not know is not a fence breach. The run ends as Model not found, and an On playbook pauses.
- If Claude switches to a fallback model during the run, Corc stops the run. It ends as Failed (or Model not found, when Claude says the model was not found), and the detail says so.
- After the run, Corc checks the copy. A change in the copy, a write to the audit's own memory folder, or a copy that can't be checked is a fence breach too, and the copy is kept for you to check. After any breach, the findings are not recorded and the playbook pauses unless it is Off.
- After a clean run, Corc removes the copy and its branch.

The limits, plainly:

- These are Claude's own permission rules, not a macOS sandbox.
- The copy shares the repository's `.git` folder. The check after the run does not see a change there.
- What the agent reads goes to Anthropic, as in any Claude session.
- Corc runs only Claude Code versions it has checked. After Claude Code updates to a new minor version, like 2.2, runs fail until Corc is updated too. See [Troubleshooting](troubleshooting.md).

## When a scheduled run skips

Schedules run only while Corc is open. A scheduled run skips when:

- usage is off, or the account has no fresh usage reading;
- the account has used 50% or more of its 5-hour window, 80% or more of its weekly limit, or 80% or more of the model's own limit;
- 4 scheduled runs already started today, across all playbooks;
- this playbook already ran on its schedule today;
- this Mac has no account the playbook may use.

Corc checks usage again just before each scheduled run. To turn usage on, click **Usage** in the main window's toolbar, then **Show Usage**. See [Usage and Launch Advice](usage-and-launch-advice.md).

A playbook that is not On, and every playbook while Pause All Schedules is on, gets no scheduled runs at all. Nothing is recorded for them.

A skip uses up that time. Corc does not try again later: the next time on the schedule runs as usual. The skip shows in the playbook's runs with its reason. It sends no notification.

While a scheduled run works, Corc checks its account's latest usage reading every minute. At 80% of the 5-hour window, it stops the run, which ends as "Stopped for usage". If usage turns off or can't be read during a run, the run goes on to its time limit. A Run Now is never stopped for usage.

## Missed runs

A time missed while Corc was closed or the Mac was asleep runs once, 10 minutes after Corc opens or the Mac wakes. The spend limits still apply. Several missed times run only once.

If the next time on the schedule is close, the missed one does not run. Close means less than half the gap between the missed time and the next one. For example, a weekly playbook that missed Monday by 6 days waits for the next Monday.

## Runs and reports

Select a playbook to see its runs, newest first. A dot marks a run with news or a problem that you have not opened yet. Click a run to see what it used, like "Scheduled · 6 min · Claude · Personal · opus · commit 9f3c2a1", how it ended, its findings and the agent's report.

| Result | Meaning |
|---|---|
| "2 new · 5 open" | It completed with 2 new findings. 5 findings are open in all. |
| "No new findings · 5 open" | It completed with nothing new. 5 findings are open. |
| No open findings | It completed, and no finding is open. |
| Findings unreadable | It completed, but Corc could not read its findings. The report is saved. No finding was marked new or resolved. |
| Failed | It did not complete. The detail says why. A version Corc has not checked and a missing target are failures too. |
| Timed out | It ran past its time limit. |
| Stopped | You stopped it, or you quit Corc while it ran. |
| Stopped for usage | Its account reached 80% of the 5-hour window. |
| Interrupted | Corc crashed or was forced to quit while it ran. |
| Model not found | The CLI does not know the playbook's model: a typo, or a model that was retired. An On playbook pauses at once. Fix the model name in `PLAYBOOK.md`. The playbook then needs review: click **Approve Changes**, then **Resume**. It is not a fence breach. |
| Skipped | It did not start. The detail says why. |
| Fence breach | The CLI started or acted outside the audit's limits, or the check after the run did not pass. This comes before the result, like "Fence breach · Failed". The detail says which. |

2 failed runs in a row pause an On playbook. Failed, Findings unreadable, Timed out, Interrupted and Model not found count as failures. Stopped, Stopped for usage and Skipped do not. A run whose model was not found pauses an On playbook at once.

The report shows simple formatting. Only `https` links open. **Copy Report** copies the report as plain text, as it shows. The block of findings data the agent writes for Corc shows only when its findings are not listed above the report. **Show Run in Finder** opens the run's folder, which holds the whole report. See [Where Corc Keeps Its Data](data-locations.md).

## Findings

Each finding has an id like F-12, a severity (High, Medium or Low), a location such as `Sources/App.swift:42`, and details. Corc gives the ids, and they are never reused. It knows a finding again by its id, or by the same file and title.

| Section | Meaning |
|---|---|
| New | Found for the first time. |
| Reopened | It was resolved, and now it is open again. |
| Still open | The agent checked it, and it is still there. |
| Resolved | The agent checked that it is fixed. |
| Not re-checked | The agent did not mention it. It stays open. |
| Not sent | More than 100 findings were open, so this one was not in the prompt. It stays open. |

A finding is resolved only when the agent says it checked the fix. A finding the agent did not mention is never marked resolved.

## Notifications and the toolbar dot

A run sends a notification when:

- it has new or reopened findings, unreadable findings or a fence breach;
- it fails, its model is not found, it times out, is interrupted or stops for usage;
- it pauses its playbook.

A quiet run, a run you stopped and a skip send none. Playbook notifications come even while Corc is in front.

Click a notification to open the Playbooks window at that run. This works whatever windows are open. A sheet in the main window stays open.

macOS asks for permission the first time you turn on a playbook, unless Corc asked before. See [Notifications](notifications.md).

The **Playbooks** toolbar button shows a dot when a run has unread news or a problem, or when Corc paused a playbook. Point at the button to see which: "new results" or "a playbook paused itself". Open the run to clear its part of the dot. Resume a paused playbook to clear its part.

Click the **Playbooks** toolbar button to open the Playbooks window at the newest unread run, of any playbook in any recent project. When no run is unread but Corc paused a playbook, it opens at that playbook (the newest pause), on the run that paused it, or on its newest run when the window no longer lists that one. Otherwise the button only opens the window.

## Kept copies

Corc keeps a run's copy when:

- the run broke the fence;
- the copy was not clean right after it was made, for example because a git hook added files;
- the copy could not be checked, or making it failed halfway;
- the copy could not be removed.

The run's detail says why, with **Show in Git Panel** and **Show Copy in Finder**. Show in Git Panel works when the copy's project is open in the main window and no sheet is up.

Kept copies also show in the Worktrees sheet, like "Playbook Security kept this copy: …". Remove them there. A copy whose run is still going can't be removed. See [Own Copies and Worktrees](own-copies-and-worktrees.md).

## Fix unreadable playbook state

If Corc can't read its playbook state, a banner says "The Playbooks state file can't be read" and nothing runs or changes. Each playbook shows Unknown, unless its file alone says Invalid or Codex off.

1. Click **Move Aside and Start Fresh**.
2. Click **Move Aside and Start Fresh** again to confirm.
3. Turn on the playbooks you want again.

Corc renames `state.json` to `state.json.unreadable-<date and time>`. It never deletes it. Every playbook then starts Off. Runs, reports and findings are kept.

## Two copies of Corc

Only one copy of Corc runs playbooks at a time, for example when a test build runs next to the installed app. The other one says "Schedules are run by another copy of Corc." It runs no playbook, not even with Run Now, and changes nothing. Its buttons show "Another copy of Corc runs the playbooks, so this one changes nothing. Use that one, or quit it and try again." When the first one quits, the other takes over within a minute.

## Projects that can't run playbooks

- A project that is not in a Git repository. A run needs its own copy, and only git can make one.
- A repository Corc can't copy: a bare repository, a submodule, a checkout of a bare repository, or one that keeps its Git data in another folder. A playbook's detail says which kind it is.
- A recent project that is a copy of a repository listed above it, such as a `cos/` copy opened as a project. Its playbooks are read-only there. Use them in the main folder.

## Codex playbooks are off

A playbook with `provider: codex` shows Codex off and never runs, not even with Run Now. Codex can read any file your user can, not only the copy. Corc runs only Claude playbooks for now.
