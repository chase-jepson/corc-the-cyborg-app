import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// S1 #7 failed turns (A1, I30, I31, §3.4 failed-turn table): each kind is its own state and hold
/// reason, each holds every write kind, and each clears only on a clean turn end or a fresh session
/// start. Reports that arrive in pieces (Claude: the hook, then the transcript; Codex: the token
/// count, then `task_complete`) fold into one block.
final class FailedTurnTests: XCTestCase {
  private func failed(_ failure: TurnFailure) -> AgentInputStateMachine {
    AgentInputStateMachine.claudeAtPrompt().applying([signal(promptIn, at: 6), signal(.turnFailed(failure), at: 7)])
  }

  private let limitHit = UsageLimitHit(subscription: testAccount, window: .fiveHour, resetsAt: nil, observedAt: Clock.at(7))
  private var usageLimit: TurnFailure { TurnFailure(error: "rate_limit", kind: .usageLimit(limitHit)) }
  private let full = TurnFailure(error: "invalid_request", kind: .contextExhausted(ContextExhaustion(source: .failedTurn)))
  private let other = TurnFailure(error: "overloaded", kind: .other)

  private func verdict(_ machine: AgentInputStateMachine, _ kind: WriteKind) -> InjectionVerdict {
    machine.injectionVerdict(for: kind, now: Clock.at(10), context: openContext())
  }

  /// ⟲ I31: a usage limit → `limitBlocked`, "usage limit".
  func testUsageLimitIsLimitBlocked() {
    let machine = failed(usageLimit)
    XCTAssertEqual(machine.state, .limitBlocked(limitHit))
    XCTAssertEqual(verdict(machine, .message).holds, [.limitBlocked(limitHit)])
    XCTAssertEqual(verdict(machine, .message).reason, "Usage limit: Claude hit its 5-hour limit. Corc types nothing here.")
  }

  /// ⟲ I31, I30: "Prompt is too long" → `contextExhausted`, "context full".
  func testFullContextIsContextExhausted() {
    let machine = failed(full)
    XCTAssertEqual(machine.state, .contextExhausted(ContextExhaustion(source: .failedTurn)))
    XCTAssertEqual(verdict(machine, .message).reason, "Context full: any input would fail again. Corc types nothing here.")
  }

  /// ⟲ I31: any other error → `turnFailed`, with corc3's words.
  func testOtherErrorIsTurnFailed() {
    let machine = failed(other)
    XCTAssertEqual(machine.state, .turnFailed(error: "overloaded"))
    XCTAssertEqual(verdict(machine, .message).holds, [.turnFailed(error: "overloaded")])
    XCTAssertEqual(verdict(machine, .message).reason, "The last turn ended with an error — type in the pane to retry.")
  }

  /// ⟲ A1, I18, I30: every failed-turn kind holds every write kind, Deliver Now and the handoff
  /// request included.
  func testEveryFailedTurnHoldsEveryWriteKind() {
    for failure in [usageLimit, full, other] {
      for kind in WriteKind.allCases {
        XCTAssertFalse(verdict(failed(failure), kind).isAllowed, "\(failure.error) let \(kind) through")
      }
    }
  }

  /// ⟲ A clean `Stop` clears every kind.
  func testACleanTurnEndClears() {
    for failure in [usageLimit, full, other] {
      XCTAssertTrue(verdict(failed(failure).applying(signal(cleanStop, at: 9)), .message).isAllowed, failure.error)
    }
  }

  /// ⟲ review-cxw M2 (probe P1): Codex reports a usage limit in its token count WHILE the turn runs;
  /// that turn's own clean `task_complete` does not clear it — the limit came after the turn started.
  /// Only a turn started after the limit, ending cleanly, does (or, for Claude, a fresh start).
  func testAMidTurnLimitSurvivesThatTurnsCleanEnd() {
    let codexHit = UsageLimitHit(subscription: .codexPersonal, window: .unknown, resetsAt: nil, observedAt: Clock.at(12))
    let firstTurn = [
      signal(.turnStarted(), at: 1), signal(.promptRecorded(markers: []), at: 1.1),
      signal(.turnEnded(TurnEnd(replyHead: "ok", replyLength: 2)), at: 5),
    ]
    let midTurn = AgentInputStateMachine(subscription: .codexPersonal, generation: 1).applying(firstTurn + [
      signal(.turnStarted(), at: 10), signal(.promptRecorded(markers: []), at: 10.1), signal(.limitReported(codexHit), at: 12),
      signal(.turnEnded(TurnEnd(replyHead: "done", replyLength: 4)), at: 13),
    ])
    XCTAssertEqual(midTurn.state, .limitBlocked(codexHit))
    for kind in WriteKind.allCases {
      XCTAssertFalse(midTurn.injectionVerdict(for: kind, now: Clock.at(20), context: openContext()).isAllowed, "\(kind)")
    }
    let nextTurn = midTurn.applying([
      signal(.turnStarted(), at: 30), signal(.promptRecorded(markers: []), at: 30.1),
      signal(.turnEnded(TurnEnd(replyHead: "ok", replyLength: 2)), at: 35),
    ])
    XCTAssertNil(nextTurn.block)
    XCTAssertEqual(nextTurn.state, .atPrompt(since: Clock.at(35)))
  }

  /// A limit from before the turn started (the turn the owner typed after it) clears at that turn's end.
  func testALimitBeforeTheTurnClearsAtItsEnd() {
    let limited = failed(usageLimit).applying([signal(promptIn, at: 8), signal(cleanStop, at: 9)])
    XCTAssertNil(limited.block)
  }

  /// ⟲ Final confirm #3: a FRESH `SessionStart` clears; `clear` and `compact` do not.
  func testOnlyAFreshSessionStartClears() {
    let limited = failed(usageLimit)
    XCTAssertFalse(limited.applying(signal(.sessionStarted(.clear), at: 9)).block == nil)
    XCTAssertFalse(limited.applying(signal(.sessionStarted(.compact), at: 9)).block == nil)
    XCTAssertFalse(limited.applying(signal(.sessionStarted(.resume), at: 9)).block == nil, "a resume after turns is not fresh")
    XCTAssertNil(limited.applying(signal(.sessionStarted(.startup), at: 9)).block)
  }

  /// ⟲ Claude's own auto-continue notices, the idle notice and quiet output do not clear a limit.
  func testLimitSurvivesNoticesAndQuiet() {
    let machine = failed(usageLimit).applying([signal(.notice(.autoResume(.fired)), at: 8), signal(.notice(.idlePrompt), at: 9)])
    XCTAssertEqual(machine.state, .limitBlocked(limitHit))
    XCTAssertEqual(machine.lastAutoResumeNotice, .fired)
  }

  /// ⟲ Review #6: Claude's auto-continue "disabled" (its limit screen with paid options) and "stale"
  /// (waiting for an Enter) notices are a usage limit even with no `StopFailure`; only a clean turn
  /// end or a fresh start clears them.
  func testAutoResumeDisabledAndStaleHold() {
    for notice in [ClaudeAutoResumeNotice.disabled, .stale] {
      let machine = AgentInputStateMachine.claudeAtPrompt().applying(signal(.notice(.autoResume(notice)), at: 6))
      guard case .limitBlocked(let hit) = machine.state else { return XCTFail("\(notice): \(machine.state)") }
      XCTAssertEqual(hit.subscription, testAccount)
      XCTAssertEqual(hit.window, .unknown)
      XCTAssertFalse(verdict(machine, .deliverNow).isAllowed)
      XCTAssertNotNil(machine.applying(signal(.notice(.idlePrompt), at: 7)).block)
      XCTAssertNil(machine.applying(signal(cleanStop, at: 8)).block)
    }
  }

  /// ⟲ A vaguer report of the same failure never downgrades a full context to a plain failure.
  func testAVaguerReportKeepsTheSpecificKind() {
    let machine = failed(full).applying(signal(.turnFailed(TurnFailure(error: "invalid_request", kind: .other)), at: 7.1))
    XCTAssertEqual(machine.state, .contextExhausted(ContextExhaustion(source: .failedTurn)))
  }

  /// ⟲ A failure report older than the last clean turn end (a transcript read late) changes nothing.
  func testAStaleFailureReportIsIgnored() {
    let machine = AgentInputStateMachine.claudeAtPrompt().applying(signal(.turnFailed(full), at: 4))
    XCTAssertEqual(machine.state, .atPrompt(since: Clock.at(5)))
  }

  /// ⟲ The synthetic Codex hit: weekly window and reset from the token count, kept when the failed
  /// `task_complete` (no reset in its string form) follows.
  func testCodexReportsMergeIntoOneBlock() throws {
    let lines = try Fixture.lines("codex/rate-limit-hit.synthetic.jsonl").map(CodexRolloutRecordParser.parse(line:))
    let machine = AgentInputStateMachine(subscription: .codexPersonal, generation: 1).applying(
      lines.compactMap { $0.signal(generation: 1, subscription: .codexPersonal, receivedAt: Clock.at(0)) })
    guard case .limitBlocked(let hit) = machine.state else { return XCTFail("\(machine.state)") }
    XCTAssertEqual(hit.window, .weekly)
    XCTAssertEqual(hit.resetsAt, Date(timeIntervalSince1970: 1_791_968_433))
  }

  /// ⟲ Claude: the hook's hit and the transcript's record merge in either order.
  func testClaudeReportsMergeInEitherOrder() {
    let fromHook = UsageLimitHit(subscription: testAccount, window: .unknown, resetsAt: nil, observedAt: Clock.at(6))
    let reset = Date(timeIntervalSince1970: 1_791_421_200)
    let fromTranscript = UsageLimitHit(subscription: testAccount, window: .fiveHour, resetsAt: reset, observedAt: Clock.at(6.1))
    let hookFirst = AgentInputStateMachine.claudeAtPrompt().applying([
      signal(.turnFailed(TurnFailure(error: "rate_limit", kind: .usageLimit(fromHook))), at: 6),
      signal(.limitReported(fromTranscript), at: 6.1),
    ])
    let transcriptFirst = AgentInputStateMachine.claudeAtPrompt().applying([
      signal(.limitReported(fromTranscript), at: 6.1),
      signal(.turnFailed(TurnFailure(error: "rate_limit", kind: .usageLimit(fromHook))), at: 6.2),
    ])
    for machine in [hookFirst, transcriptFirst] {
      guard case .limitBlocked(let hit) = machine.state else { return XCTFail("\(machine.state)") }
      XCTAssertEqual(hit.window, .fiveHour)
      XCTAssertEqual(hit.resetsAt, reset)
    }
  }

  // MARK: Reading-based full context (final #2)

  private func reading(
    generation: UInt64 = 1, label: ContextReading.Label = .exact, source: ContextReading.Source = .claudeStatusLine,
    caveats: [ContextReading.Caveat] = [], tokens: Int = 200_400, window: Int = 200_000, at seconds: TimeInterval = 6
  ) -> ContextReading {
    ContextReading(
      provider: .claude, generation: generation, label: label, usedPercent: 100, usedTokens: tokens, windowTokens: window,
      observedAt: Clock.at(seconds), source: source, caveats: caveats, reason: "test")
  }

  /// ⟲ An exact status-line reading of this generation, after its last clean turn end, that meets the
  /// window (a 1M → 200K drop) sets `contextExhausted` without waiting for a failed turn.
  func testAnExactReadingAtTheWindowSetsContextExhausted() {
    let machine = AgentInputStateMachine.claudeAtPrompt().noting(reading())
    XCTAssertEqual(
      machine.state, .contextExhausted(ContextExhaustion(source: .reading, requestTokens: 200_400, limitTokens: 200_000)))
    XCTAssertFalse(machine.injectionVerdict(for: .message, now: Clock.at(10), context: openContext()).isAllowed)
    XCTAssertNotNil(AgentInputStateMachine.claudeAtPrompt().noting(reading(tokens: 200_000)).block, "meeting the window counts")
  }

  /// ⟲ Final #2: estimated (post-compaction), stale and unchecked-version readings never set it.
  func testOnlyAnExactReadingCanSetIt() {
    let atPrompt = AgentInputStateMachine.claudeAtPrompt()
    XCTAssertNil(atPrompt.noting(reading(label: .estimated, source: .claudeCompaction)).block)
    XCTAssertNil(atPrompt.noting(reading(label: .stale)).block)
    XCTAssertNil(atPrompt.noting(reading(label: .estimated, caveats: [.signalsUnconfirmed(waitingFor: nil)])).block)
    XCTAssertNil(atPrompt.noting(reading(caveats: [.signalsUnconfirmed(waitingFor: nil)])).block, "any unchecked caveat")
    XCTAssertNil(atPrompt.noting(reading(source: .codexTokenCount)).block, "a status-line reading only")
  }

  /// ⟲ Final #2: only this generation's reading, taken after its last clean turn end, and only one
  /// that meets the window.
  func testOnlyACurrentReadingAfterTheTurnEndCanSetIt() {
    let atPrompt = AgentInputStateMachine.claudeAtPrompt()
    XCTAssertNil(atPrompt.noting(reading(generation: 2)).block)
    XCTAssertNil(atPrompt.noting(reading(at: 4)).block, "taken before the last clean turn end")
    XCTAssertNil(atPrompt.noting(reading(tokens: 199_999)).block, "below the window")
    let fresh = AgentInputStateMachine(subscription: testAccount, generation: 1).applying(signal(.sessionStarted(.startup), at: 0))
    XCTAssertNil(fresh.noting(reading()).block, "no clean turn end yet")
  }
}
