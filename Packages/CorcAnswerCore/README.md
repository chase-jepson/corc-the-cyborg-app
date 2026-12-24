# CorcAnswerCore

Corc's answers to typed questions (step 6 K1; unpublished plan "step6-corc" §4.5, §4.5b, T7). One
question at a time, one headless call per question, from an empty work folder, grounded on the Help and a
counts-only state summary. With no model, a Codex version with no checked list, or a failed call, Corc answers
from the local Help lookup. I0 adds the package to the App; U3 wires the bubble.

## The contract

1. **Help.** Make one `CorcHelp` per run: `try CorcHelp.bundled()` (HelpCore's topics). It ranks the Help for a
   question (`lookupTopics`, at most three ids) and builds the grounding.
2. **Service.** Make one `CorcAnswerService(help:)` per run. It is the only door to a model call.
3. **Ask.** `CorcQuestion(text)` cleans the typed text (nil when empty: send nothing). Then
   `await service.answer(question, accounts:, counts:, places:)`, with the three inputs filled from the live
   services as below, FRESH for each question. It returns a `CorcAnswer`:
   - `.answered(reply, by:)`: show `reply.text` as plain text (never as Markdown or a link), after
     `CorcPaneNames.swapped(reply.text, names: [<grid position>: <pane label>])`. The swap is the ONLY place a pane
     name appears: the prompt says "pane 2". Then one Help button per `reply.topicIDs` id.
   - `.helpPages(reason, topicIDs:)`, `.signedOut(provider, topicIDs:)`, `.failed(topicIDs:)`: show `words` (in
     order), then one Help button per `topicIDs` id.
   - `.cancelled`: show nothing; a newer question or the close replaced it.
   An answer never carries an action: the only buttons are Help topics from the catalog.
4. **Close.** When the bubble closes, call `service.cancel()` (or cancel the task that awaits `answer`).
5. **Quit.** At app quit, `await service.cancelAndWait()` before the app exits: SIGTERM, a 1 s grace (so
   `claude -p` can remove its own `sessions/<pid>.json` and socket), then the SIGKILL sweep; it returns once the
   CLI is gone. A child outlives the app unless the app ends it.

A new question while one is in flight stops the old one (`.cancelled`) and starts only after its CLI is gone.
`answer` returns `.cancelled` whenever a cancel landed, even after the call ended. The hop back to the main actor
is a second window: U3 shows an answer only if it is for the NEWEST question it sent (keep a question counter and
drop a result whose number is not the latest).

**Packaging (I0).** The package has a resource bundle, `CorcAnswerCore_CorcAnswerCore.bundle`, holding
`CorcCodexToolLists/`. The App must ship it in its Resources (as it ships PlaybookRunner's). A missing bundle gives
no catalog: every Codex call is `.failed`, never a crash. The seam's types are SPI (`@_spi(CorcAnswer)`): the App
never imports them (a test fails if a file under `App/` does); it uses only this package's API.

## Field map for I0/U3 (main b7aca470)

| Field | Filled from |
|---|---|
| `accounts` | one `CorcAccount` per `AgentToolchainConfiguration.current.accounts` entry (`Packages/OrchestrationCore/Sources/OrchestrationCore/AgentAccount.swift:20`), in that order (personal first) |
| `CorcAccount.subscription`, `.executablePath`, `.configHome` | `AgentAccount.subscription`, `.executablePath`, `.configHome` (`AgentAccount.swift:6-8`) |
| `CorcAccount.readiness` | `ProviderReadinessSource(usage:).board.accounts[subscription] ?? .unknown` (`App/Sources/Orchestration/ProviderReadinessSource.swift:18`) |
| `CorcAccount.limit` | that account's own reading in `UsageStore.quotaFacts[subscription]` (`App/Sources/Usage/UsageStore.swift:82`), judged as `LaunchAdvisor.providersAtLimit` judges one account (`Packages/SessionAllocation/Sources/SessionAllocation/Advice/LaunchAdvisor.swift:46`): usage on and an exact reading whose most-used plan window is ≥ 1.0 → `.atLimit`; an exact reading below → `.belowLimit`; anything else → `.unknown`. that per-account read is the public `LaunchAdvisor.limitReading(of:isUsageOn:)` (I0), not a copy |
| `places.dataFolder` | `CommandOSDataFolder.url` (`Packages/CommandOSShell/Sources/CommandOSShell/CommandOSDataFolder.swift:24`) |
| `places.homeFolder` | the user's home folder (`FileManager.default.homeDirectoryForCurrentUser`) |
| `places.openProjectFolders` | every project the app has open or listed: `AppModel.recentProjects.map(\.url)` (`App/Sources/AppModel.swift:18`) |
| `places.defaultClaudeConfigHome` | `AgentToolchain.claudeDefaultConfigDir` (`Packages/OrchestrationCore/Sources/OrchestrationCore/AgentToolchain.swift:17`) |
| `places.baseEnvironment` | the login environment, `ProcessLaunchEnvironment.resolution().environment` (`Packages/CommandOSShell/Sources/CommandOSShell/ProcessLaunchEnvironment.swift:66`), as playbooks read it (`Packages/PlaybookCore/Sources/PlaybookRunner/Run/LivePlaybookRunSteps.swift:202`) |
| `counts.panes` | one `CorcPaneCount` per agent pane, in CORC'S numbering (`CorcPaneOrder.ordered`): the projects the app lists (`AppModel.recentProjects`) in order, each project's panes in launch order (`AgentLauncher.panes(projectID:)`), then any other pane sorted by id. It is not the grid's order (a grid shows one project) and not `AgentLauncher.allPanes`' order (a dictionary's). Position 1 = "pane 1", the same numbers the swap map uses |
| `CorcPaneCount.activity` | the pane's status color: working, waiting, idle, ended |
| `CorcPaneCount.isAtLimit`, `.isNearFull` | the pane's board entries' kinds (`hub.board.entries(for: id, at: now)`), read by OrchestrationCore's `PaneAutomationBannerKind.isAtUsageLimit` (the limit banner, a limit hold, a rotation due for the usage limit) and `.isContextNearFull` (a context state, or a rotation due or pending for the context; a rotation due for usage, the budget or the owner is neither) |
| `counts.openAsks` | `CorcAskFeed.asks(from:)` (`Packages/CorcAsksCore/Sources/CorcAsksCore/CorcAskFeed.swift:13`) as shown (after the book), counted by `CorcAskKind` (`CorcAsk.swift:58`); `CorcAskKindCounted` has the same cases |
| `counts.usage` | one `CorcAccountUsage` per account with an exact reading in `UsageStore.quotaFacts`: `facts.fiveHourFraction` and `facts.weeklyFraction` × 100, rounded (nil for a window the plan does not have) |
| `counts.readiness` | `ProviderReadinessSource(usage:).board.providers` (`Packages/SessionAllocation/Sources/SessionAllocation/Readiness/ReadinessBoard.swift:10`) |
| `CorcSettingsState.rotation`, `.limitPolicy`, `.isMessagesOn` | `AutomationSettings.rotation`, `.limitPolicy`, `.messagesEnabled` (`Packages/SettingsCore/Sources/SettingsCore/AutomationSettings.swift:67`, `:84`, `:83`), case for case |
| `CorcSettingsState.isWaitingAlertsOn` | `SettingsValues.waitingAlertsEnabled` (`Packages/SettingsCore/Sources/SettingsCore/SettingsValues.swift:23`) |
| `CorcSettingsState.isUsageOn` | `UsageStore.isEnabled` (`App/Sources/Usage/UsageStore.swift:78`) |

`CorcCounts` holds no text by design (a test walks it): if a future count needs a name, it is a neutral token,
and the name goes in only through `CorcPaneNames.swapped` on the shown answer.

## The question flow (step 6 U3)

`CorcQuestionFlow` (`Flow/`, public, main actor, observable) is the question field's logic; the App holds the SwiftUI
view and a `CorcQuestionRunning` conformer that reads the live services. The flow: `submit()` (nothing for an empty
field or a snapshot run) → the runner `prepare()`s the inputs (`CorcAskInputs`: accounts, counts, places, pane
names) → K1 `answer` → the shown answer (`CorcShownAnswer`: plain lines + Help topic ids). Cues go to
`CorcAnswerPanelInputs`: `helpSearching` around the state read, `modelWaitStarted`, `answerAppeared(wordCount:)` or
`cannotAnswer`; `userEngaged` only for the field, `takeKeyFocus` / `questionFieldBlurred` with the field's use
(`fieldFocusChanged`), and `close()` explicitly gives the key back and rests. Only the NEWEST question shows: a number is taken
at each submit and each close, and a result for an older one is dropped. A `.failed` with a Git repository at or above
the work folder (`CorcWorkFolder.gitRepositoryFolder(dataFolder:)`) gets its own words naming that folder, with the
data-folder Help button. `CorcPaneOrder` numbers the panes; `CorcUsagePercent` rounds a usage fraction.

## Words (CT-217 on, Chase's review list)

| Where | Words |
|---|---|
| No account is ready or unknown (`.noModel`) | "No model is signed in. These Help pages match:" + Help buttons + "Sign in to Claude or Codex for typed answers." |
| Every ready or unknown account is at its own limit (`.atLimit`) | "Every signed-in account is at its usage limit. These Help pages match:" + Help buttons |
| No Corc list for the running Codex version (`.codexNotChecked`) | "I can't use this Codex version yet. These Help pages match:" + Help buttons |
| Codex is off for Corc, a Codex account could answer, no Claude account can (`.codexOff`) | "I can't use Codex for answers yet. These Help pages match:" + Help buttons |
| Any lookup above with NO matching Help topic | the first line without " These Help pages match:" (e.g. "No model is signed in." then the sign-in line) |
| The account the call ran on is signed out | "Claude is signed out." / "Codex is signed out." (the app's own words, `AccountReadiness.reason`) + "Sign in to Claude or Codex for typed answers." + Help buttons |
| Timeout, bad output, a fence kill, a work folder Corc cannot use | "That did not work. Try again in a moment." + Help buttons |

The model-facing text is `CorcPrompt.rules` (Claude: `--system-prompt`; Codex: the top of stdin) and the summary
lines of `CorcStateSummary`.

## How a question is answered

- **Account** (`CorcAccountChoice`): the first READY Claude account not at its own limit; else the first ready
  Codex account not at its limit (only while the audit gate is open, below); then an account whose readiness is
  unknown gets its one try, Claude first. Signed out, not signed in to a plan, no account and not installed get no
  call. One account per question.
- **Work folder** (`CorcWorkFolder`): `<data folder>/corc/work`, mode 0700, checked on every call: a real folder of
  this user's (never a link); its real path exactly `<data folder>/corc/work`; never HOME; never inside (or
  around) an open project; NO `.git` in it or in any folder above it (inside a repository both CLIs would send the
  repository's context — then no call starts and the question fails). Anything left in it (a Finder `.DS_Store`)
  is cleared first without walking it: one `rename` to `corc/stale-<uuid>`, a fresh 0700 `work`, then the
  `stale-*` folders are removed (links removed, never followed). Both legs get
  `GIT_CEILING_DIRECTORIES=<data folder>/corc`. If HOME or a folder above the data folder is itself a git
  repository, every model call fails until that changes. Codex's report file goes beside it in `corc/reply/`
  (checked by its real path too: inside the data folder, never the work folder) and is removed before each call. **The trade:** the data folder is
  under HOME, so the CLIs' own context (Claude's environment block, Codex's `<environment_context>`) sends a path
  that holds the macOS user name (P0 F8). A neutral folder was not cheap: `/private/tmp` is shared and wiped, and
  the read fence denies it. Corc's own prompt text never carries a path.
- **Grounding** (`CorcHelp`, `CorcPrompt`): the topic index (each title and its first line), the best Help
  sections up to about 6,000 tokens (BM25 over light-stemmed words, the title and heading counted twice), the
  counts-only summary, the question. E0 (`docs/corc/help-eval.json`): 55 of 59 covered questions have their topic
  in the top 3 (93.2 %).
- **Claude leg** (`CorcClaudeLeg`): P0's zero-tool form (`-p --model haiku --output-format stream-json --verbose
  --restricted --no-session-persistence --strict-mcp-config --no-chrome --permission-mode dontAsk --max-turns 1
  --tools "" --settings {…} --system-prompt <rules>`), the message on stdin then EOF, 30 s. The audit's environment
  strip. PlaybookRunner's `ClaudeStreamWatcher` checks the init with an any-version expectation before any reply
  line (no tools, a Haiku id, the work folder, no MCP, built-ins only, `dontAsk`, API key source `none`) and kills
  on a mismatch or a tool call. `is_error` is read, never `subtype`.
- **Codex leg** (`CorcCodexLeg`): `codex --version`; Corc's own list for that exact version
  (`CorcCodexToolList.pinned`, this package's `CorcCodexToolLists/`; none → the local lookup, no `exec`);
  `codex login status` (exit 1 → signed out, no `exec`); then one call through PlaybookRunner's seam
  (`CorcCodexFence`): the audit's full fence plus `--skip-git-repo-check`, `-m gpt-6-luna`, low effort and
  `analytics.enabled=false`, 45 s; the audit's event and process watches plus Corc's kill on any shell item. The
  reply is the report file, else the last `agent_message`.
- **The gate.** The seam takes its pass from the audit gate: `PlaybookTunables.isCodexAllowed`, a `static let` in
  code (not a setting; Chase 2026-10-27: it turns on later, with Codex playbooks). While it is false — today — no
  Codex account is picked: the Codex leg makes no call at all. The seam also refuses a catalog whose SHA-256 is an
  audit pin's, so an audit pin never enables Corc.
- **Reply** (`CorcReplyParser`): control, format and replacement characters removed; tool-markup lines dropped; the
  `Help:` line becomes buttons from the catalog only (unknown ids dropped; the ranking's best when none is known);
  at most 1,200 characters. Nothing usable left is a failed call.
- **Bounds** (`CorcCallLimits.standard`): 30 s Claude, 45 s Codex, 10 s for each local Codex check, a 1 s grace,
  and 1 MiB of stdout LINES per call; a line with no newline is bounded by `LineSplitter`'s 16 MiB line cap and the
  time limit.

## The Codex re-check habit (plan §4.5b)

When the installed Codex has no Corc list, a lane derives one (`Scripts/codex-tool-list.sh derive`, `check`,
`record`), proves Corc's fenced argv on that version with at most 2 `gpt-6-luna` turns, then adds the locked JSON to
`Sources/CorcAnswerCore/CorcCodexToolLists/` and an entry to `CorcCodexToolList.pinned` (version, file name,
SHA-256, the derive record and the dated evidence doc), never to the audit's `CodexToolList.pinned`.

## Tests

Fake CLIs only (`/bin/sh` scripts printing P0's stream shapes from `docs/evidence/corc-headless-probe/`), every
wait time-bounded. The Codex leg's tests reach the seam past the gate through a testable import of
PlaybookRunner; the App cannot.
