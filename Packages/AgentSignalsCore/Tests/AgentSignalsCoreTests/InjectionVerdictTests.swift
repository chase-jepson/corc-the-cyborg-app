import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// S1 #7 — `AgentInputStateMachine` + `injectionVerdict`: every rule of §3.4, one test per rule
/// (I9, I18, Review Focus 1–2). Each guard was revert-checked: the rule broken, the test RED.
final class InjectionVerdictTests: XCTestCase {
  private let now = Clock.at(10)

  private func verdict(
    _ machine: AgentInputStateMachine, _ kind: WriteKind = .message, context: VerdictContext = openContext()
  ) -> InjectionVerdict {
    machine.injectionVerdict(for: kind, now: now, context: context)
  }

  // MARK: Baseline

  func testCleanTurnEndWithEverythingQuietAllows() {
    let result = verdict(.claudeAtPrompt())
    XCTAssertTrue(result.isAllowed, result.reason)
    XCTAssertEqual(AgentInputStateMachine.claudeAtPrompt().state, .atPrompt(since: Clock.at(5)))
  }

  /// ⟲ (corc4's M6 ruling) A fresh session start alone is not enough: Claude may send
  /// `SessionStart(startup)` while its trust dialog shows, where Enter is "No, exit". The pane sits at
  /// its prompt, but no automatic write goes in until the generation's first prompt or turn end.
  func testAFreshSessionStartAloneHoldsUntilTheFirstTurn() {
    for source in [SessionStartSource.startup, .resume] {
      let machine = AgentInputStateMachine(subscription: testAccount, generation: 1).applying(signal(.sessionStarted(source), at: 1))
      XCTAssertEqual(machine.state, .atPrompt(since: Clock.at(1)))
      for kind in WriteKind.withNoLimitStanding {
        XCTAssertEqual(verdict(machine, kind).holds, [.firstTurnPending], "\(source) \(kind)")
      }
    }
  }

  /// The first prompt and its clean turn end lift it; a fresh start after them changes nothing.
  func testTheFirstTurnLiftsTheFirstTurnHold() {
    let machine = AgentInputStateMachine(subscription: testAccount, generation: 1).applying([
      signal(.sessionStarted(.startup), at: 0), signal(promptIn, at: 1), signal(cleanStop, at: 5),
    ])
    XCTAssertTrue(verdict(machine).isAllowed, verdict(machine).reason)
  }

  // MARK: Rule 2 — a positive turn end, never quiet output alone

  /// ⟲ I9: no session start, no turn end, a quiet pane with paste mode on → hold.
  func testQuietOutputWithNoTurnEndHolds() {
    let machine = AgentInputStateMachine(subscription: testAccount, generation: 1)
    let result = verdict(machine, context: openContext(terminal: .readyForPaste(lastOutput: 0)))
    XCTAssertEqual(result.holds, [.firstTurnPending])
    XCTAssertEqual(machine.state, .starting)
  }

  /// ⟲ Rule 2: `SessionStart(resume)` is fresh only at launch, before any turn.
  func testResumeAfterATurnIsNotAFreshStart() {
    let machine = AgentInputStateMachine.claudeAtPrompt().applying(signal(.sessionStarted(.resume), at: 6))
    XCTAssertEqual(verdict(machine).holds, [.sessionRestarted])
  }

  /// ⟲ Rule 2: `SessionStart(clear)` comes from user input: not a fresh start.
  func testClearIsNotAFreshStart() {
    let machine = AgentInputStateMachine(subscription: testAccount, generation: 1).applying(signal(.sessionStarted(.clear), at: 1))
    XCTAssertEqual(verdict(machine).holds, [.sessionRestarted])
  }

  /// ⟲ I25: a Codex pane gets no write before its first `task_complete` — a session start (which Codex
  /// never sends) does not count — and says so. Its first prompt on record is a turn running (C0b-2):
  /// still no write.
  func testCodexBeforeItsFirstTurnHolds() {
    let codex = AgentInputStateMachine(subscription: .codexPersonal, generation: 1).applying(
      signal(.sessionStarted(.startup), at: 0))
    XCTAssertEqual(verdict(codex).holds, [.firstTurnPending])
    XCTAssertEqual(verdict(codex).reason, "Waiting for this session's first turn.")
    XCTAssertEqual(verdict(codex.applying(signal(.promptRecorded(markers: []), at: 1))).holds, [.agentWorking])
  }

  /// ⟲ `SessionStart` with source `compact` fires in the middle of a compaction: not a fresh start.
  func testCompactionSessionStartIsNotAFreshStart() {
    let machine = AgentInputStateMachine.claudeAtPrompt().applying([
      signal(.compactionStarted, at: 6), signal(.sessionStarted(.compact), at: 7),
    ])
    XCTAssertEqual(verdict(machine).holds, [.compacting])
  }

  /// ⟲ After `PostCompact` the pane holds until a turn end: a turn may go on after an auto-compaction.
  func testFinishedCompactionHoldsUntilTheNextTurnEnd() {
    let compacted = AgentInputStateMachine.claudeAtPrompt().applying([
      signal(.compactionStarted, at: 6), signal(.compactionFinished(postTokens: nil), at: 7),
    ])
    XCTAssertEqual(verdict(compacted).holds, [.compactionUnconfirmed])
    XCTAssertTrue(verdict(compacted.applying(signal(cleanStop, at: 8))).isAllowed)
  }

  // MARK: Rule 3 — nothing since the turn end starts work or shows a prompt

  /// ⟲ A prompt submitted after the turn end (a background turn, a queued prompt) holds.
  func testPromptSubmittedAfterTurnEndHolds() {
    let machine = AgentInputStateMachine.claudeAtPrompt().applying(signal(promptIn, at: 6))
    XCTAssertEqual(verdict(machine).holds, [.agentWorking])
  }

  /// ⟲ A tool start after the turn end (a Stop hook that kept the turn going) holds.
  func testToolStartAfterTurnEndHolds() {
    let machine = AgentInputStateMachine.claudeAtPrompt().applying(signal(.toolStarted(name: "Bash"), at: 6))
    XCTAssertEqual(verdict(machine).holds, [.agentWorking])
  }

  /// ⟲ R1: `PermissionRequest` fires the moment a permission prompt shows (C0) — an injected Enter
  /// would approve it.
  func testPermissionRequestHolds() {
    let machine = AgentInputStateMachine.claudeAtPrompt().applying(signal(.permissionRequested(tool: "Bash"), at: 6))
    XCTAssertEqual(verdict(machine).holds, [.permissionPrompt])
    XCTAssertEqual(machine.state, .awaitingPermission)
  }

  /// ⟲ `Notification` `permission_prompt` (6 s after the prompt shows) holds too.
  func testPermissionPromptNoticeHolds() {
    let machine = AgentInputStateMachine.claudeAtPrompt().applying(signal(.notice(.permissionPrompt), at: 6))
    XCTAssertEqual(verdict(machine).holds, [.permissionPrompt])
  }

  /// ⟲ An MCP elicitation dialog holds.
  func testElicitationDialogNoticeHolds() {
    let machine = AgentInputStateMachine.claudeAtPrompt().applying(signal(.notice(.elicitationDialog), at: 6))
    XCTAssertEqual(verdict(machine).holds, [.elicitationDialog])
  }

  /// ⟲ Codex `task_started` after a `task_complete` holds.
  func testCodexTurnStartedHolds() {
    let codex = AgentInputStateMachine(subscription: .codexPersonal, generation: 1).applying([
      signal(.turnEnded(TurnEnd()), at: 3), signal(.turnStarted(), at: 6),
    ])
    XCTAssertEqual(verdict(codex).holds, [.agentWorking])
  }

  /// ⟲ A4: `idle_prompt` fires about 60 s after every turn; read as a dialog it would block every idle
  /// pane forever. It changes nothing.
  func testIdlePromptNoticeDoesNotHold() {
    let machine = AgentInputStateMachine.claudeAtPrompt().applying(signal(.notice(.idlePrompt), at: 6))
    XCTAssertTrue(verdict(machine).isAllowed, verdict(machine).reason)
  }

  /// ⟲ A notice CommandOS does not know holds (fail closed) until the next clean turn end.
  func testUnknownNoticeHoldsUntilTheNextCleanTurnEnd() {
    let machine = AgentInputStateMachine.claudeAtPrompt().applying(signal(.notice(.other("survey_dialog")), at: 6))
    XCTAssertEqual(verdict(machine).holds.count, 1)
    guard case .unrecognizedSignal? = verdict(machine).holds.first else { return XCTFail("\(verdict(machine).holds)") }
    XCTAssertTrue(verdict(machine.applying(signal(cleanStop, at: 8))).isAllowed)
  }

  /// ⟲ An unreadable spool line may have been a permission prompt: hold.
  func testUnreadableSignalHolds() {
    let machine = AgentInputStateMachine.claudeAtPrompt().applying(signal(.unrecognized("A signal line is not JSON."), at: 6))
    guard case .unrecognizedSignal? = verdict(machine).holds.first else { return XCTFail("\(verdict(machine).holds)") }
  }

  // MARK: Rule 4 — quiet output and bracketed paste mode

  /// ⟲ Output in the last second holds the paste.
  func testRecentOutputHolds() {
    let printing = TerminalModeTracker.readyForPaste().feeding(Data("thinking…".utf8), at: Clock.at(9.5))
    XCTAssertEqual(verdict(.claudeAtPrompt(), context: openContext(terminal: printing)).holds, [.recentOutput])
  }

  /// ⟲ Paste mode off (or never seen) holds.
  func testBracketedPasteOffHolds() {
    let off = TerminalModeTracker.readyForPaste().feeding(Data("\u{1B}[?2004l".utf8), at: Clock.at(4))
    XCTAssertEqual(verdict(.claudeAtPrompt(), context: openContext(terminal: off)).holds, [.pasteModeOff])
  }

  /// The CR check expects the paste's own echo, so it skips the quiet rule — never the paste-mode rule.
  func testBeforeEnterSkipsTheQuietRuleOnly() {
    let echoing = TerminalModeTracker.readyForPaste().feeding(Data("[Pasted text #1]".utf8), at: Clock.at(9.9))
    let machine = AgentInputStateMachine.claudeAtPrompt()
    XCTAssertTrue(
      machine.injectionVerdict(for: .message, checkpoint: .beforeEnter, now: now, context: openContext(terminal: echoing))
        .isAllowed)
    let off = echoing.feeding(Data("\u{1B}[?2004l".utf8), at: Clock.at(9.9))
    XCTAssertEqual(
      machine.injectionVerdict(for: .message, checkpoint: .beforeEnter, now: now, context: openContext(terminal: off))
        .holds, [.pasteModeOff])
  }

  // MARK: Rule 5 — no user input since the last prompt went in (Review Focus 1)

  /// ⟲ A key after the turn end holds: Chase is typing.
  func testUserKeyAfterTurnEndHolds() {
    let machine = AgentInputStateMachine.claudeAtPrompt().recordingUserInput(at: Clock.at(7), isSubmitKey: false)
    XCTAssertEqual(verdict(machine).holds, [.userTyping])
    XCTAssertEqual(machine.state, .userDrafting(since: Clock.at(7)))
  }

  /// ⟲ A key typed during the turn and never sent is still a draft in the prompt after `Stop`. A paste
  /// would append to it, so it holds until Chase sends it.
  func testDraftTypedDuringTheTurnHolds() {
    let machine = AgentInputStateMachine.claudeAtPrompt().recordingUserInput(at: Clock.at(3), isSubmitKey: false)
    XCTAssertEqual(verdict(machine).holds, [.userDraft])
  }

  /// ⟲ Chase's own prompt (keys, then Enter, then `UserPromptSubmit`) leaves no draft once its turn
  /// ends — even when the tap reports the Enter after the hook was applied.
  func testKeysSentAsAPromptDoNotHoldAfterTheirTurnEnds() {
    let started = AgentInputStateMachine(subscription: testAccount, generation: 1)
      .applying(signal(.sessionStarted(.startup), at: 0))
      .recordingUserInput(at: Clock.at(0.9), isSubmitKey: false)
    let inOrder = started.recordingUserInput(at: Clock.at(0.95), isSubmitKey: true)
      .applying([signal(promptIn, at: 1), signal(cleanStop, at: 5)])
    XCTAssertTrue(verdict(inOrder).isAllowed, verdict(inOrder).reason)
    let enterLate = started.applying([signal(promptIn, at: 1), signal(cleanStop, at: 5)])
      .recordingUserInput(at: Clock.at(0.95), isSubmitKey: true)
    XCTAssertTrue(verdict(enterLate).isAllowed, verdict(enterLate).reason)
  }

  /// ⟲ Review #1: Chase queues prompt A (keys + Enter) mid-turn, then types draft B and does not send
  /// it. A runs as its own turn later; its submission must not swallow B: still held after A's Stop.
  func testAQueuedPromptDoesNotSwallowALaterDraft() {
    let machine = AgentInputStateMachine.claudeAtPrompt()
      .applying(signal(promptIn, at: 6))
      .recordingUserInput(at: Clock.at(6.5), isSubmitKey: false)
      .recordingUserInput(at: Clock.at(6.6), isSubmitKey: true)
      .recordingUserInput(at: Clock.at(7), isSubmitKey: false)
      .applying([signal(cleanStop, at: 8), signal(promptIn, at: 8.1), signal(cleanStop, at: 9)])
    XCTAssertEqual(verdict(machine).holds, [.userDraft])
  }

  /// ⟲ Review #1: a cron or background prompt (no Enter from Chase) does not swallow his draft.
  func testABackgroundPromptDoesNotSwallowADraft() {
    let machine = AgentInputStateMachine.claudeAtPrompt()
      .recordingUserInput(at: Clock.at(6), isSubmitKey: false)
      .applying([signal(promptIn, at: 7), signal(cleanStop, at: 8)])
    XCTAssertEqual(verdict(machine).holds, [.userDraft])
  }

  /// ⟲ Review #1: an Enter that answers a permission dialog sends no draft — not even when a cron
  /// prompt follows it.
  func testADialogEnterDoesNotSendAnEarlierDraft() {
    let dialogAnswered = AgentInputStateMachine.claudeAtPrompt()
      .applying(signal(promptIn, at: 6))
      .recordingUserInput(at: Clock.at(6.5), isSubmitKey: false)
      .applying(signal(.permissionRequested(tool: "Bash"), at: 7))
      .recordingUserInput(at: Clock.at(7.5), isSubmitKey: true)
      .applying([signal(.toolFinished(name: "Bash"), at: 8), signal(cleanStop, at: 9)])
    XCTAssertEqual(verdict(dialogAnswered).holds, [.userDraft])
    let thenCron = dialogAnswered.applying([signal(promptIn, at: 9.5), signal(cleanStop, at: 9.8)])
    XCTAssertEqual(verdict(thenCron).holds, [.userDraft])
  }

  /// ⟲ Delta A: the wall clock steps back after a `Stop` (an NTP step, a wake): the next prompt, tool
  /// and permission prompt carry older stamps and must still hold.
  func testAWallClockStepBackStillHolds() {
    let machine = AgentInputStateMachine.claudeAtPrompt().applying([
      signal(promptIn, at: 3), signal(.toolStarted(name: "Bash"), at: 3.5), signal(.permissionRequested(tool: "Bash"), at: 4),
    ])
    XCTAssertEqual(verdict(machine).holds, [.permissionPrompt])
    XCTAssertEqual(machine.state, .awaitingPermission)
    XCTAssertTrue(verdict(machine.applying(signal(cleanStop, at: 4.5))).isAllowed, "its own turn end, stamped after it, opens it")
  }

  /// ⟲ Delta B(i): queued prompt A (Enter @6.6), then draft B with an Enter that only accepted an
  /// `@`-file completion (@7.2). A's submission consumes A's Enter (oldest first), not B's: B stays a
  /// draft — and a cron prompt long after cannot take the stale Enter either. Once its window is over, B's
  /// Enter holds as an unseen Enter: nothing was typed after it (lane-cx3 S3).
  func testACompletionEnterDuringATurnSendsNothing() {
    let machine = AgentInputStateMachine.claudeAtPrompt()
      .applying(signal(promptIn, at: 6))
      .recordingUserInput(at: Clock.at(6.5), isSubmitKey: false)
      .recordingUserInput(at: Clock.at(6.6), isSubmitKey: true)
      .recordingUserInput(at: Clock.at(7), isSubmitKey: false)
      .recordingUserInput(at: Clock.at(7.2), isSubmitKey: true)
      .applying([signal(cleanStop, at: 8), signal(promptIn, at: 8.1), signal(cleanStop, at: 12)])
    XCTAssertFalse(verdict(machine).isAllowed)
    XCTAssertEqual(verdict(machine).holds, [.userDraft])
    let afterCron = machine.applying([signal(promptIn, at: 20), signal(cleanStop, at: 21)])
    XCTAssertEqual(verdict(afterCron).holds, [.unseenEnter])
  }

  /// ⟲ Delta B(ii): a completion Enter at an idle prompt sends nothing; no submission came within 2 s,
  /// so a cron prompt much later cannot take it — it still holds, as an unseen Enter (lane-cx3 S3).
  func testAnIdleEnterWithNoSubmissionIsADud() {
    let machine = AgentInputStateMachine.claudeAtPrompt()
      .recordingUserInput(at: Clock.at(6), isSubmitKey: false)
      .recordingUserInput(at: Clock.at(6.5), isSubmitKey: true)
      .applying([signal(promptIn, at: 20), signal(cleanStop, at: 30)])
    XCTAssertEqual(verdict(machine).holds, [.unseenEnter])
  }

  /// ⟲ Delta B: a dud Enter (no submission took it) holds on its own — it may have accepted a completion
  /// into the prompt — as an unseen Enter (lane-cx3 S3).
  func testADudEnterCountsAsDraftInput() {
    let machine = AgentInputStateMachine.claudeAtPrompt()
      .recordingUserInput(at: Clock.at(6), isSubmitKey: false)
      .recordingUserInput(at: Clock.at(6.1), isSubmitKey: true)
      .applying([signal(promptIn, at: 6.15), signal(cleanStop, at: 7)])
      .recordingUserInput(at: Clock.at(8), isSubmitKey: true)
      .applying([signal(promptIn, at: 20), signal(cleanStop, at: 21)])
    XCTAssertEqual(verdict(machine).holds, [.unseenEnter])
  }

  /// ⟲ Delta B: a queued prompt runs at the next turn end, however long after its Enter: its Enter
  /// stays consumable until 2 s after that turn end, and the pane opens after the queued turn.
  func testAQueuedPromptLongAfterItsEnterIsSent() {
    let machine = AgentInputStateMachine.claudeAtPrompt()
      .applying(signal(promptIn, at: 6))
      .recordingUserInput(at: Clock.at(6.5), isSubmitKey: false)
      .recordingUserInput(at: Clock.at(6.6), isSubmitKey: true)
      .applying([signal(cleanStop, at: 15), signal(promptIn, at: 15.1), signal(cleanStop, at: 16)])
    XCTAssertTrue(verdict(machine).isAllowed, verdict(machine).reason)
  }

  /// ⟲ An Enter recorded before the permission prompt's signal was drained answered the prompt: when
  /// the signal arrives late, that Enter is dropped and a later cron prompt cannot take it.
  func testADialogSignalDrainedLateDropsTheEnterAfterIt() {
    let machine = AgentInputStateMachine.claudeAtPrompt()
      .applying(signal(promptIn, at: 6))
      .recordingUserInput(at: Clock.at(6.5), isSubmitKey: false)
      .recordingUserInput(at: Clock.at(7.5), isSubmitKey: true)
      .applying([
        signal(.permissionRequested(tool: "Bash"), at: 7), signal(.toolFinished(name: "Bash"), at: 8), signal(cleanStop, at: 9),
        signal(promptIn, at: 9.5), signal(cleanStop, at: 10),
      ])
    XCTAssertEqual(verdict(machine).holds, [.userDraft])
  }

  /// ⟲ Review #9: a late, older-stamped `Stop` neither clears a newer failed turn nor moves the phase back.
  func testALateOlderStopClearsNothingNewer() {
    let failure = TurnFailure(error: "overloaded", kind: .other)
    let failed = AgentInputStateMachine.claudeAtPrompt().applying([signal(promptIn, at: 6), signal(.turnFailed(failure), at: 8)])
    let late = failed.applying(signal(.turnEnded(TurnEnd()), at: 7))
    XCTAssertEqual(late.state, .turnFailed(error: "overloaded"))
    let working = AgentInputStateMachine.claudeAtPrompt().applying([signal(promptIn, at: 8), signal(.turnEnded(TurnEnd()), at: 7)])
    XCTAssertEqual(verdict(working).holds, [.agentWorking])
  }

  /// A transcript record never counts as a submission (an interrupt or a local command writes one): the
  /// Enter still holds once its window is over, as an unseen Enter (lane-cx3 S3).
  func testATranscriptRecordDoesNotSendADraft() {
    let machine = AgentInputStateMachine.claudeAtPrompt()
      .recordingUserInput(at: Clock.at(6), isSubmitKey: false)
      .recordingUserInput(at: Clock.at(6.1), isSubmitKey: true)
      .applying(signal(.promptRecorded(markers: []), at: 6.2))
    XCTAssertEqual(verdict(machine).holds, [.unseenEnter])
  }

  /// Deliver Now overrides the typing rule (PF9: the confirm says the draft goes with the message).
  func testDeliverNowOverridesTheTypingRule() {
    let machine = AgentInputStateMachine.claudeAtPrompt().recordingUserInput(at: Clock.at(7), isSubmitKey: false)
    XCTAssertTrue(verdict(machine, .deliverNow).isAllowed)
  }

  /// ⟲ Esc on a permission prompt interrupts the turn (no `Stop`): the hold names the keystroke and
  /// still holds.
  func testDismissedPermissionPromptNamesTheInterruption() {
    let machine = AgentInputStateMachine.claudeAtPrompt()
      .applying([signal(promptIn, at: 6), signal(.permissionRequested(tool: "Bash"), at: 7)])
      .recordingUserInput(at: Clock.at(8), isSubmitKey: false)
    XCTAssertEqual(verdict(machine).holds.first, .turnInterrupted)
  }

  /// ⟲ Esc on a turn leaves no `Stop`: the hold names a possible interruption.
  func testInterruptedTurnNamesItsReason() {
    let machine = AgentInputStateMachine.claudeAtPrompt()
      .applying(signal(promptIn, at: 6)).recordingUserInput(at: Clock.at(8), isSubmitKey: false)
    XCTAssertEqual(verdict(machine).holds.first, .turnInterrupted)
  }

  // MARK: Rule 6 — limit, rotation hold, input lock, breaker, arbiter

  private var limitBlocked: AgentInputStateMachine {
    let failure = ClaudeHookEvent.failure(error: "rate_limit", reply: nil, subscription: testAccount, at: Clock.at(7))
    return AgentInputStateMachine.claudeAtPrompt().applying([signal(promptIn, at: 6), signal(.turnFailed(failure), at: 7)])
  }

  /// ⟲ A1: `StopFailure` is not a turn end; `rate_limit` sets `limitBlocked` on the pane's account.
  func testStopFailureSetsLimitBlocked() {
    guard case .limitBlocked(let hit) = limitBlocked.state else { return XCTFail("\(limitBlocked.state)") }
    XCTAssertEqual(hit.subscription, testAccount)
  }

  /// ⟲ I18 per write kind: a message.
  func testLimitBlockedHoldsAMessage() {
    XCTAssertTrue(verdict(limitBlocked, .message).holds.contains { if case .limitBlocked = $0 { true } else { false } })
  }

  /// ⟲ I18 per write kind: Deliver Now (a CR into Claude's limit dialog can buy usage).
  func testLimitBlockedHoldsDeliverNow() {
    XCTAssertFalse(verdict(limitBlocked, .deliverNow).isAllowed)
    XCTAssertTrue(verdict(limitBlocked, .deliverNow).holds.contains { if case .limitBlocked = $0 { true } else { false } })
  }

  /// ⟲ I18 per write kind: the rotation's handoff request.
  func testLimitBlockedHoldsTheHandoffRequest() {
    XCTAssertTrue(
      verdict(limitBlocked, .handoffRequest).holds.contains { if case .limitBlocked = $0 { true } else { false } })
  }

  /// ⟲ I18 per write kind: "Continue" (CommandOS never types "continue" into a limit screen; A2).
  func testLimitBlockedHoldsAContinuePrompt() {
    XCTAssertTrue(
      verdict(limitBlocked, .continuePrompt).holds.contains { if case .limitBlocked = $0 { true } else { false } })
  }

  /// ⟲ A Codex `task_complete` with an error blocks like `StopFailure`.
  func testCodexTurnErrorSetsLimitBlocked() {
    let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: nil, observedAt: Clock.at(4))
    let codex = AgentInputStateMachine(subscription: .codexPersonal, generation: 1).applying([
      signal(.turnEnded(TurnEnd()), at: 2), signal(.turnStarted(), at: 3),
      signal(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit))), at: 4),
    ])
    XCTAssertEqual(codex.state, .limitBlocked(hit))
  }

  /// ⟲ A rotation hold stops every write except the rotation's own handoff request (I7).
  func testRotationHoldStopsAllButTheHandoffRequest() {
    let held = openContext(rotationHold: true)
    XCTAssertEqual(verdict(.claudeAtPrompt(), .message, context: held).holds, [.rotationHold])
    XCTAssertEqual(verdict(.claudeAtPrompt(), .deliverNow, context: held).holds, [.rotationHold])
    XCTAssertTrue(verdict(.claudeAtPrompt(), .handoffRequest, context: held).isAllowed)
  }

  /// ⟲ The input lock (`paused`) stops every write.
  func testInputLockHolds() {
    XCTAssertEqual(verdict(.claudeAtPrompt(), .handoffRequest, context: openContext(inputLocked: true)).holds, [.inputLocked])
  }

  /// ⟲ The breaker holds until the next clean turn end after it opened.
  func testOpenBreakerHoldsUntilTheNextCleanTurnEnd() {
    let open = AgentInputStateMachine.claudeAtPrompt().openingBreaker(at: Clock.at(6), reason: "not recorded")
    XCTAssertEqual(verdict(open).holds, [.breakerOpen("not recorded")])
    XCTAssertTrue(verdict(open.applying([signal(promptIn, at: 7), signal(cleanStop, at: 8)])).isAllowed)
  }

  /// Deliver Now overrides an open breaker (F2 #3).
  func testDeliverNowOverridesTheBreaker() {
    let open = AgentInputStateMachine.claudeAtPrompt().openingBreaker(at: Clock.at(6), reason: "not recorded")
    XCTAssertTrue(verdict(open, .deliverNow).isAllowed)
  }

  /// ⟲ A16: the agent's arbiter must grant the write.
  func testBusyArbiterHolds() {
    let busy = openContext(arbiter: .busy("A rotation owns this session."))
    XCTAssertEqual(verdict(.claudeAtPrompt(), context: busy).holds, [.arbiterBusy("A rotation owns this session.")])
  }

  // MARK: Rule 1 — a version CommandOS can read, a write-enabled provider, no change found

  /// ⟲ I13, Chase's 2026-10-23 ruling: a Claude update holds nothing; a Codex version off the allowed list holds
  /// every write, Deliver Now included; so does a change the pane's own self-check found.
  func testUnlistedVersionHolds() {
    let claude = SignalSupport().writeGate(provider: .claude, version: "2.1.311")
    XCTAssertEqual(verdict(.claudeAtPrompt(), .deliverNow, context: openContext(gate: claude)).holds, [])
    let gate = SignalSupport(isCodexWriteEnabled: true).writeGate(provider: .codex, version: "0..162")
    let codex = AgentInputStateMachine(subscription: .codexPersonal, generation: 1).applying(signal(.turnEnded(TurnEnd()), at: 2))
    let result = verdict(codex, .deliverNow, context: openContext(gate: gate))
    XCTAssertEqual(result.holds, [.writesPaused(.versionUnknown(.codex))])
    XCTAssertEqual(result.reason, "Automation paused: Corc can't tell which Codex version runs here.")
    let changed = WritePause.contractChanged(.claude, version: "2.1.311", findings: ["Claude's Stop hook data has no prompt_id."])
    let held = verdict(.claudeAtPrompt(), .deliverNow, context: openContext(gate: .paused(changed)))
    XCTAssertEqual(held.holds, [.writesPaused(changed)])
    XCTAssertEqual(
      held.reason,
      "Automation paused: Claude 2.1.311 changed in a way Corc can't read. Claude's Stop hook data has no prompt_id.")
  }

  /// ⟲ Codex writes stay off until C0b (A20).
  func testCodexWritesOffHolds() {
    let gate = SignalSupport().writeGate(provider: .codex, version: "0.157.1")
    let codex = AgentInputStateMachine(subscription: .codexPersonal, generation: 1).applying(signal(.turnEnded(TurnEnd()), at: 2))
    XCTAssertEqual(verdict(codex, context: openContext(gate: gate)).holds, [.writesPaused(.providerWritesOff(.codex))])
  }

  // MARK: Generations and the session end

  /// ⟲ I3: a turn end of another generation does not open this generation's prompt.
  func testSignalOfAnotherGenerationIsIgnored() {
    let machine = AgentInputStateMachine(subscription: testAccount, generation: 2).applying(signal(cleanStop, at: 5, generation: 1))
    XCTAssertEqual(machine.state, .starting)
    XCTAssertEqual(verdict(machine).holds, [.firstTurnPending])
  }

  func testSessionEndHolds() {
    let machine = AgentInputStateMachine.claudeAtPrompt().applying(signal(.sessionEnded(reason: "other"), at: 6))
    XCTAssertEqual(machine.state, .exited)
    XCTAssertEqual(verdict(machine).holds, [.sessionEnded])
  }

  /// A `Stop` with background tasks still allows a write (Claude queues a paste as its own turn); the
  /// guarded Enter catches a turn that starts first.
  func testStopWithBackgroundTasksStillAllows() {
    let machine = AgentInputStateMachine.claudeAtPrompt().applying(
      signal(.turnEnded(TurnEnd(promptID: "p2", backgroundTaskCount: 2)), at: 6))
    XCTAssertTrue(verdict(machine).isAllowed)
    XCTAssertEqual(machine.lastTurnEnd?.backgroundTaskCount, 2)
  }
}
