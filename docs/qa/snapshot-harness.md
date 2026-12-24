# Snapshot harness

`Scripts/snapshot.sh` renders the real Corc UI to PNG files — the workspace window, each Settings
tab, Help, Playbooks and the New Session ask, in light and dark — without putting a window on screen and without taking focus. Use it
to show UI work as pictures while someone is using the Mac.

## Run it

```sh
Scripts/snapshot.sh                                  # build, then render the standard set
Scripts/snapshot.sh --app "<your>-dd/Build/Products/Debug/Corc the Cyborg.app" --out /private/tmp/my-shots
Scripts/snapshot.sh --spec my-spec.json --no-build   # a custom set, reusing this repository's last build
```

- `--out DIR` gets the PNGs and `manifest.json`. It must be a new or empty folder, or one this script
  wrote before (it leaves a `.commandos-snapshot-out` marker); anything else is refused, so it can never
  delete someone's files. Of the files already there, only those the previous run listed in its
  `manifest.json` are replaced. The default is a folder per repository,
  `/private/tmp/commandos-snapshot/latest-<repo hash>`.
- `--app PATH` renders a build you already have (a lane's own derived data). Without it the script
  builds into a derived-data folder per repository.
- `--keep` keeps the run folder (fixture projects, the run's defaults, `app.log`, `watch.txt`).
- `--allow-other-windows` reports, but does not fail on, windows other apps put on screen during the
  run — use it while someone is working at the Mac, never by habit. A system prompt (a window of
  SecurityAgent, UserNotificationCenter or CoreServicesUIAgent) still fails the run.
- Several lanes can render at once: each run, build and default output folder is its own.
- The standard set is 26 PNGs: in each appearance, the workspace and Playbooks at two sizes each, the
  seven Settings tabs (Corc is the last), Help and the New Session ask. With no theme in the spec,
  every shot is Corc-themed. A run takes about a minute (not re-timed since the set grew).

File names: `workspace-1280x820-light.png`, `settings-agents-dark.png`, `help-light.png`. Each is at 2×
(2560×1640 for a 1280×820 window). `manifest.json` lists every file with its size in points and
pixels, notes what a snapshot cannot show as the screen does, and records where the pictures came
from in `source`: `app` and `appBinarySHA1` identify the build that rendered them; `repository`,
`commit` and `dirty` describe the repository the script ran from — the build's source only when the
script built it (with `--app`, check the app path instead).

## What it guarantees

| Guarantee | How |
|---|---|
| Never on screen | The views are hosted in `SnapshotWindow`s: far off every display, and every way to order them in is a no-op. SwiftUI scenes never start: `CommandOSMain` runs the harness instead of `CommandOSApp`. Any other window (an alert, a panel, a popover — each needs a click today) is not prevented but caught: the app checks its own windows every 100 ms and stops at the first one on screen, and `snapshot-watch` checks from outside. The watcher also fails the run (exit 74) on any new on-screen window from any other process — a permission or Keychain prompt belongs to another process — except the pointer's own windows; `--allow-other-windows` turns that into a report. |
| No focus steal | The copy is background-only (`LSBackgroundOnly`, named "Corc Snapshot"), and the activation policy is `.prohibited` before any window exists. Both the app and the watcher check the app is never frontmost. |
| Isolated state | The script runs a copy of the app with its own bundle identifier (`dev.commandos.app.snapshot`), its home in the run folder (`CFFIXED_USER_HOME`), and a clean environment. The app's own defaults go to a suite in the run folder (`AppDefaults`). Before building anything the app checks all of this (`SnapshotIsolation`) on the paths as the disk resolves them — a symlinked run folder or home, a home that is the account's real one, a home that is not empty, or `out`, `prefs` or `tmp` folders that already exist are refused, so nothing planted can redirect a write — so it cannot read or write the real defaults, saved agent sessions, recents, or window state. The watcher also samples the app's open files every 100 ms and fails the run (exit 73) if one is under the real home; it is a sample, and it watches the app, not its panes. One exception, listed apart in `watch.txt`: AppKit's text input system sometimes holds a read-only handle on the real `~/Library/Input Methods` or `~/Library/Keyboard Layouts` folder itself. |
| Quiet | No login shell, no usage polling, no Codex probe, no agent. The run's home has stand-in `claude` and `codex` in `~/.local/bin`, the only place a snapshot looks, so a real CLI is never found. Every use of the notification center goes through `AppNotificationCenter`, which stops a snapshot run (exit 71) before macOS is asked anything, so it cannot prompt. |
| Bounded | The panes print their output and go quiet before the first shot (up to 20 s); each shot then settles for `settleSeconds`. The run stops at `timeoutSeconds` (the script also has an outer limit, which kills only the app it started). On exit it ends every pane it started; the script then ends any process the watcher saw that still runs in the run folder — also when the script itself is interrupted. |

Normal launches are untouched: only an explicit `--commandos-snapshot <run folder>` argument selects
the harness, and a malformed one exits (status 64) instead of launching normally.

## The spec

Every field is optional; a missing one keeps the standard value. Unknown keys are refused by name.

```json
{
  "surfaces": ["workspace", "settings.general", "settings.agents", "settings.automation", "settings.terminal",
               "settings.editor", "settings.notifications", "settings.corc", "help", "playbooks", "launch.ask"],
  "appearances": ["light", "dark"],
  "workspaceSizes": ["1280x820", "1024x700"],
  "scale": 2,
  "settleSeconds": 1.5,
  "timeoutSeconds": 240,
  "defaults": {},
  "fixture": {
    "projects": ["cockpit-demo", "landing-page", "api-server"],
    "openFile": "Sources/Demo/Model.swift",
    "panes": [
      { "kind": "shell", "label": "zsh", "script": "run git status -sb\nrun git log --oneline -3" },
      { "kind": "shell", "label": "zsh", "script": "run ls Sources/Demo\nrun wc -l Sources/Demo/*.swift" }
    ]
  }
}
```

- `workspaceSizes` apply to the workspace and Playbooks; Settings and Help use their own window sizes.
- `{"commandos.snapshot.playbooks": "sample"}` in `defaults` fills Playbooks (and the toolbar dot) with
  every chip state, findings and a kept copy; `"unreadable"` adds an unreadable state file. With none,
  Playbooks is empty (`FakePlaybooks`).
- `{"commandos.snapshot.automation": "sample"}` in `defaults` gives the agent panes labeled
  `claude·personal·opus`, `claude·personal·opus 2`, `codex·personal·sol` and `claude·personal·sonnet`
  fixed context meters, `↻ 2`, a `✉ 1` badge and one banner each (`FakePaneAutomation`): the core-three
  F1 slots, with no agent running. Other panes show none.
- `{"commandos.snapshot.settingsHeight": 900}` in `defaults` renders the Settings tabs that tall (points;
  the window's own 360 or less is ignored), so one shot shows a long tab, such as Automation, whole. The
  real Settings window scrolls such a tab.
- `defaults` are written into the run's own defaults before the app starts: a launch default or the
  theme — e.g. `{"commandos.settings.general.launchKind": "agent"}` or
  `{"commandos.settings.general.appTheme": "claudeDark"}` (`corc`, `system`, `claudeDark`, `auroraDark`,
  `harborLight`). A spec with no theme renders Corc, the default since step 6: a shot meant to show the
  System theme sets `"system"`.
- `fixture.projects` are created fresh each run as git repositories under the run's `~/projects/`. The
  first is open in the workspace: branch `feature/usage-bar`, four commits, one modified file, one
  untracked file. The others only fill the sidebar.
- `fixture.panes` run in the first project, or in the one a pane names with `"project": "<name>"` (one
  of `fixture.projects`; such a pane shows in that project's state, e.g. its sidebar row, not in the
  open grid). A `script` is zsh; `run <command>` prints the prompt and the command, then runs it. A
  `shell` pane ends at a live prompt.

## Adding fixture state

Prefer the spec. An agent-looking pane for a Waiting prototype needs no code:

```json
{ "surfaces": ["workspace"], "appearances": ["dark"],
  "fixture": { "panes": [
    { "kind": "agent", "label": "claude·personal·opus", "script": "print 'Do you want to proceed?'" },
    { "kind": "shell", "script": "run git status -sb" } ] } }
```

Add `"project": "landing-page"` to a pane to put it in a project that is not open (a Waiting dot on
a sidebar row). An `agent` pane is a scripted stand-in shown as an agent tile (never a claude or codex CLI, never saved
for relaunch). It prints its script and then stays quiet, so its header reads Waiting once the pane has
been quiet for 5 s — the harness waits for that before the first shot.

When the spec cannot express the state:
- New kinds of fixture state (a pane in another state, a sheet open, a selected file in Git) go in
  `App/Sources/Snapshot/SnapshotStage.swift`, driven by a new optional spec field. Add the field to
  `SnapshotSpec` and its strict decoding, with tests in `Packages/SnapshotCore`.
- A new surface (a sheet, a new window) goes in `SnapshotSurface` and
  `App/Sources/Snapshot/SnapshotSurfaces.swift`. Build it the way its scene builds it.
- Never make the harness talk to the outside world on the user's behalf. Code that would (notifications,
  usage probes, agents) checks `SnapshotMode.isActive` or is not started by `AppModel` in a snapshot run.

## What a snapshot cannot show as the screen does

`cacheDisplay` draws each layer itself; effects that exist only in the window server's compositor are
flattened (`SnapshotCapture`), and `manifest.json` repeats this list:

- **Liquid Glass and blur** (the glass sidebar, toolbar buttons, the Help search field in dark mode):
  drawn as the window background showing through, not a blur of what is behind.
- **Vibrant text** (sidebar rows and headers) is drawn in the plain label colors; vibrant icons keep
  their raw color, so sidebar icons are dim in dark mode. A **colored shape in a sidebar row** (a
  status dot) gets its vibrant color as if over the window background — close to the screen, not
  exact.
- **The selected sidebar row** is a flat selection color. A **tabs-style picker's** selected tab is a
  flat capsule (its glass lens cannot be drawn). **Glass-prominent buttons** draw without their glass
  tint (their mask layer is hidden; drawn, it wiped the whole window).
- **Close, minimize and zoom buttons** stay gray, and **switches that are on** draw a gray track; the
  rest of the window draws as the active window.
- **Settings** windows are AppKit's toolbar tab window around each tab's real content; the Settings
  scene builds the same kind of window, but details (the selected tab's tint, the title) can differ.
- **Settings ▸ Notifications & Usage** shows "Checking…": a snapshot never asks macOS.
- **Settings ▸ Agents** shows the run's stand-ins, `~/.local/bin/claude` and `~/.local/bin/codex` (each
  only exits); the run's home also has empty `~/.claude` and `~/.codex` account folders.
- **Terminal output** is laid out for an 80-column terminal, then shown at the pane's width.
- The accent color is the Mac's own (System Settings ▸ Appearance).

## Exit status

`0` all PNGs written · `64` malformed flag · `65` refused (isolation or spec) · `70` a shot or the
fixture failed — including a shot that came out blank (one flat color; `CaptureDetail`), which is what
a compositor effect the capture cannot flatten looks like · `71` a window reached the screen or the app came to the front · `72` timed out.
The script adds `64` (an `--out` folder with someone else's files), `66` (no build found), `73` (the app
had a file open under the real home) and `74` (another process put a new window on screen), and
passes the app's status through. `71` also covers the app reaching for the notification center.

## Files

- `Scripts/snapshot.sh`, `Scripts/snapshot-watch.swift` — the runner and the outside watcher.
- `Packages/SnapshotCore` — spec, plan, launch contract, isolation guard, fixture, off-screen window
  and capture (tested with `swift test`).
- `App/Sources/Snapshot/` — the in-app run: stage, surfaces, session. `App/Sources/CommandOSMain.swift`
  is the entry point; `App/Sources/AppDefaults.swift` routes the app's defaults.
