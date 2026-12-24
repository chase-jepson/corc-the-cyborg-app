# AgentSignalsCore — how Corc reads a live agent pane

Session S1 of the core-three plan (unpublished plan "core-three" §3.3–§3.5, §3.11). Pure
SwiftPM: no AppKit, no processes, no network; the tailer is its only file I/O. It depends on
SessionAllocation only (the limit-hit model is S4's: `UsageLimitHit`, `UsageLimitWindow`,
`ClaudeAutoResumeNotice`). `swift test` runs it; every guard test was revert-checked.

## What it does

- **Reads** a pane's sources into one provider-neutral `AgentSignal` stream: Claude hooks and the
  status line (through the `signals.jsonl` spool), the Claude transcript, the Codex rollout (its
  turn records live-proven by C0b on 0.157.1; compaction, failed-turn and limit records still
  provisional and labeled).
- **Keeps a `Stop`'s whole reply when the rotation may need it** (`ReplyCapture`, R-C1b): a `Stop` line
  holds 1 KB of its reply, and the transcript's turn comes only at `turn_duration`, which Claude does
  not write while background agents or teammates run. A `Stop` whose reply holds a rotation marker (the
  handoff markers, the readiness line; the words are owned here) and is over 1 KB hands its bytes to the
  helper's `keepReply` (never a line with an agent id: the pane hands none of those on); the line names the
  file and the SHA-256 of its bytes (`reply_file`,
  `reply_sha256`), read back as `TurnEnd.capture`. `TurnEnd.capturedReply(from:)` takes a file's bytes as
  the reply only with the line's length and digest. Only the rotation's turn watch reads the file; every
  other reader keeps the 1 KB head. A `Stop` line with a rotation reply (in a file, or whole on the line)
  is also handed on as it is read — `PaneSignalEvent.stopReply`, before the `Stop`'s confirmation and
  whether or not that `Stop` ever passes on: a second `Stop` of the same prompt (Claude's turn for a
  teammate's idle notice, V1n) takes a waiting one's place. The event ends no turn and moves no state.
- **Measures** context with `ContextReadingFold`: Claude's own percent and window from its status
  line, estimated after a compaction, Codex's own formula; never a window table.
- **Decides** with `AgentInputStateMachine.injectionVerdict`: a write is allowed only after a clean
  turn end (or a fresh Claude session start) with nothing since; every hold says why. Failed turns
  are three held states: `limitBlocked`, `contextExhausted`, `turnFailed`. A1's one exception (CX5): a Codex pane's
  `WriteKind.limitContinue` passes `limitBlocked` with its `LimitContinueClearance` (the switch on, a reset the CLI itself reported plus its jitter passed), on
  a limit screen `CodexLimitShapes` read from a captured shape that asks for what the clearance types (`LimitResume`: the line, or a goal's `/goal resume`), with every other hold standing. Rotation's Continue holds there.
  A Codex limit's window and reset come from the failing turn's own token count (`CodexRateLimits.blockingWindow`), or stay unknown.
- **Writes** with `PromptInjection`: a one-line `PromptLine` pasted on its own (write 1a, after the
  verdict); the body, framed by fixed lines carrying its own nonce (`PromptBody`), pasted only when
  `BodyGuard` hands it out after the line's echo (write 1b); a CR only when `EnterGuard` hands it out
  (write 2: verdict again, both echoes seen — the body's after the line's — no new signal, no user
  input). A MESSAGE's echo in a Claude pane is read from its screen alone (`ScreenEcho`): on the
  alternate screen, between the input box's top rule (a named session's name may sit in it) and its
  bottom rule, right under the top one, Claude's plain prompt mark `❯`; after it the box holds the
  write and nothing else, the caret after it — the whole write, at any width (Claude draws by cell diff
  and its byte stream has holes). A draft or blanks
  before it, text after or under it, another paste, a second placeholder, a part of the write, another
  mode's mark (`!`, shell mode), a dialog or any other layout holds the Enter back, and so does a box
  that was not seen empty right before write 1a; Deliver Now still takes the text before it. Every
  other write (the rotation's one-line request, "Continue"), a pane with no screen, and a Codex pane is
  read from the output since the paste (`PasteEcho`), as before. The App passes the screen
  (`MonitorInjectionPane.screen`, the accessor of the Codex screen check, read right before each drain;
  `InjectionPaneState.screen`). Each reason of a held-back write has a `WithholdCode` for the caller's
  record; a missing echo's code says which rule spoke. A write the screen rule held also carries its last
  look (`AutomationWriteOutcome.uncertain`'s `look`, a `ScreenLook`; lane-prec): which check spoke when
  the screen showed no write (`ScreenEcho.Unseen` — the code stays `screenLineMissing`; only the caret
  inside the whole write, `caretInsideText`, has its own words, Chase's ruling 2026-10-14), the cursor, the
  box's rule rows and flags, the view's facts (`PaneScreen.view`, `ViewFacts`: its size and its PTY's,
  SwiftTerm's `yDisp`/`yBase`, whether it has the keyboard, and its feed in frames — `ViewFeed`, handed on
  the read thread and taken on the main one, so frames in flight at the look split a late feed from what
  the screen really showed), every look of the wait and of the line's wait before it, the give-up's own look right after
  the hold, and the output the monitor drained since write 1a — counts, flags, enums and geometry, never
  text. The body bytes
  and the CR are not public. "Delivered" needs both the line's id and the
  body's nonce in one recipient prompt record (`PromptRecordCheck`); a record holds the nonce only with
  the body's whole frame — both lines, the start line's size between them (`BodyFrame`, V1h delta 2).
  The marker scan reads UTF-8 bytes and its work grows with the text only; with a limit it stops at
  that many markers (review-cl1b S1, LOW-5: the hook helper has 200 ms). The frame gives every body at
  least 3 line breaks, so Claude collapses and wraps even a one-line body; the size reads a TAB as a
  space, and the sanitizer writes Claude's paste tag escaped, as Claude does (V1i W, S2). `PromptSanitizer` keeps
  control and format characters out of every body and prefixes any line that reads as Corc's.
- **Drafts** (`DraftTracker`): the keystroke tap reports every user input with `isSubmitKey` (a
  typed Enter), or `isSendNow` (Claude's send-now chord, Ctrl-Return or Ctrl-X Ctrl-S, lane-sendnow: an Enter in a
  Claude pane unless a dialog waits for its answer; another key in a Codex pane, or kept before the pane's monitor
  exists), or `isChordPrefix` (Ctrl-X, and the key or paste after it that ends Claude's chord without sending: a key to the
  draft, never a typed key to the owner's prompt proof). Each `UserPromptSubmit` consumes the OLDEST pending Enter, first in first out: an
  Enter at an idle prompt only within 2 s, a queued Enter (typed during a turn) until 2 s after the
  next turn end, clean or failed — Claude 2.1.295 submits such a prompt at once, 25 ms after the Enter, and
  folds it into the running turn (V1i N(b)); a prompt it queued itself runs 12 ms after a failed end (V1l z2).
  An Enter typed while a `Stop` waits for its confirmation (below) has its window from that confirmation. An Enter no submission took (it accepted an `@`-file or slash completion) is a dud
  and counts as draft input; a submission with no fresh Enter (a cron prompt) consumes nothing. A
  turn Claude starts on its own for a finished background task (`automaticPrompt`, its
  `<task-notification>` `UserPromptSubmit` in the shape Claude builds, V1h delta 1, review-cl1b LOW-1)
  is no submission: it takes no Enter. When that hook line is lost, the turn's transcript record
  stands in (`automaticPromptRecorded`, counted once by prompt id; read after the turn's end, it reopens
  nothing). A prompt the hook read as a notification is the owner's after all when its record says a
  person typed it. An Enter
  on a dialog sends nothing. **I1b drains `signals.jsonl` before recording each user Enter**, so a
  dialog's signal is applied first; a dialog signal that still arrives late drops the Enters stamped
  at or after it.
- **A Codex approval overlay** (CX3, #58; `Codex/CodexApprovalShapes`): Codex writes no record while it waits at one, so the App's screen
  watch reads each Codex pane on every tick (`AgentPaneMonitor.noteCodexLook`), and the tap reads it at each key. Only captured shapes read as
  an approval (`CodexScreenReading.approval(kind)`: exec, patch, an MCP tool, a form; anything else stays `cannotTell`, which holds). A look
  sends `screenDialogShown` or `screenDialogGone`, which give the `.dialog` phase (`awaitingPermission`) over the phase it covers, and hand it
  back when it goes; a look's stamp moves no `phaseAt`, so a record stamped earlier still releases the pane. A key whose own look positively reads an
  overlay, with no frame in flight and newer than the key before it, is a dialog key: no draft, no `lastPromptInputAt`, no typed key to the owner's proof. Any
  other key is draft input (fail closed). A form's typed text is no draft, and goes with the form; while it shows, `unsentInput` says `draft`, so a
  rotation won't retire it. An exec or patch approval that comes after a paste waits 1 s (Codex's own rule), so a Codex CR goes within
  `PaneInjectionRunner.codexEnterWindow` of the last paste's start; past that, on a look that began `codexEnterSettle` after the paste went in, when one held back
  has drawn; never between. It goes after one last look at the screen and with no frame since, all checked under the monitor's lock (`EnterHeldBack`). An MCP
  tool's approval has no such delay: that gap is open (`docs/evidence/codex-approval-cx3-2026-11-02.md`). `docs/evidence/codex-approval-cx3-2026-11-02.md`.
- **A settled look frees an idle Codex pane (CX8g).** `notingBoxLook` takes a read of the idle main box, quiet for a message's settle with no turn open. It answers all unsent input for good, whatever key made it (text erased by ctrl-U, a dud Enter, an arrow), for the rotation's look, a handoff request and a message, and it closes the breaker. A box that holds text never reads empty, and a look that can't read answers nothing. `InjectionHold.ownWriteInBox` holds every write but Deliver Now while Corc's own text stands in the box with no Enter: a prompt's record or that look ends it, and a clean turn end doesn't. Claude keeps its Enters, its drafts and its breaker.
- **A capped Codex box still proves the write (CX8g).** In a short pane Codex caps its box and scrolls (`↑` on the first row, 0.166.0, `codex/cx8g-capped-box-screens.txt`), so on a cut status row the first word is gone from view. `CodexScreenReader` then reads the box's rows, in order and with white space and the mark off, against the end of what this write pasted, with the caret right after them. No first byte, another text, a box scrolled back, `/side`'s hint or Codex's queue hint each hold. A session with a V1 sub-agent holds as before. A message counts too (CX8h, `codex/cx8h-message-box-screens.txt`): empty rows inside its text stay in what is read, a body past 1,000 characters counts as its `[Pasted Content N chars]` with N what went in, and where the last row fills the width the caret stands at the start of the next. The first word's rule refuses the queue hint too: at 40 to 65 columns it pushes `/side`'s hint off, on Codex's real draw, and nothing else tells that box from main's. Main's box with its turn running holds on a cut row, and that turn holds a write in any case.
- **A Codex body's echo: bytes or rows (CX8j, `codex/cx8j-holed-writes.jsonl`).** Codex draws by cell diff, and a body's paste redraws rows the line's paste held, so a cell that already holds the right character gets no byte, and both copies of a nonce can break, at any width (live, 1 of 5 messages: the text stayed in the box). `EchoCheck` still asks the output first. If the bytes miss, the body also shows when `CodexScreenReader.boxHoldsOwnWrite` reads this write on the rows: all of it, or a scrolled box's end by the `isScrolledOwnWrite` rule, with the caret right after it. It asks a main reading on the same look, and refuses `/side`'s hint and the queue hint. A first byte goes only on a main reading, and a key since stops the write first. A rotation's request and a line's own marker stay on the bytes. Claude's messages keep their own screen rule.
- **Plan mode's status row (CX8h, `codex/cx8h-plan-mode-screens.txt`).** On a cut row Codex draws `… Plan mode`, which doesn't end in `…`. The reader takes exactly that note off and applies the same strict rule to what's left: at about 40 columns no item shows, so it holds, in its own words. `/side` and a V2 sub-agent draw no note and never read as main. `CodexScreenReader.showsPlanMode` reads the note on a positive look only, for a built handoff: Shift-Tab writes no record until the next turn.
- **A Codex look across a size change says nothing (CX8g).** `CodexScreenReader.read` is the one rule: rows read inside `ViewFacts.redrawSeconds` of a size change read `.cannotTell(.sizeSettling)`, never a problem and never main. `PaneInjectionRunner` waits that out for every kind of write, up to `sizeSettleWait` before the first byte and up to its echo deadline after it; `MonitorInjectionPane.writeEnter` looks again. Past the wait the hold stands, in its own words. A sub-agent or an approval read there holds as itself. `CodexBoxWatch` keeps its count through the window (CX8h). A redraw's last frame can come late, so once the size changed inside the wait, the same wait covers the quiet rule when that is all that holds, on the same bound.
- **An Enter once answered stays answered (CX8d, Codex only).** `monitor.noteBoxLook(_:)` takes every look at the input box. A settled read of the idle main box, with an unseen Enter pending, answers that Enter for good, and a turn Corc typed (`noteAutomationWrite`) that ran to its end answers one from before its write. A look that can't read the box brings nothing back: a shrink of even one row hides Codex's box until the redraw (`LookAcrossResizeTests`, `ViewFacts.isAcrossResize`). It counts for the rotation's look and every automatic write: a handoff request, a message, Continue and the limit's continue (CX8e). Claude keeps every Enter.
- **Who started a turn** (V1j, Claude 2.1.296): a cron or `/loop` fire and a quota auto-resume fire a
  plain `UserPromptSubmit` that looks typed. Only the transcript user record with the same prompt id,
  about 0.1 s later, tells: `turnOrigin` "human" is a person; any other value is Claude
  (`ClaudeUserPrompt.isClaudeStarted`; a cron fire's record is `isMeta` with no `origin`, and the parser
  reads it as a prompt). A fire whose prompt is a slash command (`/loop 5m /some-skill`, a task with a `/`
  prompt) writes the command's own record (`<command-message>…<command-name>…`) with `turnOrigin`
  "scheduled" and no `isMeta`, `promptSource` or `origin` (lane-cl3c, a live zero-spend probe:
  `Fixtures/claude/cl3c-slash-fires-2.1.296.jsonl`): a prompt Claude started. A person's slash command
  writes that record with `turnOrigin` "human" (`personCommand`): it names its prompt, and is no prompt
  itself. So does a local command's output record with a prompt id: a `/goal <c>` typed at idle names its turn
  only in its "Goal set" `<local-command-stdout>` record (V1l delta 3; its `<command-name>` record has no
  `turnOrigin`). Bash and interrupt records, local-command output with no prompt id, and a command record with
  no `turnOrigin` (`/cost`, `/exit`), stay Claude's own. A prompt folded into a turn (`queued_command`) whose
  `origin.kind` is there and not "human" is Claude's own input (`promptAbsorbed(isAutomatic: true)`): a
  notification, or an auto-continuation such as the "Goal set" a `/goal` typed while busy queues (V1l delta 2). A record that says Claude makes the turn Claude's own
  (`automaticPromptRecorded`: `turnSettle` `backgroundTaskTurnRunning`, and the rotation's background-task
  interruption — but a running rotation hears the typed-looking line first, as "you typed", A9; that fix is
  lane rot2's, in SessionRotation).
- **The Enter of a typed-looking start waits for its record** (V1j delta 1, review-cl3b SHOULD-1): EVERY
  Claude turn start that would take an Enter HOLDS it until its record says who started the turn — a cron can
  fire at any idle moment, 0.3 s after an owner's Enter that sent nothing as well as 3 s after. A person's
  record (or command record) takes it; a Claude one gives it back untaken; past `originWaitSeconds` (1 s)
  the prompt takes it as before — or past `originWaitBehindSeconds` (5 s) while the transcript reader is
  behind: its last read stopped with more to read, or the file is not there (review-cl3b round 2 LOW-A). Its hook line's prompt event, with its proof, waits as long: the owner's
  own prompt is proven ~0.1 s after its start, often in a later drain (`LimitWatchPane` matches the proof to
  the start by prompt id and stamp). An Enter typed during a turn that no prompt took by its end is held too —
  a cron that came due during the turn fires right at its end — save on a CLI that queues a prompt typed while
  busy and runs it then (`queueingVersions`: 2.1.293, C0 R-C6).
- **An older turn's late failure** (review-cl3b LOW-1): a Claude failure stamped before the open turn
  started — its transcript record read after the next turn's line — adds its block, but the phase, the open
  turn and the mark that Claude started it stay as they are.
- **One prompt id per turn** (V1j delta 2): a `UserPromptSubmit` with the running turn's id came
  mid-turn — a prompt typed while busy, or a notification (`midTurnPrompt`, `ClaudePromptTurns`). It starts
  no turn; the typed one takes its Enter and gets its own prompt event, but files no proof under the
  turn's id (the only record with that id is the turn's own prompt's); a notification marks the turn
  `backgroundTaskTurnRunning` until its end.
- **A Claude `Stop` ends its turn only once that is confirmed** (V1l R1, delta 1; `ClaudeStopConfirmation`):
  a Stop hook can refuse a `Stop` — an active `/goal`'s judge, or any blocking hook of the owner's — and the
  SAME turn goes on (live: 5.1 s later, same prompt id, a second `Stop` with `stop_hook_active` true). The
  first `Stop` cannot tell. So the pane holds a Claude `Stop` back — the machine, the rotation's capture and
  fold, the limit watch and the message loop see nothing of it — until word of its turn's end: the transcript's
  `turn_duration` stamped at or after it (it lands only after the turn's FINAL `Stop`, 80 ms after it live), the
  next turn's start, or the session's end. The turn's own work after it (a tool, a dialog, a compaction, a
  prompt or failure of its prompt id) or a Stop hook's `isMeta` "Stop hook feedback:" record stamped after it
  drops it: the next `Stop` waits in its place. Meanwhile the pane reads the turn as running. Bounded: past
  `confirmSeconds` (10 s) it passes on as before — at once when the hooks named no transcript, at the drain's
  end when the named one is not there or lost (no `turn_duration` can come). A feedback record read after such
  an unconfirmed pass holds the pane until the next clean turn end (`stopWentOnReason`). Cost per turn end: the
  `turn_duration`'s lag plus one drain (0.25 s timer), about 0.1–0.75 s of "working"; the quiet-output rule
  holds a paste about as long. `TurnEnd.isStopHookContinuation` carries `stop_hook_active` (informational).
- **Clock steps**: a hold (a prompt, a tool, a dialog) always applies in arrival order, even when the
  wall clock stepped back; only a release (a turn end, a fresh start) stamped before the phase applied
  last is refused.
- **Gates** writes on the CLI version (`SignalSupport`, Chase's 2026-10-23 ruling, lane-anyver, H1, CX6): every version
  `CLIVersion` can read — one it can't holds (`versionUnknown`); Codex only with Settings ▸ Automation's "Type into Codex sessions" on (A20,
  CX7; off until clicked, the live kill switch). While a Codex sub-agent may run, every typed kind holds at every check, Deliver Now and the
  limit's continue too (M3, `CodexSubAgentLedger`). A fresh Codex pane's message and handoff request may stand on a positive read of its idle main box
  (`ClaudeBoxLook(codexOn:)`, "same rule"). A pane whose own
  `SignalSelfCheck` found a change in what Corc reads (an
  unknown hook event, a field C0 saw that is gone, an unreadable record) holds every write kind at every check, Deliver
  Now included (`WritePause.contractChanged`, its findings as the words: event and field names, never a value). A
  pending self-check holds nothing on Claude. On Codex it holds once the generation has seen a turn or its one first write went
  (`WritePause.selfCheckWaiting`, A4). A reading is `exact` only once that self-check saw what it rests on, with no finding:
  Claude's main chain `Stop`, a status line with its window and one with its `current_usage` counts; Codex's turn end and a
  token count with its window (`SignalSelfCheck.exactReadCaveat`; else `.estimated` with `.signalsUnconfirmed` — naming what
  is still missing once the turn end came — or `.signalsChanged`). For Claude that is not the whole `.passed`, which waits
  for a `turn_duration` Claude skips while a teammate lives. What still keys on a Claude
  version — the team footer layout, the scroll inputs, the queueing of a busy prompt (2.1.293) — reads
  `AgentPaneSignals.reportedVersion` alone (its status line), never the launch's cached `--version`, which a Claude
  update leaves stale (corc's A2): a pane that reported none is unproven. `CLIVersion` reads the first word that starts
  with a digit (after an optional `v`/`V`) and only when it is whole numbers joined by dots (`2.1.310-beta` is none, and
  holds; `2.1.310-beta (built 1.2)` is none too, never `1.2`: delta LOW-D3). A hook line cut to fit the spool's cap keeps
  its `missing` fields through every trim (review-anyver LOW-4).
- **Codex's screen must show its main conversation** (CT-122, lane-cx9): every Codex verdict reads
  `VerdictContext.codexScreen` — `CodexScreenReader` over the pane's screen (`PaneScreen`: the App's SwiftTerm
  rows, its cursor, `CursorVisibilityTracker` fed the same bytes, and whether a frame is half drawn) and the
  pane's `codexThread` (`CodexThreadWatch`): whether its rollout — the records before the pane's tail began
  included, scanned once — showed `spawn_agent` or Codex's `SubAgentActivity` / `CollabAgentToolCall` item
  (`CodexRolloutRecord.subAgentThread`), and the thread's own name from `<CODEX_HOME>/session_index.jsonl`,
  trimmed as Codex shows it. Both are read on the pane's own queue (`CodexThreadFiles`), never under the
  monitor's lock, which the main thread takes on every key and verdict (review-cx9 MUST-B). The scan is
  linear — each read searched once for the marker bytes, only a hit's line decoded — and until it reports
  the pane counts as having had a sub-agent; a hit in a line over 1 MB, a read error, a short read and a file
  over 512 MB count as one. A sub-agent's conversation holds every
  write kind (`codexSubAgentShown`: "Codex is showing a sub-agent's conversation, so Corc holds its
  messages until you go back to the main one.", provisional): a V2 sub-agent's `Viewing sub-agent` input box,
  or a sub-agent label (a backticked path, `name [role]`, `[role]`, `Agent`). Main reads only from
  `Main [default]` as the LAST item (Codex puts the label after the thread's name), or — in a session that
  never had a second thread — an uncut status row whose tail is ` · ` and the thread's own name (Codex titles each
  thread from its first message), alone or with a right-hand note, checked before the label tests so a title
  such as `Fix [P1] bug` or `Agent setup` reads (review-cx9 LOW-A); or a whole status line of two or more
  items ending with the folder. A missed spawn AND a V1 nickname equal to the main thread's name reads as
  main: the accepted floor (review-cx9 N3). Everything else holds (`codexScreenUnclear`):
  no view, not the alternate screen, a half-drawn frame, the cursor hidden or outside the input box (the
  footer is read from the screen's bottom; input rows up to the prompt, `›` or `»`, as far as the screen
  goes), shell-command mode (`!`), no status line, a status line cut with `…`, no label after a spawn
  (`labelMissing`: a V1 sub-agent's bare nickname), or a last item that is neither (`labelUnclear`: a bare
  nickname, a hint row, a custom status line, a name Corc couldn't read). `MonitorInjectionPane`
  reads the screen after each drain, for a Codex pane only; a pane made with no screen reader holds. Shapes:
  `docs/evidence/codex-0161-subagent-screen-2026-10-10.md`.
- **Codex's effort animation** (review-cx9 DELTA 4, lane-cx10): when the reasoning effort changes to Max or
  Ultra, Codex 0.161.0 animates its status line for 2.5 s and draws every frame cut at the width with no `…`.
  A status row that doesn't start at its two-column inset (the old row sliding out, the tier's letters)
  can't tell (`statusLineMoving`). A row that holds only a known mode indicator (`Plan mode`), right-aligned,
  is a pane so narrow that Codex gave the status line's left part no width: it holds as `statusLineSqueezed`
  ("Codex's pane is too narrow to show its status line"). The fade-in's row starts at the inset, so a main reading also holds for
  `CodexScreenReader.keyAnimationSeconds` (3.5 s) after the owner's last key in the pane
  (`AgentInputStateMachine.lastUserInputAt`), every write kind and checkpoint, Deliver Now included
  (`keyJustPressed`). Every animation seen live started from a key (the `/model` picker, ctrl+/ from a `/side`
  conversation to main); a cut fade-in row that no key started reads as the screen shows it. Shapes:
  `docs/evidence/codex-0161-effort-animation-2026-10-10.md`.
- **A pane too narrow for Codex's status row** (#87): the label is cut off, so a cut row reads as main only in a session with no second thread, when the row can
  be this thread's own, and when the screen proves it: main's empty box, or this write's own text after a first byte that went in on a main reading (`MonitorInjectionPane`). A
  `/side` conversation writes no record at all, so the proof is what Codex draws. An owner's draft holds. Shapes: `docs/evidence/codex-narrow-pane-2026-11-03.md`.

- **Claude's screen must show its main conversation** (cl5a; PQ-3, review-cl5d M1; Claude's CT-122): every Claude
  verdict reads `VerdictContext.claudeView` — `ClaudeViewReader` over the same screen, in BOTH verdict builders
  (the App's service verdict and `MonitorInjectionPane.drain`). Positive evidence only, from lane-v1o's 2.1.302
  screens (`docs/evidence/v1o-claude-team-footer-2026-10-18.md`): main is the agent list's filled dot `⏺` on its
  first row, `main`, with no `@name` in the input box's top rule; a teammate's view is that label, or the dot on
  another row — both survive Corc's own paste hint and a 58-column pane. A teammate's view holds every
  write kind at every check (`claudeTeammateViewShown`: "Claude is showing a teammate's conversation, so Corc
  holds its messages until you go back to the main one.", provisional). A screen Corc can't read — a
  half-drawn frame, no input box (a dialog in its place: "Background this session?" has no hook, review-cl5d
  SHOULD-2), the list focused (`❯ ` on a list row), no single dot it can place — holds before the first byte only
  (`claudeScreenUnclear`): after it Corc's own hint replaces the mode line, and a hold there is final (the
  breaker). Off the alternate (full-screen) view, the rows may be scrollback: with a teammate or a background
  sub-agent alive (`SessionDependents.hasAgentConversations`, stale means held) every write holds at every check
  (`claudeNotFullScreen`: "Claude isn't showing its full-screen view, so Corc can't see where typed text would
  go.", provisional); with none, no teammate's view can show, so it reads as no list and Corc types as it always
  did — screen reader mode keeps the classic view (CT-165), and the trust dialog draws on the main screen
  (review-cl5d MUST-1). The layout is proven on `SignalSupport.provenLayoutVersions` only (2.1.302, 2.1.303, 2.1.308, 2.1.310),
  read there as above, byte for byte. On any other version (every one is written to, lane-anyver A1, review F2), a
  session with an agent reads no list as unclear, and main only on the whole recorded shape (`showsWholeMainShape`):
  `⏺ main` alone on the list's first row, at least one row under it and none of them named `main`, each of those a
  name, a description and a recorded status at its end (`idle`, or a ticker such as `12s` or `1m 0s · ↓ 67.6k tokens`,
  with `· N queued` or not), no row anywhere that says `Viewing @`, no row from the box's top rule down that names a
  listed agent with `@` (the lead's own flow names teammates so in its main view: "Teammate @v1o-mate finished"), and
  no listed agent's bare name as the top rule's label (delta LOW-D1); a teammate's view still reads positively (LOW-3).
  A version joins that list through its re-check's K10 row, "team footer layout":
  V1o's F5 and V4 screens, main and teammate view, at 120x40, 80x24 and 58x24. No list holds nothing; a pane with no
  view reads as main (Claude starts there; only a key or a click in the view switches it). Both builders read it as
  `ClaudeViewReader.read(_:of:)`, with the pane's own agents and reported version. The empty-box look answers no view
  hold.
  A known hold: a
  list with more agents than a short pane shows, cut so that `⏺ main` is off screen, reads unclear — "Corc
  can't tell which Claude conversation shows." before the first byte — until the list fits again
  (`ClaudeViewReaderTests.testALongListThatCutsTheMainRowHoldsUntilItFits`; synthetic, no capture shows Claude's
  own way with a long list).

- **Rule 4 reads a Claude lead's own rows** (cl5b, the region rule; CT-176, PQ-1 and PQ-2): a lead at its prompt
  whose teammates work keeps printing their 1 Hz ticker under its input box (V1o F1), so the byte rule ("output
  quiet 1.0 s") never reads it quiet. For Claude, rule 4's output term is also met when the lead's rows — the top of
  the screen through the input box's bottom rule (`ClaudeLeadRegion`) — stood still 1.0 s, the view drew every frame
  the monitor read (`TerminalModeTracker.lastFrameSequence`, any bytes), and the flow is known to sit at its bottom.
  It loosens that term only: every lifecycle hold (a turn the hooks know runs), cl5a's holds, the drafts and every
  other rule stand. Both builders read it as `ClaudeLeadRegion.reading(on:of:)` from the screen's
  `PaneScreen.leadRegion`; nil — no view, a reported version off `provenLayoutVersions` or none reported yet, a Codex
  pane, or a launch that registered no team hooks (`Configuration.hasTeamHooks`, the launch's own fact the App passes
  on; review-anyver LOW-2: the rule leans on their report hold) — is the byte rule. It stays keyed on the version (lane-anyver P3): its bottom proof rests
  on where Claude draws its scrolled marker, which no shape on screen can vouch for.
  - The App keeps one `ClaudeLeadRegionWatch` per pane's view, dropped with it: a look after each main-queue turn of
    frames and at every screen read (the same hop as the read), stamped with the newest frame's read time; a look at
    another PTY session's frame starts it over. The box is found structurally (review-cl5d S1): `inputBox`, the
    cursor on a box row, at most `maxRowsUnderBox` rows under it, the PTY the view's size. A half-drawn look is no
    reading (S3); a look with no box leaves no quiet time.
  - The bottom (review-cl5d M2): no pinned "at the bottom" marker exists, so a look proves it — the main
    conversation, the lead's spinner on the flow's last row (top rule − 2) or right above a `⎿ Tip:` block that ends
    there (its wrapped rows exactly five blanks, then text), and no scrolled marker anywhere. Claude draws the marker on
    every scrolled frame, a net 1-row scroll included (lane-v1p Z6); `… (click) ↓` is only its default form (macOS, the
    default `scroll:bottom` binding, mouse clicks on, a mouse event seen), so every form counts: a row with `Jump to
    bottom` or `N new message(s)` (review-cl5b SHOULD-1). A look that shows the marker, or another conversation, ends
    the proof (review-cl5b MUST-1). The proof also ends at a write that may scroll (the owner's, and Corc's
    injector's, read by `PaneScrollInput`, an allow-list), a resize, a look with no box, a new session; a frame read less than
    `scrollSettleSeconds` (1 s) after such a write proves nothing. On `SignalSupport.provenScrollInputVersions`
    (2.1.303, lane-v1p; 2.1.308 and 2.1.310, their V1k Z rows) only the wheel up, Page Up and what no probe named end it; on 2.1.302 every key but text,
    Backspace and Return, and every mouse report but hover, ends it. An idle lead draws no spinner: the proof comes
    from its turns — in a team session, the one that spawned the team.
  - The report hold's bound R2 (`endingReportWait`) reads the transcript alone (review-cl5d SHOULD-3a), so it is the
    same under either quiet rule.

## A sub-agent's hook lines are not the pane's own (review-install MUST-1)

Claude 2.1.296 fires the SESSION's hooks for what happens inside a sub-agent or an in-process teammate. The
stdin carries the main session's id, transcript path and prompt id; only a top-level `agent_id` tells. The helper
keeps it in the spool line (`ClaudeHookProjection`, through every trim), and `ClaudeHookEvent.agentID` reads it
back. No key, null and "" are the main chain, so a spool line written before this still reads; a value that is
no string makes the line unreadable (a hold, fail closed).

By the 2.1.296 binary's hook inputs, four of the events Corc registers can carry an agent id: `PreToolUse`,
`PostToolUse`, `PermissionRequest` and `StopFailure`. Each becomes `AgentSignal.Kind.subAgent`
(`SubAgentSignal`), and the rule is one sentence: **a line with an agent id never moves the pane's phase, never
blocks it, and never says the pane's context is full or its account at a limit.** `SessionStart`,
`UserPromptSubmit`, `Notification`, `PreCompact`, `PostCompact`, `Stop` and `SessionEnd` never carry one on
2.1.296; one that does is `unrecognized` (it holds until the next clean turn end), never the pane's own event.
Since cl5a Corc also registers `TeammateIdle` and `SubagentStop`, each an agent's line (`wentIdle`,
`stopped`); one with no `agent_id` is an agent Corc can't name (`SubAgentSignal.unnamedAgent`), never the
pane's own or unknown (2.1.302 always names it, V1o V11). A `PostToolUse` of `SendMessage` is `messageSent(to:)`:
the spool line keeps that one value of its tool input, `message_to`.

- **A teammate's report is due** (cl5a; review-cl5d M3, S5; V1o F6): a `TeammateIdle`, a `SubagentStop` (an
  interrupted teammate sends only this) or a `SendMessage` that reaches the lead makes Claude start a lead turn with
  NO hook, 0.1–0.4 s later. Every `SendMessage` reaches it — `team-lead`, `team-lead@…`, `main`, `*`, none read, a
  lead named otherwise — but one to a name this session's agents go by (their lines' `agent_type`; SHOULD-3b). From
  that line, in any
  phase, every write kind holds at every check (`teammateReportDue`: "A teammate's report is coming. Corc
  waits until the turn it starts ends.", provisional; the badge "agent is working"). The turn shows by its
  transcript record (V1n delta 5: a main user record with the running prompt's id and no `turnOrigin`, `origin`,
  `promptSource` or `isMeta`, its text "Another Claude session sent a message:" and `<teammate-message`), read as
  `teammateTurnRecorded`: it opens the turn as the session's own (`turnRunning`, never a background task's, so
  the rotation's look still says "kept working after its handoff"), a waiting `Stop` of the running prompt goes on
  into it, and the rotation's turn watch takes no entry for it (the two-`Stop`s rule reads "went on"). Its
  confirmed or failed end ends the hold — and so does the end of any turn that BEGAN at or after the line: a
  sub-agent's hand-back or a message to `main` is a `UserPromptSubmit` and a turn of its own, and frees writes at its
  end (SHOULD-1; with a teammate alive that turn's `Stop` waits 10 s, and a notice queued behind it makes it go on).
  With neither, the hold ends `reportWaitSeconds` (15 s) after the later of its line and the pane's newest
  main-chain signal, with the transcript read to its end (checked at each drain's end). The bound is the transcript's
  alone (SHOULD-3a): rule 4's `recentOutput` guards the screen on its own, so the bound loosens nothing, and a lane
  that changes rule 4 (cl5b) changes it in one place. Its cost: a plain sub-agent that stops inside the lead's own
  turn holds up to 15 s after that turn's end — nothing tells a teammate's `SubagentStop` apart. The two events are
  registered on every Claude version at or past `SignalSupport.teamHookMinimumVersion` (2.1.302, V1o; 2.1.303 and
  2.1.308 too, V1k K10; review-cl5d LOW-4; lane-anyver P3), compared as numbers: no older binary was on this Mac to
  prove it takes them, and one that rejected an unknown event would drop every hook and the pin. A later version that
  dropped them fails closed: refused, no hook runs and no first turn ever ends; ignored, rule 4 stays the byte rule off
  the proven layouts, as on 2.1.300. A pane launched while Corc has no cached `--version` line for its CLI
  (`AgentCLIChecks.cachedVersion` nil) runs without the team hooks until it relaunches (review-cl5d LOW-c).

- **"Sub-agents are alive"** is its own signal: `AgentInputStateMachine.subAgents` (`SubAgentWatch`) keeps each
  agent's newest line (`lastSignalAt`, `isActive(within:now:)`), at most 32 agents. Its `SubagentStop` and
  `TeammateIdle` are not read here (an end can come more than once per agent, V1n; counting one would only let a
  rotation through sooner), so read it as "alive at least until then". The pane's
  own `Stop` also counts Claude's running background tasks (`TurnEnd.backgroundTaskCount`). Nothing reads the
  watch for a rotation rule yet.
- **A sub-agent's permission prompt** shows in the pane, and an Enter would answer it. It holds writes
  (`permissionPrompt`; the state reads `awaitingPermission`) and moves no phase of the pane. It ends at that
  sub-agent's `PostToolUse` of that tool (the owner said yes and the tool ran) or at its `StopFailure`. An Enter
  typed while it shows answers it: no draft, no prompt input. Two limits, both OPEN: (a) the pane's own next turn
  end, clean or failed, also takes the hold away — EARLY, while the prompt may still show; (c) a DENIED prompt
  fires no `PostToolUse`, so it holds until the pane's own next turn end. Their real ends are Claude's
  `PermissionDenied`, `PostToolUseFailure` and `SubagentStop`; Corc registers only the last, and ends no
  prompt from it (no line that says an agent stopped ever let a write through before).
- **Claude's own notice of a prompt** (`Notification`, `permission_prompt` or `elicitation_dialog`, about 6 s
  after it shows) carries no agent id. It is the pane's own only when the pane's own tool call is pending: a
  main-chain `PreToolUse` with no `PostToolUse` yet, in a turn that has not ended. Any other such notice is not
  the pane's: it moves no phase (read as the pane's own it left an idle lead in a dialog for good, and made a
  full lead read busy) and tells a waiting `Stop` nothing. Writes still hold: with a sub-agent's request on
  record it is that prompt's notice and ends with it; with none it holds until the owner's next proven prompt in
  the pane (one that took the owner's own typed Enter).
- **The kept case (V1m z5c):** a compaction's own summary request runs under an agent id, and when the owner's
  own `/compact` fails, that request's `StopFailure` is the only word that the compaction is over.
  `AgentPaneSignals` passes a failure with an agent id that called no tool, while the pane compacts for a typed
  `/compact` (`PreCompact.trigger` "manual"), on as a failed turn of kind `other` — whatever its error. An
  automatic compaction runs inside a turn of the pane, which goes on or ends with its own signals: its
  request's failure ends nothing. In any other phase, and from a sub-agent that works, the failure is the
  sub-agent's own. Its limit: a NEW sub-agent whose very first request fails during a typed `/compact` has
  called no tool either, so its failure reads as the lead's failed turn (kind `other`: a hold, never a full
  context; fail closed).
- **What an agent id can't tell (OWED, by the binary only):** `PreCompact`, `PostCompact`, `SessionStart(compact)`,
  `Notification` and `UserPromptSubmit` are built without the tool context, so their stdin has no `agent_id` even
  when the event is a sub-agent's. A sub-agent's own compaction would read as the pane's. Not seen live.
- A sub-agent's line is none of the machine's `recentSignals`, so a busy teammate stops no paste's Enter, and it
  says nothing to a waiting `Stop` (`ClaudeStopConfirmation`).

For the rotation: `isTurnOpen` keeps a full context reported over an open Claude turn from reading as a safe
point, and `turnSettle(now:)` answers `turnRunning` for ANY open Claude turn at the look before a retire — one
that started with no `UserPromptSubmit` too (a teammate's idle notice starts one live, V1n; review-rot4). The old
answer, "settled, since A9 stops a rotation for a prompt", assumed every Claude turn starts from a prompt A9
hears. A sub-agent's hook lines open no turn, so they never make the look say "running".

## What ends with a Claude session's process (review-install S1)

`AgentInputStateMachine.dependents` (`SessionDependents`) is the one fact a rotation asks: the teammates, the
background sub-agents, the other background tasks and the scheduled tasks the session still has. Sources, as
seen live on 2.1.296 (V1n):

- **The session's own `Stop`.** `background_tasks` lists every background task that is running or pending, each
  `{id, type, status, description}`; the helper counts them by `type` word into the spool line
  (`background_teammates`, `background_subagents`, `background_shells`, `background_other`) and counts
  `session_crons`. "teammate" is an in-process teammate — listed "running" while it works and while it sits idle;
  "subagent" is a background sub-agent. Every other listed task is a background task (corc's ruling, fail
  closed): "monitor", "workflow", "MCP task", "dream", "auto-mode scan", "memory import", "cloud session", and
  any word Corc does not know. One word counts for nothing: "shell", a background shell, is an OS child
  that the rotation's process scan holds for with its own banner.
- **A sub-agent's own hook line since that `Stop`** (`SubAgentWatch`). An agent FIRST seen after that `Stop` is
  in none of its lists: it always counts on top, as a sub-agent — it must not hide behind a listed one that sits
  silent. Agents seen before it, with a line since, are covered by the list as far as the list goes. "Alive at
  the last `Stop`, or seen since." (A listed teammate whose first line comes after that `Stop` counts twice:
  fail closed.)
- **Unknown = held.** An entry with no `type`, a list that is no array, a count that is no whole number, and a
  `Stop` line whose tasks name no kind (an older helper's) all count as background tasks.

**What it cannot tell** (say so wherever it is used):

- It is only as fresh as the session's last `Stop`. An agent that ended since then stays counted until the
  session's next turn end; an empty list there clears it. A session that takes no further turn never updates.
  A failed turn lists nothing, so the last list stands. Stale means held: the owner has Rotate Anyway.
- A teammate's own foreground sub-agent is in no list, and neither is a failed agent. A teammate reads "running"
  whether it works or sits idle.
- Codex panes have none.

`SubagentStart`, `SubagentStop` and `TeammateIdle` would give exact hook-time edges. Corc registers the last
two (cl5a, from `SignalSupport.teamHookMinimumVersion` on) for the report hold; `dependents` does not read them yet.

**Before the first prompt (lane-proc R2b).** `AgentInputStateMachine.turnActivitySinceStart` is `false` only for a
session whose start line came and that has had no prompt, turn, tool call or compaction since; `nil` before the
start line; `true` in every other case, also one it can't tell — and for good once a signal came that Corc
could not read (`unrecognized`: a line may have been missed, and it could be the first prompt). The rotation's process scan trusts a `false` to
mean "the agent has run nothing yet" (`LaunchTimeProcesses` in OrchestrationCore), so ask it only on a drain made
after the process tree was read (`AgentPaneMonitor.drainForWrite`), and take an undrained spool as no answer. It
rests on Claude's `UserPromptSubmit` hook line being written before that turn can start a tool.

## The rotation's look, and a handoff that went stale (review-rot4)

`AgentPaneSignals.turnSettle(now:since:)` is what a rotation asks before it retires the CLI. `since` is when its
handoff was taken (`HandoffMark`): the turn end whose reply holds the handoff's nonce, or the time Corc
began to build one. For a Claude pane, anything its own main chain did after that is `activitySinceHandoff`: a
prompt, a tool line, a `Stop` that passed, a `Stop` that still waits for word of its turn's end. A turn can
start with no `UserPromptSubmit` (a teammate's idle notice, V1n) and END again before the look, so "is a turn
open" is not enough. Not counted: a sub-agent's hook lines, Claude's idle notice and a sign-in notice, and a
record of the answered turn itself that is read late (its stamp is before that turn's end). The answered `Stop`
itself, still waiting for its confirmation, is `settling`: the look waits it out. A written handoff whose
answered turn end is not among the pane's 64 recent signals can't be placed: activity (fail closed). The answered
turn end is the FIRST recent one that holds the nonce: a later reply that repeats the markers (an updated handoff
after a teammate's report) is activity. Signals count by their stamp, not their place: a record that lands while
the answered `Stop` waits is applied before it, and still counts.

Still open (a later lane): a turn with no tool call that still runs at the look, before any hook line of it.
Only the transcript's record of the idle notice shows it.

## What the rotation reads of a Claude session (Chase's rulings of 2026-10-12)

- **Whose compaction it was (Q117).** `compactionFinished(postTokens:byOwner:)`: `byOwner` is true only for a
  `PostCompact` whose `trigger` is "manual" — the owner's own `/compact`. "auto", no word and every Codex record
  are false; the rotation's fold tells a Codex `/compact` by its turn (it only compacts, and ends with no reply).
- **What the session runs with now (Q119).** `AgentPaneSignals.session` (`ClaudeSessionSettings`): the status
  line's first and newest `model.id` (`changedModelID` is the newest when a `/model` changed it) and the newest
  `permission_mode` a main-chain hook named — the spool line keeps it as `permission_mode`. A sub-agent's or a
  teammate's line never sets it. Each is nil until a line says it; the rotation then starts the fresh session as
  before.

## The spool format is owned here, on both sides

The `commandos-agent` helper (S5) builds each `signals.jsonl` line with
`ClaudeHookProjection.line(stdin:event:agent:generation:at:)` and
`StatusLineProjection.line(stdin:agent:generation:at:)`; the app reads them back with
`SignalSpoolReader(agent:generation:subscription:)`. These APIs are public and stable. The v1 line
format is documented in `Spool/SignalSpool.swift`. Only the app rolls the spool:
`JSONLTailer.finishingRoll(rolledTo:)` reads the old file's last lines, then follows the new file.

## Boundaries to know

- **The `Stop` confirmation's residuals** (all fail closed unless said): a `turn_duration` read before its
  `Stop` line (the spool read lagging the transcript's) confirms nothing, so that `Stop` waits out the 10 s; a
  background agent's tool hook in the wait says nothing of that `Stop` (it carries an agent id); a Stop
  hook slower than 10 s is caught only by its feedback record, after the capture may have taken the first reply
  (fail open for the capture, as before); the wait goes by the `Stop` line's own stamp against the drain's wall
  time (a clock step back holds it longer). A handoff request whose turn a Stop hook kept going is captured at
  its final reply, which may not hold the handoff: the rotation then rolls back ("no handoff").
- **`PromptRecordCheck` over `recentSignals`** (the newest 64) can lose a record in a busy pane and read
  "unconfirmed": fail closed, but a false alarm. I1b should keep a per-write record watch instead.
- **Every tail event** goes through `SignalSpoolReader.signal(for:receivedAt:)` (a Codex rollout's
  through `JSONLTailEvent.missedSignal`): a skipped line, a reset or a lost file holds the pane until
  the next clean turn end.
- **A Codex rollout is read as the file it is** (review-cx4): only its first line, its own
  `session_meta`, names the version; a fork's copy of its parent's history is skipped up to the fork's
  own `thread_settings_applied` (the one whose `thread_id` is the file's), and a line in it that is no
  part of the copy holds the pane; a
  replaced or shorter file starts over from the same time; a pane back on one of the last four
  rollouts it left reads on from where it stopped, unless the App saw the file closed since.
- **A transcript record with no time of its own can't be placed.** An untimed completion record stands
  in for nothing (review-cl1b LOW-a); an untimed `queued_command` comes as
  `.promptAbsorbed(isStamped: false)`, stamped when it was read: the rotation's capture reads it, but
  nothing that goes by time does — `EnterGuard` withholds no Enter for it, and the rotation fold reports
  no A9 activity (review-cl1b final INFO).
- **The Enter hold's residuals** (all fail closed): a fire whose line lands between the owner's Enter and
  that prompt's own `UserPromptSubmit` holds the Enter, so the owner's prompt is unproven (V1j OWED, never
  seen live); a held prompt's proof is lost when a prompt typed into its turn is submitted before its record
  lands (the proof's floor moved, review-cl3b INFO-2); a typed record read before its line (a drain of the
  transcript alone) leaves the line to wait out the 1 s; an owner's slash command with no record in time
  waits it out too. The wait goes by the hook line's own stamp against the drain's wall time: a clock step
  back holds it longer (review-cl3b INFO-4; the pane has no monotonic clock). A record that comes more than
  5 s late, or 1 s late with the reader caught up, still lapses the hold into the prompt's.
- **Claude's auto-continue notices** `quota_auto_resume_disabled` and `_stale` hold the pane as a
  usage limit; `_fired` does not clear a limit.
- **Whose usage limit it is**: a Codex limit stands at a turn's clean end when it was read after that
  turn's start record — arrival order, since a rollout is one file read in order and a limit and the
  next turn's start can share a millisecond (lane-cx5 residual). A Claude limit goes by stamp: its hooks
  and transcript arrive out of order.

- **Generation is a raw `UInt64`** (`AgentSignal.generation`, the machine, the readings, the spool):
  AgentStateCore was not in this package's base. I1a adapts it to AgentStateCore's `Generation` at
  the App boundary. Agent ids are `String` in the spool envelope.
- Readers take the pane's `Subscription` so a limit hit names its account.
- Names avoid clashes in App files that import several packages: `CodexRolloutRecordParser`
  (UsageCore has `CodexRolloutParser`), `InjectionHold` (SessionRotation has `HoldReason`).
- Display rules (the meter text) are F1's, under `Display/`.

## Known limits (accepted by review-s1)

- **The region rule's residual** (cl5b, corc's GO): a lead turn that starts with no hook and no transcript record, at
  the flow's proven bottom, whose text above the input box stays the same for 1 s or more (an animation in colour
  only), reads quiet to the region rule. Hooked turns hold by their lifecycle (V1o I80's 1.33 s gap), a teammate's
  report by `teammateReportDue`; V1o's hook-less turns changed their lead rows every 0.46 s at most. None is known.
  Two owner settings widen it (review-cl5b SHOULD-2): with auto-scroll off (`autoScrollEnabled: false` in Claude's
  config) the view does not follow new output, so a hook-less turn may draw below a proof's bottom until a look shows
  the marker; with reduced motion on, Claude's spinner does not animate, so a turn's rows may stand still. Neither is
  pinned: that would override the owner's choice (held for Chase).

- **A teammate's notice turn that hangs** (cl5a, review-cl5d LOW-6, accepted): the idle notice's record now makes
  the handoff `Stop` it lands behind go on, so a notice turn that never reaches a `Stop` (an API stall) holds a
  pending rotation up to `RotationRun.handoffDeadline` (10 min), then rolls back with `.noHandoff`. Before cl5a the
  handoff's `Stop` lapsed into a turn end and the run rolled back about 10 s after it.

- **A completion Enter that is the last key**, followed within its 2 s window by a cron fire, is held
  until the fire's record, which gives it back (V1j, lane-cl3c); only a fire with no record within 1 s
  still takes it as having sent the draft (R1/R2). A background task's turn never takes an Enter.
- **A non-Enter key while a dialog shows** counts as draft input, so the pane holds until Chase's
  next prompt (fail closed).
- **The "failure older than the last clean turn end" filter uses wall-clock stamps**: after the
  clock steps back, a late failure report can be dropped, so the banner may read "working" instead
  of "usage limit". No safety effect: the pane still holds.
- **I1b stamps each user Enter before writing it to the PTY**, so the Enter is never stamped after
  the `UserPromptSubmit` it caused.
- **Message bodies share one forgery rule** with SessionMessaging:
  `Tests/ContractFixtures/prompt-forgery-vectors.json` at the repo root (owned here; add vectors
  only through this package). `ForgeryVectorTests` asserts every vector.

## Structure

| Folder | Role |
|---|---|
| `Model/` | `AgentSignal`, turn ends and failures, the mapping onto S4's limit types |
| `Tail/` | `JSONLTailer` (new lines only, resets, waits for missing files, the roll), line splitter, reverse scan |
| `Spool/` | The v1 spool line format and `SignalSpoolReader` |
| `Claude/` | Hook projection and events, status line, transcript parser, turn assembler |
| `Codex/` | Rollout records (compaction, failed-turn and limit records provisional); `CodexScreenReader` (CT-122) |
| `Screen/` | `PaneScreen` (what a pane's terminal shows), `ViewFacts`, `CursorVisibilityTracker` |
| `Reading/` | `ContextReading`, `ContextReadingFold`, Codex's formula |
| `State/` | `AgentInputStateMachine`, states and holds, `TerminalModeTracker` |
| `Inject/` | `PromptSanitizer`, `PromptLine`, `PromptInjection`, `EnterGuard`, `ScreenEcho`, `ScreenLook`, `WithholdCode` |
| `Debug/` | `PtyTap` (Debug builds only): the PTY tap's records, writer and reader |
| `Markers/` | Message ids and nonces in prompts; `PromptRecordCheck` (the 5 s breaker check) |
| `Support/` | Version gates, the no-spend self-check, JSON helpers |

## Debug PTY tap (lane-prec; Debug builds only)

A Debug build launched with `--commandos-debug-pty-tap` records, for every agent pane, its PTY traffic and its
paste rule's looks to `<data folder>/debug/pty-tap/<agent>-<generation>.tap`, so one live miss of the screen
rule can be replayed cell by cell. Without the flag nothing is made and nothing is written; a Release build
has none of it (`Scripts/debug-hook-names.txt`, `DebugPtyTapSourceTests`). **A raw tap holds the message text
and everything the session drew, and the owner's own keystrokes in it: it stays in the data folder, is never committed, quoted or shared, and is deleted after a run.**

Launch line: put the bare tap flag last, after `-ApplePersistenceIgnoreState YES`, for example
`open -n -a <copy> --args --commandos-data-folder <run>/data -ApplePersistenceIgnoreState YES --commandos-debug-pty-tap`.
The order matters in the real app. On 2026-11-17, a re-identified Debug copy launched with the bare flag **before**
`-ApplePersistenceIgnoreState YES` had a process and menu but no workspace window; Window ▸ Corc the Cyborg opened
one. The same bare flag **last**, as above, opened the workspace window. Giving the flag an explicit `YES` value
before the AppKit pair also opened it, but the supported launch line keeps the bare flag last. The tap's actual
recording was not exercised in that check. The cause of the ordering behavior is still unknown.

The file is JSON lines, one record per line, in the order the records were made (`n` counts from 0). Every
record has `n`, `t` (its type), `ns` (`CLOCK_MONOTONIC_RAW` nanoseconds when it was made, the clock of
`TerminalFrame.monotonicNanoseconds`) and `wallMs` (Unix milliseconds). Bytes are base64 in `b64`.

| `t` | When | Fields |
|---|---|---|
| `meta` | the pane's view attached (the tap begins) | `pane`, `cols`, `rows` |
| `name` | the pane's agent became known (the file is named for it) | `agent`, `generation` |
| `out` | the read thread handed a frame to the view, before the hop to the main queue | `seq`, `readNs` (when it was read), `b64` |
| `fed` | the view took the frame (main thread, in order with `size`) | `seq` |
| `size` | the view's terminal took a new size | `cols`, `rows` |
| `src` | a writer the code knows is about to write | `source` (`user.<kind>` from the keystroke tap: `key`, `enter`, `sendNow`, `chordPrefix`, `paste`, `focus`, `mouse`, …; `automation`), `b64` |
| `in` | bytes went into the PTY, from any writer (the session's write observer) | `path` (`plain`: keys, focus and mouse reports, the terminal's answers; `bounded`: automation's pastes and Enter, a successor's cursor answer), `b64` |
| `look` | a look of the paste rule | `phase` (`wait`, `afterHold`), `part`, `reading`, `unseen`, `framesFed`, `framesHanded`, `cols`, `rows` |
| `hold` | the screen rule held a write | `code`, `part` |
| `dropped` | more than 32 MB came before the file was named | `seq` = records dropped |

Replay: `Scripts/replay-pty-tap.sh <tap> [look record n]` feeds the `out` frames into a real SwiftTerm view in
`fed` order, with the `size` changes, up to the look's `framesFed` (default: the last `wait` look before the
first `hold`), runs `ScreenEcho` on it, and prints the box rows, each box cell's character and SGR attributes
(dim, inverse, colours), the line Corc pasted (the last one-line `automation` paste before the look) and
the first cell where they part (SwiftTermContract's `PtyTapReplayTests`).

