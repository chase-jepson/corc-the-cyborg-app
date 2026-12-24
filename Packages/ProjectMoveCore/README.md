# ProjectMoveCore — the re-key for the code-folder move

When the code folder moves (`command-os` → `corc-the-cyborg`, step 6 plan §4.12, MV1), the state the app keys by
the project's PATH would be orphaned. This package plans and runs its re-key inside the data folder. The App's
headless mode (MV2) runs it; Chase's script `Scripts/rename-code-folder.sh` (RN3) runs that mode. Pure SwiftPM:
`swift test`.

## What moves

`ProjectMove(oldRoot:newRoot:)` moves the code folder and its copies' folder, `<repo>.worktrees`. A stored path
inside either is rewritten to the same place inside the new one (`rewrite(_:)`):

- by whole path components, never by string prefix (`/x/command-os-lanes` is not inside `/x/command-os`);
- ignoring case on a volume that ignores case (stored strings hold both spellings of one folder);
- without reading the two folders: only the folder above them (its real spelling, its volume) is read, so a
  path is rewritten the same before the move (the dry run) and after it (`--go`).

The message keys are the one part that reads the disk: `ProjectKey(projectRoot:)` resolves a path through its
real folders (links, case), so a stored root spelled `~/projects/Command-OS` has the key of the folder on disk.
The dry run makes each stored root's old key while the old folder is there, foresees its new key (where the
root resolves now, in the new folder), and the plan carries both, inside its hash (`messageKeys`). `--go` never
makes an old key again from a path that is gone, and checks each new key with `ProjectKey` once the new
folder is there: a different one refuses before any change (`newKeyDiffers`).

In the data folder (`CommandOSDataFolder.url`, given as `ProjectMoveSources(dataFolder:)`):

| What | How |
|---|---|
| `messages/<ProjectKey>/` | renamed to the new key; one key per stored project root (sessions, playbooks, runs, the defaults' recents) |
| `playbooks/<PlaybookDataFolder.projectKey>/` | renamed to the new key, from every stored `PlaybookKey` |
| each `run.json` | `playbook`, `projectFolder`, `copy.worktree.path`, `launchDirectory`, `repositoryToplevel`: the record's own JSON with exactly these fields changed, read back by its decoder, saved by `PlaybookRunStore.save` |
| `playbooks/state.json` | each moved `PlaybookKey`, through `PlaybookStateStore.update` (approvals move with their records) |
| `agent-sessions.json` | each session's `project` (and its name when it was the folder's own), its own copy's `path`, `launchDirectory`, `repositoryToplevel`, through `AgentSessionDescriptorStore` |
| `playbooks/held-runs.json` | DELETED (moved aside as its backup), never rewritten: the launch sweep rebuilds it |
| the App's defaults | planned here (`ProjectMoveDefaults`), written by MV2's glue (`ProjectMoveDefaultsWriting`) |

Old keys come from what is STORED, through the owners: `ProjectKey(projectRoot:)` (AgentStateCore),
`PlaybookDataFolder.projectKey(for:)` (PlaybookCore), and the stores. An old key whose folder is not there is
listed, not guessed. Two folders that would land on one key, or a new key's folder already there, refuse.

The lanes' folder, `<old root>-lanes`, moves too (the script's step) but is not re-keyed: lane sessions are
throwaway. The plan lists every stored project in it (`leftBehind`: saved sessions, recents, playbooks, run
records); after the move they read as missing.

## The two steps

```swift
let run = ProjectMoveRun(sources: ProjectMoveSources(dataFolder: folder))
// The dry run: the app quit (its locks free), the old folder there, the new one not. Saves the plan.
let saved = try await run.dryRun(try ProjectMove(oldRoot: old, newRoot: new), defaults: defaults, savingTo: planFile)
// After the script moved the folder: --go.
let outcome = try await run.go(savedPlanAt: planFile, defaults: defaults, defaultsWriter: writer)
```

- The saved plan (`SavedProjectMovePlan`, JSON, mode 0600, a new file only) holds the plan, the SHA-256 of its
  canonical bytes (`sha256`), and the repository's root commits. The plan holds no time and no folder that moves:
  only stored values, their hashes, and the message keys the dry run made.
- `go` holds the app's locks (`run/agent.lock`, `playbooks/scheduler.lock`; a held one is "the app is running";
  a held `messages/<key>/ledger.lock` is the app or an agent it started), then reads the records in
  `migration/`:
  - none of this plan: the first run. It recomputes the plan from the stored data, carrying the dry run's
    message keys, and refuses a different hash (`planChanged`). Then it refuses an old folder still there, a
    missing new one, another repository (root commits), and a new message key the owner makes otherwise
    (`newKeyDiffers`). Then: a backup beside each rewritten file (`<name>.before-move-<yyyyMMdd-HHmmss>`), the
    index aside, the folder renames (`RENAME_EXCL`), each file rewritten atomically by its own store, the
    defaults, and the residue scan. Every step goes into `migration/move-<stamp>.json`, written after each step.
  - one of this plan that did not end (a stop, or a kill: `failed` or `running`): it goes on from it, in the same
    record and with its stamp, against the SAVED plan, never a plan made again from a half-moved store. Each
    step first looks at what is there: still as the plan was made (to do: made), as the step leaves it (done:
    skipped, and recorded as found done), or neither (refused: `cannotResume`, with the record and the step's
    name). A step the record lists but that is not done refuses too. The defaults are written again (the same
    values); the residue scan runs again.
  - a done one of this plan: nothing to do (`alreadyDone`), when nothing old is stored again (`oldStateBack`).
  - one of another plan that did not end: refused (`unfinishedRun`, with its record and plan file). The dry run
    refuses it too.
  A plan of nothing old changes nothing (`nothingToChange`).
- A refusal before the first change changes no stored data. Taking the locks may make `playbooks/scheduler.lock`
  and set the lock files and `playbooks/` to their owners' modes (0600, 0700). `planChanged` is refused only when
  no run of this plan has written anything, so its "Nothing was changed." is true.

## The residue scan

`ProjectMoveResidue.scan` looks for the old PATHS, ignoring case, as written, as JSON writes them (`\/`) and
percent-encoded, ending at a whole name; and for the old KEYS. A hit in a keyed value (read through its owner), a
folder still named by an old key, the held-runs index or the App's defaults export fails the run. Every other file
of the data folder is history (handoffs, replies, journals, logs, reports): counted by top folder, not rewritten.
`migration/` and the backups are not read.

## MV2's contract (what `Scripts/rename-code-folder.sh` calls)

```text
<app> --corc-move-project <old> <new> --save-plan <file>   the dry run; writes the saved plan to <file> (a new file)
<app> --corc-move-project <old> <new> --go <file>          runs the saved plan in <file>, or goes on with it
```

The words are `ProjectMoveHeadless` (MV2 prints them from there; the script holds the same lines, and
`ScriptParityTests` keeps the two the same).

- The executable holds the literal `--corc-move-project` (`ProjectMoveHeadless.flag`): the script looks for it
  before it starts the app, so a build without the mode (which would open its windows) is never started.
- The mode's FIRST output line is exactly `corc-move-project: format 2` (`firstLine`; stdout, before anything
  else); the script refuses any other first line and shows the rest. It opens no window, and needs no terminal
  input.
- Exit 0 when done, already done or nothing to change; non-zero otherwise, with its plain line (the
  `ProjectMoveError` description). The dry run prints the plan, the `leftBehind` list and the notes.
- Its record of a `--go`: `migration/move-<stamp>.json` in the data folder, JSON, with `format` =
  `corc-project-move-record`, `planSHA256` = the saved plan's `sha256`, and `result` = `running`, `done` or
  `failed` (`ProjectMoveRecord`). A refusal before the first change writes NO record (the record is made only
  after every check): the script reads that as "the app changed nothing", and gives Chase back the undo of its
  own steps. A record of the plan, whatever its result, means a run started: the next `--go` goes on from it.
- After exit 0 the script needs one of: a record of this plan with `result` `done`, or the line
  `corc-move-project: nothing to change` (`nothingToChangeLine`, on a line of its own) when the saved plan had
  nothing to change (`ProjectMoveOutcome.nothingToChange`, which writes no record). The mode prints the same line
  when the plan already ran to the end (`alreadyDone`; its done record is there too). Anything else stops the run
  before GitHub, and so does a later `--go` that finds no such record.
- When `--go` refuses because the stored data changed since the dry run (`planChanged`), its words hold "changed
  since the dry run": the script then says to undo and run the dry run again.
- The script runs it with SIGINT, SIGHUP and SIGTERM ignored (a Ctrl-C, a closed terminal or a TERM to the
  group never stops a step midway) under a perl parent: at the time limit (`CORC_APP_TIME_LIMIT`, 900 seconds)
  the parent kills it with SIGKILL and exits 142; an app ended by a signal shows as 128 + the signal. A run killed
  part way leaves its record `running`; the next `--go` goes on from it. While it runs, the parent's pid is in
  the plan folder's `app.pid`: a later `--go` waits for it to end.
- The script reads the saved plan's `sha256` into its own plan (it must be 64 hex characters), so the app's
  plan is in the script's hash too.
- MV2's glue builds `ProjectMoveDefaults` from the App's own key constants (`commandos.recentProjectPaths`,
  `commandos.lastOpenProjectPath`, `commandos.editor.rememberedTabs`) with `ProjectMove.rewrite`, gives the same
  value to both calls, and its writer returns `defaults export <domain> -` for the residue scan (as built: with
  the tab lists' JSON decoded into it, see below). Writing the same changes twice must leave the same values (a
  run that goes on writes them again).

## MV2's mode as built

`App/Sources/CommandOSMain.swift` asks `ProjectMoveLaunch.isAsked` before anything else; `App/Sources/ProjectMove/`
gives `ProjectMoveHeadlessRun` the build's kind, the app's own bundle id as its defaults domain and the App's own
defaults keys, and exits. No app object, window, service or data-folder move exists in the mode (CommandOSShell's
`ProjectMoveModeSourceTests`).

- Arguments (`ProjectMoveLaunch`): the flag first, then `<old> <new>`, then `--save-plan <file>` (the dry run, the
  default) or `--go <file>`. Any other use of the flag is a usage refusal, never the app's normal launch.
- The data folder (`ProjectMoveDataFolder`): R1's pre-launch read of the disk. Only one real data folder may hold
  the data: `CommandOS` alone, or `corc-the-cyborg` with the old name free or our link to it. Two folders, a
  foreign link, our link with no folder, a file, an unreadable name or no data folder refuse. A Debug build
  re-keys only a folder given with `--commandos-data-folder`; a Release build refuses that flag.
- The defaults part (`ProjectMoveAppDefaults`, `ProjectMoveDefaultsDomain`): the recents (a path list), the last
  project (a path) and the remembered tabs (`RememberedTabs` JSON, written back with sorted keys), each path
  rewritten by `ProjectMove.rewrite`. Of two spellings of one folder, the recents keep the first and the tab
  lists keep that spelling's list. The writer refuses a value that is neither the plan's before nor its after,
  writes, reads each key back, and returns the scan text: the domain's XML export with the tab lists as their
  JSON text (the one Data value the mode owns). Other Data values stay base64 in it and are NOT scanned.
- A Debug build refuses the real apps' defaults domains (`DataFolderOtherApp.bundleIdentifiers`) before it reads
  anything: it re-keys only a test copy with its own bundle id.
- The look ahead at `--go`'s last check: the dry run, and a `--go`'s first run before its first change, refuse
  when a setting the re-key does not change names an old folder (the residue scan would fail on it after the
  folders moved). The words name the domain and give one line per key to run with Corc the Cyborg quit,
  `defaults delete <domain> "<key>"`, then the step to run again. When the residue scan stops a run that went on
  from a record, the words name those keys the same way.
- The running-app check is the core's: the bridge lock `run/agent.lock` and `playbooks/scheduler.lock`. An app in
  its first seconds may not hold them yet, so the script's own check of the app's process (`pgrep`) is the one
  that counts; the locks are the second line.
- Exit codes: 0 done, already done, nothing to change, or the plan saved; 1 refused or stopped (its words say
  which; a record is left only once a change was made); 64 a usage refusal. Refusals go to standard error, the
  rest to standard output, both unbuffered. INT, HUP, TERM and PIPE are ignored for the whole run.
- A second `--go` of a plan that ran to the end prints the record's path and `nothingToChangeLine` (`alreadyDone`).
