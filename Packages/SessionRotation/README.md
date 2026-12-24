# SessionRotation

A full agent session hands off to a fresh one (core-three plan §3.8, session S3). The package holds
the trigger policy, the safe point, the handoff texts, the Corc-built handoff, the coordinator
that runs one rotation through live protocols, launch recovery, and the per-agent automation arbiter
(A16). Identity and the lineage journal come from AgentStateCore; the kickoff's handoff is cleaned by
AgentSignalsCore's `PromptSanitizer`, the one cleaner of every automation text.

## Rules for callers

- **Load after the launch record.** I1a appends the agent's first `generationStarted` (reason
  `launch`) before it calls `RotationCoordinator.load()`. A lineage that is still empty reads as
  automation off ("This agent has no history yet.") until then.
- **Run launch recovery first.** `RotationRecovery.recover()` runs before any pane of the agent
  starts (F3 #6), and the descriptor is rebuilt from the agent it returns.
- **Journal calls block.** They write and `F_FULLFSYNC` under a lock. The coordinator is its own
  actor; `RotationRecovery.recover` and `LayoutHandoffArchive.save` are `@concurrent`. Never call the
  journal on the main actor. Open one `FileEventJournal` per agent per process, through
  `AgentDataLayout.openAgentJournal`.
- **`TurnEnd.wentOnAfterItsReply` is no failed try.** The turn watch answers it when the agent wrote its
  handoff at an earlier `Stop` and the same prompt then went on (a teammate's notice or message, a Stop
  hook, its own work): that handoff is stale and is never taken. The run rolls back as
  `backgroundTaskTurn` — back to the safe point, and the second own-turn rollback in a row holds until
  Try Again (review-rot4 MUST-1).
- **`TurnEndSource` honors cancellation.** It waits as long as asked and returns promptly when its
  task is cancelled: the coordinator owns the handoff (10 min) and readiness (5 min) deadlines and
  cancels the wait when one passes or the rotation is interrupted.
- **A refusal that is final is an answer.** A successor's first turn that is over and took in other input
  — a prompt, or a background task's notification (V1i N(b)) — can never confirm the handoff: answer
  `.tookInAnotherPrompt`, and the run rolls back at once (`successorTookInAnotherPrompt`, a failed try)
  instead of at the readiness deadline. A refusal that may still change (the transcript's turn not read
  yet) is no answer: keep waiting.
- **A successor launches with exactly the message tools its kickoff named.** The run asks
  `launchesWithMessageTools` once and the built handoff, the kickoff and `SuccessorLaunchRequest.expectsMessageTools`
  all go by that answer. A `SuccessorLauncher` whose launch would carry other tools — without them, or with them
  though the kickoff says it has none — throws before it starts anything (K1). Answer the question as the launch
  will decide it, from the same facts read the same way (the App: one fresh read of the CLI version off the main
  thread).
- **Never call `AgentAutomationArbiter.limitHit()` from inside a `RotationSessionControl`,
  `SuccessorLauncher` or `TurnEndSource` call.** `limitHit` waits for the rotation to roll back, and
  the rotation is waiting for that call: a deadlock.
- **The injector lets the lease holder through.** `RotationSessionControl.write(_:to:lease:)` carries
  the arbiter lease of the write; the rotation hold (`hold`) refuses every other automation writer,
  never this one.
- **A fresh session that lost Plan mode holds Corc's typed messages.** `setPlanModeWait(_:of:)` has no default: a control that forgot
  to forward it would let a message start a turn in default mode. It starts before the cutover, and it ends with the wait (`setWaitingAfterPlanMode`).
- **A wait says what it waits for (CX8g).** `RotationInputState.idleHold(words)` is a pane not at its prompt with no turn running, and `RotationWait.idleHold(words)` puts those words on the banner. `RotationObservationMaker` picks them: Corc's own text in the box, then the owner's draft or unseen Enter, then a hold that stands, and a short "Rotating in a moment." for one that passes by itself. "Rotating when the agent pauses." stays for a turn really running. On Claude only the owner's input changes words, its verdict's own. Try Again on a Codex stop at the box stands as the owner's click, so it waits and says so. A size on its way says nothing new (`RotationObservation.isSizeSettling`, CX8h): an idle wait keeps its words through the window, because other words can change the banner's height, and that reopens the window.
- **A Codex try that wrote nothing is no start (CX8g).** No byte typed and no fresh session in the journal, and not a failure: `forgettingStart`, as the toggle's stop does, so a false first try never burns the hourly cap. A real failure keeps its count, and Claude's rotation counts as before. A write held while the size still moves (`isLookAcrossResize`) counts toward no held-write bound.
- **A Codex request left in the box says so first (CX8j).** A withheld Enter leaves the handoff request in the box, and only the owner can take it out. The rollback keeps its reason and its failure count, and goes straight to the wait whose words say what to do. An owner's own request stands, so the erase alone starts the next run. A Cancel or the toggle that lands during that rollback wins: nothing comes back. Rotation Off or an opt-out at any later observation drops that kept request, as the toggle does, and a new click is a new word. It has an automatic plan's bound: at 2 failures in a row it drops, and the failure's words show. Claude's rollback is as it was.
- **Plan mode: the newest word wins (CX8j).** `CarriedSession.isPlanModeShown` is the status row's note, and it counts as Plan beside the `turn_context` (`isPlanMode`), so a built handoff with no turn since sends no Continue. Only the row latches: a run keeps what the row said (`hasSeenPlanRow`), because its own banner moves the pane and a look across that reads no row. It holds Continue whatever the request's record says, as the owner may have just switched. A record never latches. The newest one wins, and on a written handoff that is the request's own turn: Plan on the record before the run, Shift-Tab out, and a request's turn in `default` sends Continue. With no newer turn, a built handoff, the record's word stands.
- **A look across a resize doesn't count.** Corc's own banner changes a pane's height right before each look at its input box, and the CLI redraws a moment later. `isLookAcrossResize(_:)` says so, and the
  run reads again, for up to 1.5 s. "Can't read" never reads "empty": a real draft or a look still unread stops the run. The default says no, so a control that forgot stops on what it read.
- **`STATUS: waiting` gets no Continue (Chase's ruling, 2026-11-04).** It goes on Plan's wait path (`OwnerWait`): the Done banner stands until the owner's own key in the fresh session. Unlike Plan's, it holds no
  message. A handoff the agent wrote decides by its own word: a wait does not carry to the next fresh session by itself. A built handoff asks the agent for nothing, so it can't answer a wait: from a session whose wait stands it says `waiting`, and the wait moves with it. If both apply, Plan's wins. The status is the last `STATUS:` line inside the markers or, with none there, outside them, a list bullet allowed. A word Corc can't read gets no Continue either, since nobody can say work should start, and it goes on the same path with its own standing banner, so an idle pane is never a stop no one explains.
- **The toggle comes before a launch.** `isTypingOff(_:)`: a Codex launch with Type into Codex sessions off can only fail in wrong words. The run stops as `typingTurnedOff`: no failure, no start against
  the hourly cap, no generation in the journal. It's checked again just before the cutover: off there, the fresh session ends, and nothing is lost but the handoff turn. Nothing of a stopped run stays: an owner's request is dropped, and an automatic run starts over from a clean episode with its full notice. The next observation, which comes only with the toggle on, ends the stop. The toggle going off with no run under way gets the same rule: the App reads its edge (`TypingOffWatch`) and calls `typingWentOff()`.
- **Report activity per generation.** `activity(_:of:)` takes the pane's own `AgentRef`: only the
  running rotation's predecessor can stop it (A9), and input or a turn in a successor drops its held
  Continue — also while that Continue's write waits for its arbiter lease.
- **A stopper wins a start in flight.** A rotation's start waits for its arbiter lease off the coordinator.
  Cancel, `interrupt`, `interruptWithoutWaiting`, `rollBackForRelaunch` and `withdraw` that land in that wait
  stop the start: it gives the lease back and starts nothing, and `interrupt` returns once it has (review-cl1b,
  rot1 delta; review-flag1). The App's `RotationAgent` pipeline already sends Cancel, interrupt and withdraw only after
  the observation before them returns; this guards direct callers — a Relaunch's rollback — and any caller
  outside that pipeline. The arbiter's limit hit never calls `interrupt`: it reaches a start only through
  the closure the start gave `acquire`, which fires the same interruption.
- **A session's teammates, sub-agents, other background tasks and scheduled tasks hold every rotation
  (review-install S1; Q114, provisional).** `RotationObservation.dependents` carries them (the App reads
  `AgentInputStateMachine.dependents`). While there are any, every automatic trigger waits at `pending` with
  `RotationWait.subAgentsRunning` — the forced threshold, a limit move and a full context's built handoff too —
  and the owner's own Rotate Now, Rotate To and Start Fresh Session wait there once. Rotate Anyway on that banner
  passes the counts it named (`RotationEpisode.overriddenDependents`); more of any kind holds again. Not Now
  drops the owner's request. Cancel and Not Now take BOTH Rotate Anyway passes back — this one and the
  background-process one — so a rotation that is forced later asks on its banner again. Below the forced mark,
  Not Now shows as the "Rotation held" badge (`heldByOwner` is asked before this hold). The run looks again through `RotationSessionControl.dependents(of:)`, on a fresh
  drain: right after an agent-written handoff is captured (before a launch is spent) and right before the
  cutover. More than was passed rolls back with `dependentsStarted`: back to `pending` with the new count, not
  shown, no failure. A conformer that answers "none" there lets a rotation end them unasked.
- **No rollback the run retries by itself repeats without bound (lane-proc R1; headed QA 2026-10-11).** A run
  that goes back to the safe point starts again by itself once nothing holds it, and each try costs a handoff
  turn and a fresh session. `RotationGuards.goalRollbacks` is the one count per episode for every such rollback:
  the own-turn ones (`turnStartedOnItsOwn`, `backgroundTaskTurn`, `turnStillRunning`) and work that started
  during the handoff (`backgroundProcessesStarted`, `dependentsStarted`). At the second, every rotation waits
  at `pending` until Try Again (`RotationGuards.retryHold`), in the latest rollback's words: `goalKeepsWorking`, `backgroundTasksKeepWorking`, `processesKeepStarting` or
  `dependentsKeepStarting`. Not Now drops the owner's request there. Before, a process that started in every
  handoff turn and ended again — Claude's own `caffeinate`, 30 s after each turn — sent the owner's rotation
  round with no end. The hold applies to EVERY plan, also in a session that can't run a turn (full, or at its
  limit): b6's ruling of 2026-10-11 took out review-cx3 L1's gate. Such a session does start turns, which fail
  at once (a teammate's idle notice, a finished background task, a cron fire), and a process needs no turn to
  start; gated, a full session started a fresh session for every such rollback (review-proc MUST-1, P3). The
  owner's request is kept and held. Start Fresh Session is the owner's own try, as Try Again is: it starts the
  count over, so no hold swallows it — that is how L1's intent is kept. A held write keeps its own limit
  (`heldWriteLimit`): nothing was typed.
- **A Claude turn open at a look is never retired, for every plan (review-install MUST-1, review-rot4).** A
  Corc-built handoff asks the agent for nothing, so no turn end of its own comes before the cutover. And
  after a written handoff is captured, a turn can start with no `UserPromptSubmit` for A9 to hear (a teammate's
  idle notice, V1n). So `turnSettle(of:)` answers `turnRunning` for any open Claude turn
  (`AgentInputStateMachine.turnSettle(now:)`), at both looks: right after the capture and right before the
  cutover — and, for a built handoff, right after it is built, before anything is saved or launched, so a turn
  that is already open costs no fresh session. The run rolls back with `turnStillRunning`: back to the safe
  point ("Rotating when the agent pauses."), not shown, no failure; the fresh session ends and the predecessor
  is never retired. It counts with the own-turn rollbacks: the second in a row holds every rotation until Try
  Again (`backgroundTasksKeepWorking`), since each try may cost a handoff turn and a launch. Chase's own prompt still stops the run through A9 first, as "You typed". A turn that is over — the
  handoff turn's own, or one the main turn's "Prompt is too long" ended — is settled. A Codex turn at a look
  keeps `turnStartedOnItsOwn`.
- **A handoff that went stale rolls the run back (review-rot4, addendum H extended).** Each look carries when
  the handoff was taken (`HandoffMark`: the reply holding the handoff nonce, or the time a built one was begun).
  `activitySinceHandoff` — anything a Claude predecessor's own main chain did after that, a turn that came and
  went included — rolls back with A9's own-turn reason, `backgroundTaskTurn`: not a failure, back to the safe
  point, and the second such rollback in a row holds every rotation until Try Again
  (`backgroundTasksKeepWorking`), since each try costs a handoff turn. A built handoff in a full session is
  paused the same way (each try there costs a fresh session). The answered `Stop` still waiting for its confirmation answers `settling`: the
  look waits it out, so a capture taken from the `Stop` line before it is applied still works.
- **A Claude turn that looks typed waits for its record (review-cl3b SHOULD-2).** A cron or `/loop` fire, or
  an auto-continuation, looks typed at its `UserPromptSubmit`; the transcript record that says Claude started
  it lands about 0.1 s later (V1j delta 1). So a Claude `.turnStarted` with no key in the run stops it at
  once, but its words and guards wait up to `ownTurnRecordWait` (1 s, AgentSignalsCore's `originWaitSeconds`)
  for that record's `.backgroundTaskTurnStarted`: then it is Claude's own turn (`backgroundTaskTurn`, back to
  the safe point, counted toward the own-turn hold). A key (`.userInput`) that comes before the record, or
  no record within the wait, keeps "You typed"; the first answer wins, so a key after the record changes
  nothing. Send the record's activity as soon as it is read. `interrupt`, `waitForRun` and a Relaunch's
  rollback can wait that long more, so never await one of them ahead of the record in the queue that carries
  it: the record then comes after the wait, and the stop reads "You typed". F5's stop of its own move from the
  App's one ordered pipeline is `interruptWithoutWaiting(_:ifRunning:)`: the same reason check as
  `interrupt(_:ifRunning:)`, and it returns once the run is told to stop (review-rot2 LOW-1). A Codex
  `.turnStarted` comes from its own prompt record: typed, at once.
- **Stamp activity read from a CLI's own file.** A transcript record can be read well after it was
  written, past its turn's end and the quiet window. Send its activity as `.recorded(activity, at:)`
  with the record's own time, on the coordinator's clock (wall time): the running rotation ignores one
  older than its start (review-cl1b LOW-2). Hook lines and keys go unstamped: they are news.
- **Automatic usage moves come as `usagePressure`.** `rotate(to:model:reason:handoff:)` is Chase's own
  move (Rotate To…, Hand Off); an automatic one goes through the observation so every loop-guard hold
  applies (I16). A Rotate To that arrives while a run is stopping (its interruption fired, the rollback not
  done) is kept and starts at the next observation; one that arrives during a run that is not stopping drops.
- **`end(process:)` checks the start time (I1c).** It signals a pid only after it read that pid's start
  time and found the saved one, and it returns true when no such process runs (gone, or the pid reused
  by another process). Recovery relies on that: it ends a survivor by its saved identity only.
- **`discard(_:)` closes only a staged pane (I1c).** It closes a hidden successor pane the launcher
  staged and has not adopted, and leaves any other id alone — a stray launch's pane id is as untrusted
  as its process, and may be the predecessor's. The rotation never records or signals a process
  identity another generation already holds.
- **`adopt(_:replacing:)` answers an `AdoptOutcome` (I1c, review-i1c B4).** `.refused(reason)` after a
  won cutover: the predecessor is never ended and keeps its input lock and hold, and automation turns
  off for the agent until a restart lets launch recovery finish the handoff. `.adopted(warning:)`: the
  predecessor retires as usual, and `RotationStatus.adoptWarning` carries the warning for the pane.
- **The argv kickoff (I1c).** The launcher strips NUL bytes from the kickoff before it goes into argv.
  The CLI reads the kickoff as its owner's own prompt, so no text another agent wrote ever reaches it
  (corc4's ruling): other agents' unconfirmed messages are named by wire id and sender only (and "and N
  more"), with one line pointing to `read_messages`; `UnconfirmedMessage.firstLine` is never written.
  The Corc-built handoff follows the same rule, and a transcript prompt that was another agent's
  delivered message keeps only a pointer to `read_messages`.
- **The kickoff's frame (review-f3 M5).** The handoff is cleaned (`PromptSanitizer.sanitizeBody`: no
  ESC, C0, C1, DEL or format characters; a line that looks like Corc's gets a visible prefix) and
  framed by lines that carry the readiness nonce, made after the capture, so it can't close its own
  frame. A handoff the sanitizer refuses goes by its saved file.
- **A launch error's words.** A successor that does not start rolls back with the error's
  `LocalizedError.errorDescription`, else its `String(describing:)`.
- **A full context always asks (Chase's Q115, 2026-10-12).** The policy holds a `contextFull` plan with
  `.askFirst` on every setting — Automatic waits as Ask first does — so only the owner's Start Fresh Session
  (or his own Rotate Now) starts one; he may run `/compact` instead. A handoff request whose own turn finds the
  context full rolls back with `.contextFull`; no run switches to a built handoff by itself any more.
- **Report what the session runs with (Q119).** `RotationObservation.carried` is the model the session runs now
  when a `/model` changed it, and its permission mode now. With no owner's target the successor runs on the
  carried model (else the launch model), and `SuccessorLaunchRequest.permissionMode` passes the mode. The
  launcher checks the mode against what its CLI takes; nil starts as before. `SuccessorLaunchRequest.keepsName`
  (no owner's target) tells the launcher to keep the predecessor's name and number: the carried model is the CLI's
  full id, which the name never shows (K2).
- **The session's own work after its handoff (Q121).** `wentOnAfterItsReply` and `activitySinceHandoff` roll back
  as `keptWorkingAfterHandoff`: an own turn (no failure, counted toward the hold) in its own words, shown at the
  safe point; the hold after two says so too (`RotationWait.keptWorkingAfterHandoff`).

- **The 90 % mark stops a background process (Chase, 2026-11-05: "Stop it at the 90 % mark").** `RotationTriggerPolicy.isAtTheMark` is the mark running on its own: any automatic plan with the live reading at or past Rotate anyway at,
  a usage move's included, but a full context, which always asks (Q115). A move near its limit is forced past the mark, so Not Now holds it only until there. Such a run passes what the safe point and the hold for processes that keep starting would stop at, as Rotate Anyway passes them, and retire stops them by the same path. That list is fixed when the run begins, before it types its handoff request (headed-89 U6: a run that stopped what its looks found later stopped the owner's own Stop hook). What its looks find that started later is never stopped: the run waits for it, up to `lateWaitLimit` (60 s) in all, and goes on once it has ended, or rolls back to its banner, and the next run at the mark finds it from its start. What a process of the list starts is that process's work and passes with it (a build's compiler). Git
  (`ProtectedOperation.isStoppedAtTheMark`) still holds: the run's list passes an entry only while its whole identity, name and pid, still matches, so a pid it passed that became `git` holds,
  and a run that passed a process takes one more look, for git only, right before the switch (`settleGit`): git gets up to 10 s to end, then the run rolls back to its banner (review-holds
  finding 5). A run that waited there looks at its dependents and its turn again, and each look after that wait reads the settings, as the other looks do: once the mark no longer applies, a
  passed process that still runs holds again (review-holds round 2). A run that didn't wait looks as before. Past the switch nothing rolls back, so git that starts during adopt still ends with the session. The fresh session hears of them in its kickoff, the one thing it reads whatever its handoff's STATUS says. Only a run that named a process when it began looks before the kickoff, so a plain
  rotation's looks don't change, and the kickoff names only what that look still finds. A look there that can't read names what the run has, and rolls nothing back after a spent handoff turn (review-holds
  finding 2). The kickoff and the owner's line (`RotationStatus.stoppedNote`) never name a process that started late: the line names what the list held that the last look still found. The kickoff's words keep the fresh session's check inside this project: they name the folder it starts in (`SuccessorLauncher.launchFolder`, asked only for a kickoff that names a process, and only when `RotationTemplates.safeFolder` takes it) and say to leave every other process alone (headed-89 U8: told only to check, a fresh session searched the whole Mac's process list). Corc types nothing for a late one, on any STATUS, and Continue stays its plain line. A process born after the last look ends with the old session's tree at retire, as it always did. Below the mark nothing changes.
  A click is never worse than no click (Chase, 2026-11-05): an owner's request on the session's own account that waits only on a banner-named process does the same once the mark would run on its
  own with that reading (`RotationTriggerPolicy.stopsAtTheMark`), notice and automatic holds included. So does a request paused after two rollbacks for processes that keep starting: the
  mark passes that pause on its own, git's excepted (review-holds round 2, probe P11), until 3 rollbacks in a row: then the click pauses with Try Again (`RotationGuards.markRollbacksBeforeHold`, round 4, R4c), since an owner's run is under no hourly cap. It stays the owner's run. A move to another account or vendor waits as before.
  The Done status keeps either note, the mark's line or "Corc went on…" (`RotationStatus.isNoteKept`), until the owner's Dismiss (`RotationCoordinator.dismissDone`) or the next run: its banner has no
  time limit. A rotation due again ends it too (K3). A restart forgets it, as it does the rest of the status.
- **What the CLI starts for itself is never the session's work (headed-89 U6, lane-mark6 item 1, lane-mark8 item 2).** The owner's Claude Stop hook starts at every turn end, the
  handoff turn's too (`node` → a nested `claude` → an MCP server), as a direct child of the CLI. Claude 2.1.318 starts it as the leader of a session of its own, just as it starts the
  Bash tool's shell, so the process group tells them apart no more: only the time does. Each pane's signals keep its agent's turns and tool calls and Corc's own hook stamps
  (AgentSignalsCore's `AgentTurnWindows`; a Claude line's time is its helper's birth, lane-mark8 item 1). A direct child, with all it starts, is the first of: git (always holds);
  Corc's helper, a startup child or the sleep inhibitor (left out; a startup child is born within 15 s of the CLI, in no tool call of its agents, a call reaching past its end
  record by that record's reach, and at no agent's end, lane-mark13 item 8a, so a fresh session's Continue-turn job is work and its kickoff Stop hook is a hook, lane-mark10
  item 2, while its MCP launcher born just before the kickoff prompt is part of its start); a launch-time member in any group (lives as long as the CLI); born inside a tool call of this CLI, the lead's, a
  sub-agent's or a teammate's, with no hook stamp within reach but that agent's own end (the agent's work: its Notification or queued prompt inside its own call is a hook,
  lane-mark9 item 3; a call's two lines pair by Claude's `tool_use_id`, by count for lines with none, which the self-check notes and never holds a write for,
  lane-mark10 item 5; a call with no end record, a
  denied or failed one, runs to its turn's end, lane-mark9 item 1); within 0.25 s of one of Corc's own hook stamps on Claude when its line carries its helper's birth, 1 s when it
  carries none (lane-mark10 item 1), or from 0.5 s before a `task_complete` to 2 s after it on Codex (lane-mark9 item 5) (a hook, the
  CLI's own: `CLIOwnKind.hook`); inside a turn, to its very end (the agent's work: lane-mark9 item 1's backstop; OrchestrationCore's `ProtectedOperationScan.turnEndLag(for:)`, 2 s on
  Claude and 1 s on Codex, now bounds only the Stop phase); between turns, after a turn's end and its stamp's reach (the CLI's own, no hook: `CLIOwnKind.betweenTurns`); where Corc
  has no record (the agent's work, as on main). `backgroundProcesses(of:)` never lists one of the CLI's own, so no banner names it, no safe point or look holds on it, and no run at the mark passes it
  to be stopped. An MCP or plugin server from launch (`LaunchTimeProcesses`) is that one
  process only: what it starts later holds. A startup child stays whole: what it starts is not seen (a gap listed for later). The run waits for every one of the CLI's own that still runs,
  whenever it was born (`settleHelpers`, through `RotationSessionControl.helpersInFlight(of:)`, a look every `helperLookPoll`), one from between turns as a hook is (lane-mark9 item 2,
  review-mark3 F3: it was a minute, then retire ended it). The wait runs after the handoff turn, before the fresh session starts
  (`settleBeforeLaunch`, with the pane unlocked, so the owner's key stops the run as always), and again right before the switch, for one born since. Each process gets its own
  `helperWaitLimit` (5 minutes) from the first look of the run that found it, by pid and start time, and all of a run's waits for them stop at `cliOwnRunWaitLimit` (15 minutes)
  from the first look that found one (lane-mark9 item 4: the Stop phase shares these). Corc ends no hook, and nothing it started between turns, by its own choice: one that still runs then sends the run back (`cliHelpersStillRunning`, not a
  failure, counted with the rollbacks the run retries) to a safe-point banner that names it as the CLI's (`RotationWait.cliHelpersRunning`: "Your CLI is still running node. Corc
  rotates once it ends. Rotate Anyway goes on now and ends it with this session."; a `git` in their trees waits and is named with them, lane-mark14 L1, and a banner for
  git alone has no Rotate Anyway). That banner holds while the tick's scan (`RotationObservation.cliHelpers`) still lists it (`RotationEpisode.heldHelpers`), then the
  rotation goes by itself; Rotate Anyway passes it, and retire may end it then. The second such rollback in a row holds until Try Again (`cliHelpersKeepRunning`). A wait that waited
  takes the looks before it again. A helper look that can't read goes on only while no look in that wait has found one (review-holds round 4, R4a); once one did, the run keeps waiting
  on what the last look that read found, and goes back named with it at the wait's end (lane-mark6 item 2). A conformer that answers "none" lets retire end a hook mid-run; one that
  answers with long-lived helpers (MCP servers, the sleep inhibitor) costs every run its whole wait. A run that finds none takes those two looks and changes nothing else. Git is the one
  exception (lane-mark3 item 8): Corc never stops git, so a `git` in the CLI's own trees (OrchestrationCore's `ProtectedOperationScan.ownGit`, also in the conformer's
  `helpersInFlight` answer) that still runs when the run's one minute runs out sends the run back to its banner, which names it, and nothing ends. The mark's last look for git sees
  those too (lane-mark6 item 4). The App's tick lists them, so the safe point waits while one runs, as it always did for git.
- lane-mark10 (headed-mark2 live findings). Rotate Anyway passes by identity (`RotationEpisode.passes`: kind, pid and start time, never git; item 7). A busy pane never hides a
  hold's banner: heldHelpers' `cliHelpersRunning` and the background processes keep their words and Rotate Anyway while the pane prints or the agent works (item 3). A busy pane
  in the Stop phase (`RotationObservation.stopPhase`) shows the run's own "…Corc asks for a handoff after." words (item 8). A pending Continue is timed by a look on each tick that
  lists one of the CLI's own, also while the fresh session prints (item 4). The stopped note says the reading as the run began. What left the CLI's tree from one of its own
  trees (an orphan whose origin, the CLI's direct child it came under, places as a hook or between turns, or has no origin on record) the App's retire spares (item 6); its
  hold was replaced by lane-mark12 item 2.
- lane-mark11 (review-mark3 round 4). The startup grace ends at the session's first turn (item 1: AgentSignalsCore's `AgentTurnWindows.firstActivity`, OrchestrationCore's
  `LaunchTimeProcesses.closedAt(of:)`); the cost is a stall: an MCP server born after the kickoff's prompt is the agent's work, held below the mark. An orphan keeps the class of
  the tree it came from (item 2, `ProtectedOperationScan.orphanClass`): one of the agent's work is in `backgroundProcesses(of:)` and the tick's protected operations
  (`workOrphans`: held below the mark, named, stopped only from a begin list). Its Stop-phase orphans and their "runs on its own" words were removed by lane-mark12 item 2. What
  the CLI started between turns holds the safe point before any request
  (item 3, `RotationEpisode.betweenTurnsHolding`), in the hook's words with Rotate Anyway; the mark never passes it. The kickoff names one stopped process in the singular (item 5).
- lane-mark12 (review-mark3 round 5, headed-mark3). An orphan of the CLI's own trees, or with no origin on record, is never waited for, held or named: no conformer answer and
  no tick list holds it, and the App's retire spares it always (item 2, OrchestrationCore's `ProtectedOperationScan.sparedOrphans`). It outlives the rotation either way, as
  Claude itself never waits for one. Its class is the one its origin had: by the name the tracker read (item 13, an `sh` hook shell's orphan is the CLI's own), and by the verdict
  kept while the orphan names it (item 3, `ChildVerdicts.noting(_:...orphanOrigins:)`). Retire's look is bounded by the read deadline and taken only with an orphan on record;
  one that fails spares every orphan (item 1, OrchestrationCore's `RetireSparing`; the fake CLI harness retires through it and `AgentPaneProcesses`, item 7). The busy-pane rule is
  for the busy reason only (item 6, `SafePointRule`). What the CLI started between turns holds the request only once two observations 2 s apart listed it (item 12,
  `PolicyInput.betweenTurnsSeenTwice`). At most one Continue look runs per fresh session, and a tick waits for it only `continueLookInlineWait` (item 5). After a Stop-phase wait
  that ended, a request the quiet rule held is written again until the pane is quiet, within 5 s, and a hold there counts toward no retry hold or hourly cap (item 8). Rotate Anyway
  on a hook's hold ends each named hook that holds the old CLI in its Stop phase, by identity, never with git running (item 9, `hooksToEnd`), and a run that went back for a
  hook after its handoff turn keeps that handoff for the next run while the session does nothing (`keptHandoff`).
- lane-mark13 (review-mark4, headed-mark4). Corc never stops git, also under a hook the owner told it to end. Rotate Anyway's end of a Stop-phase hook goes through
  `RotationSessionControl.endHook(_:)`, never `end(process:)`: the conformer reads the hook's tree right before each signal it sends, sends none with a `git` in it, and stops
  every further signal when one starts in the grace (CommandOSShell's `TrackedProcessTree.GitSparing.wholeTree`). It answers whether the hook ended; one left running stays
  told (`hooksToEnd`), and the next look tries again (item 1). The default `endHook` ends nothing: a control that forgot stalls, never kills. The App's retire leaves each
  direct child of the CLI with a `git` in its tree running (`.eachChild`).
  A Continue look that answers after its tick went on, clear, while the fresh session's newest reading is at its prompt, sends Continue through `writeContinue`'s own guards;
  a look in flight `processReadDeadline` (5 s) or more gives way to the next tick's (item 3).
  The pane banner's Rotate Anyway carries what that banner named (`RotateAnywayClick`, set by OrchestrationCore's `RotationBanners`), and `rotateAnyway(_:)` passes or ends
  only those, doing nothing when the wait changed under the click (item 4). `command(.rotateAnyway)` acts on whatever waits now; the App never sends it.
  The click ends Claude's Stop-phase hooks only: a passed Codex `notify` ends at retire, as before (item 5). A told hook stays told through a look that doesn't list it,
  until its end reports it ended; the list goes when the run rotates, goes back for another reason than the CLI's own hook, or is cancelled (item 6). Retire reads its
  orphans again after its look (item 7, OrchestrationCore's `RetireSparing`). The startup test no longer ends at the first turn activity (item 8a reverts lane-mark11 item 1's
  boundary and lane-mark12 item 11's reach): a direct child born in the CLI's first 15 s is a startup child unless it was born in a tool call (reaching past its end record
  by that record's reach, headed-mark4 Q3) or at an agent's end. headed-mark4 measured a fresh session's MCP launcher 0.152-0.182 s before its kickoff prompt's helper: as
  that prompt's hook it held every rotated session.

## Product questions recorded for Chase

- Answered 2026-10-12 and built: Q112 (Ask first is the default), Q115 (a full context always asks), Q117 (the
  owner's own `/compact` marks nothing: `GenerationWork.compacted` counts only the CLI's own compaction), Q118
  (OrchestrationCore's notices), Q119 (the model and mode carry over), Q121 (`keptWorkingAfterHandoff`). Their
  new words are provisional.

- Turns the agent starts on its own (a Codex goal, a Claude background task, a Claude cron or `/loop` fire
  or auto-continuation) hold rotation after 2 rollbacks in one rotation episode. Cancel, a won rotation, Try Again and an episode that closed on a
  live reading (no rotation due) start the count over; a missing or stale reading does not, and neither
  does Not Now (it holds the episode; Q84). corc1's brief, 10-09.
- A Claude cron or `/loop` fire, or an auto-continuation, during a rotation is Claude's own turn, not the
  owner's typing (Q93, provisional default): the run goes back to the safe point ("Rotating when the agent
  pauses."; the journal's reason is "Claude started a turn on its own"), it counts with finished background
  tasks toward the hold, and the hold says "Claude keeps starting turns on its own (scheduled or background
  tasks), so rotation is paused. Click Try Again when they finish." lane-rot2, 10-09.
- Cancel or Not Now at or above the forced threshold (or with a full context) holds only until the
  next pause: the forced rotation then starts again. Kept as built (corc3, 2026-10-07).
- A held Continue has no time limit (Chase, 2026-11-05: "Send it whenever ready"). It goes once, when the
  successor's pane is ready. Any input or turn in that pane, a later rotation or an owner's Cancel ends it. A
  restart forgets it: it is not saved.
