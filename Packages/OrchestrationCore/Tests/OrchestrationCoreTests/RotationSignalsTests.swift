import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// Core-three F3 #1, #3: the App's signals as SessionRotation reads them — the work fold and its
/// activity (A9), the observation (I6, I9, I30) and the turn-end watch (§3.8 capture).
final class RotationSignalsTests: XCTestCase {
  private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
  private let agent = AgentRef(agentID: AgentID(), generation: Generation(rawValue: 2)!)

  // MARK: Fold

  func testTheFoldCountsCleanTurnsWorkingTimeAndCompaction() {
    let fold = RotationPaneFold(provider: .claude).applying(
      [
        signal(.promptSubmitted(promptID: "p1", markers: []), at: 0),
        signal(.turnEnded(AgentSignalsCore.TurnEnd()), at: 30),
        signal(.promptSubmitted(promptID: "p2", markers: []), at: 40),
        signal(.turnFailed(AgentSignalsCore.TurnFailure(error: "overloaded", kind: .other)), at: 50),
        signal(.promptSubmitted(promptID: "p3", markers: []), at: 60),
        signal(.compactionFinished(postTokens: 9_000), at: 70),
      ], lastPromptInputAt: nil
    ).fold

    let work = fold.work(now: Self.t0.addingTimeInterval(100))
    XCTAssertEqual(work.turns, 1, "only clean turn ends count")
    XCTAssertEqual(work.workingTime, 30 + 10 + 40, accuracy: 0.001, "a running turn counts up to now")
    XCTAssertTrue(work.compacted)
  }

  /// ⟲ lane-cx3 (g), lane-cl3a: a turn whose only work was a compaction — Codex's `/compact`, which ends with
  /// no reply — is no turn for the budget, and its time is no Working time; its compaction is the owner's and
  /// never counts (Q117, `RotationOwnCompactionTests`). A turn that compacted on its way to a reply is a turn,
  /// its compaction Codex's own, and so is the next one that ends with no reply and no compaction of its own
  /// (its start unread here).
  func testACompactionTurnIsNoTurnForTheBudget() {
    let fold = RotationPaneFold(provider: .codex).applying(
      [
        signal(.turnStarted(turnID: "t1"), at: 0),
        signal(.turnEnded(AgentSignalsCore.TurnEnd(turnID: "t1", replyHead: "done", replyLength: 4)), at: 10),
        signal(.turnStarted(turnID: "t2"), at: 20),
        signal(.compactionFinished(postTokens: nil), at: 23),
        signal(.turnEnded(AgentSignalsCore.TurnEnd(turnID: "t2")), at: 24),
        signal(.turnStarted(turnID: "t3"), at: 30),
        signal(.compactionFinished(postTokens: nil), at: 35),
        signal(.turnEnded(AgentSignalsCore.TurnEnd(turnID: "t3", replyHead: "ok", replyLength: 2)), at: 40),
        signal(.turnEnded(AgentSignalsCore.TurnEnd(turnID: "t4")), at: 60),
      ], lastPromptInputAt: nil
    ).fold

    let work = fold.work(now: Self.t0.addingTimeInterval(100))
    XCTAssertEqual(work.turns, 3, "the compaction turn t2 is no turn; t1, t3 and t4 are")
    XCTAssertTrue(work.compacted)
    XCTAssertEqual(work.workingTime, 10 + 10, accuracy: 0.001, "t2's 4 s are no Working time")
  }

  /// ⟲ While a `/compact` turn runs, only its end can tell it apart: its time counts up to now, as any running
  /// turn's does, and its reply-less end takes it back out.
  func testARunningCompactionTurnCountsUntilItsEndTellsItApart() {
    let running = RotationPaneFold(provider: .codex).applying(
      [signal(.turnStarted(turnID: "t1"), at: 0), signal(.compactionFinished(postTokens: nil), at: 30)],
      lastPromptInputAt: nil
    ).fold
    XCTAssertEqual(running.work(now: Self.t0.addingTimeInterval(40)).workingTime, 40, accuracy: 0.001)

    let ended = running.applying([signal(.turnEnded(AgentSignalsCore.TurnEnd(turnID: "t1")), at: 45)], lastPromptInputAt: nil).fold
    let work = ended.work(now: Self.t0.addingTimeInterval(100))
    XCTAssertEqual(work.workingTime, 0, accuracy: 0.001)
    XCTAssertEqual(work.turns, 0)
  }

  /// ⟲ Claude's `/compact` runs no turn: a compaction between turns never makes the next turn a
  /// compaction's own, even when its `Stop` carries no reply.
  func testACompactionBetweenTurnsLeavesTheNextTurnATurn() {
    let fold = RotationPaneFold(provider: .claude).applying(
      [
        signal(.compactionFinished(postTokens: nil), at: 0),
        signal(.promptSubmitted(promptID: "p1", markers: []), at: 10),
        signal(.turnEnded(AgentSignalsCore.TurnEnd(promptID: "p1")), at: 20),
      ], lastPromptInputAt: nil
    ).fold

    XCTAssertEqual(fold.turns, 1)
    XCTAssertTrue(fold.compacted)
  }

  /// ⟲ review-cxr NIT: an aborted turn — Codex `turn_aborted`, Esc — stops its Working time at the abort.
  /// It is no turn end, so it counts no turn; the next turn's time counts from its own start.
  func testAnAbortClosesTheRunningTime() {
    let aborted = RotationPaneFold(provider: .codex).applying(
      [signal(.turnStarted(turnID: "t1"), at: 0), signal(.turnAborted(turnID: "t1"), at: 5)], lastPromptInputAt: nil
    ).fold
    let idle = aborted.work(now: Self.t0.addingTimeInterval(40))
    XCTAssertEqual(idle.turns, 0)
    XCTAssertEqual(idle.workingTime, 5, accuracy: 0.001, "the aborted turn still runs")

    let next = aborted.applying(
      [
        signal(.turnStarted(turnID: "t2"), at: 50),
        signal(.turnEnded(AgentSignalsCore.TurnEnd(turnID: "t2", replyHead: "ok", replyLength: 2)), at: 60),
      ], lastPromptInputAt: nil
    ).fold
    let work = next.work(now: Self.t0.addingTimeInterval(1_000))
    XCTAssertEqual(work.turns, 1)
    XCTAssertEqual(work.workingTime, 5 + 10, accuracy: 0.001, "the aborted turn ran on to the next start")
  }

  /// ⟲ A9: a Claude prompt is reported once, with its markers, so the handoff request's own turn is told
  /// apart from Chase's; the transcript's copy of the same prompt is never a second turn start.
  func testAClaudePromptIsOneTurnStartCarryingItsMarkers() {
    let activity = RotationPaneFold(provider: .claude).applying(
      [
        signal(.promptSubmitted(promptID: "p1", markers: ["0123456789abcdef"]), at: 0),
        signal(.promptRecorded(markers: ["0123456789abcdef"]), at: 1),
        signal(.turnStarted(), at: 1),
      ], lastPromptInputAt: nil
    ).activity

    XCTAssertEqual(activity, [.turnStarted(prompt: "0123456789abcdef")])
  }

  func testACodexPromptIsItsRecordedUserMessage() {
    let activity = RotationPaneFold(provider: .codex).applying(
      [signal(.turnStarted(), at: 0), signal(.promptRecorded(markers: ["0123456789abcdef"]), at: 1)],
      lastPromptInputAt: nil
    ).activity

    XCTAssertEqual(activity, [.turnStarted(prompt: "0123456789abcdef")])
  }

  /// ⟲ A9: a key, paste or drop since the last fold is user input; input seen before the fold started
  /// is not.
  func testOnlyNewUserInputIsActivity() {
    let seen = Self.t0
    let fold = RotationPaneFold(provider: .claude, seenPromptInputAt: seen)

    let same = fold.applying([], lastPromptInputAt: seen)
    let later = same.fold.applying([], lastPromptInputAt: seen.addingTimeInterval(1))
    let again = later.fold.applying([], lastPromptInputAt: seen.addingTimeInterval(1))

    XCTAssertEqual(same.activity, [])
    XCTAssertEqual(later.activity, [.userInput])
    XCTAssertEqual(again.activity, [])
  }

  // MARK: Observation

  /// ⟲ I9: atPrompt only on an allowed verdict, never on a quiet pane that is otherwise held.
  func testAtPromptOnlyOnAnAllowedVerdict() {
    let allowed = pane(state: .atPrompt(since: Self.t0), holds: [])
    let held = pane(state: .atPrompt(since: Self.t0), holds: [.userDraft])
    let unwatched = pane(state: .atPrompt(since: Self.t0), holds: nil)

    XCTAssertEqual(RotationObservationMaker.input(of: allowed), .atPrompt)
    XCTAssertEqual(RotationObservationMaker.input(of: held), .idleHold(InjectionHold.userDraft.text))
    XCTAssertEqual(RotationObservationMaker.input(of: unwatched), .busy(RotationObservationMaker.notWatched))
  }

  /// ⟲ I30: a full context, a limit, a failed turn and an exited CLI keep their own states, whatever
  /// the verdict says.
  func testBlockedStatesKeepTheirOwnInput() {
    let exhaustion = ContextExhaustion(source: .failedTurn, requestTokens: nil, limitTokens: nil)
    let allowed: [InjectionHold] = []

    XCTAssertEqual(
      RotationObservationMaker.input(of: pane(state: .contextExhausted(exhaustion), holds: allowed)),
      .contextExhausted)
    XCTAssertEqual(
      RotationObservationMaker.input(of: pane(state: .turnFailed(error: "overloaded"), holds: allowed)), .turnFailed)
    XCTAssertEqual(RotationObservationMaker.input(of: pane(state: .exited, holds: allowed)), .exited)
  }

  /// ⟲ review-anyver F1, mutant "a changed-contract pane rotates": a pane whose writes are paused — a change its own
  /// self-check found, a version CommandOS can't read — is busy with the pause's words in every blocked state too, so a
  /// limit, a full context or a failed turn there is no safe point, not even for a CommandOS-built handoff (Chase's
  /// "Stop until fixed").
  func testAPausedPaneIsBusyInEveryBlockedState() {
    let exhaustion = ContextExhaustion(source: .failedTurn, requestTokens: nil, limitTokens: nil)
    let hit = UsageLimitHit(subscription: .claudePersonal, window: .unknown, resetsAt: nil, observedAt: Self.t0)
    let changed = WritePause.contractChanged(.claude, version: "2.1.311", findings: ["Claude's Stop hook data has no prompt_id."])
    for pause in [changed, .versionUnknown(.claude)] {
      for state in [AgentInputState.limitBlocked(hit), .contextExhausted(exhaustion), .turnFailed(error: "overloaded")] {
        let input = RotationObservationMaker.input(of: pane(state: state, holds: [.writesPaused(pause)]))
        XCTAssertEqual(input, .busy(pause.text), "\(state) \(pause)")
        XCTAssertEqual(
          SafePointRule.wait(
            for: RotationObservation(agent: agent, input: input), origin: .commandOSBuilt, overriddenProcesses: []),
          .notAtPrompt(pause.text), "\(state)")
      }
    }
  }

  func testACodexPaneBeforeItsFirstTurnIsBeforeFirstTurnAndClaudeIsBusy() {
    let holds: [InjectionHold] = [.firstTurnPending]

    XCTAssertEqual(
      RotationObservationMaker.input(of: pane(provider: .codex, state: .starting, holds: holds)), .beforeFirstTurn)
    XCTAssertEqual(
      RotationObservationMaker.input(of: pane(provider: .claude, state: .starting, holds: holds)),
      .busy(InjectionHold.firstTurnPending.text))
  }

  /// ⟲ (C0b3 delta 2) A Codex limit token count with no turn start seen — a resume's goal turn whose start
  /// was missed — is that turn's, so the pane reads busy, never `.limitBlocked` mid-turn: a built move
  /// waits for the turn's end (C0b delta 7), then the limit stands.
  func testACodexLimitBeforeAnySeenTurnStartIsBusyUntilTheTurnEnds() {
    let generation = agent.generation.signalValue
    let hit = UsageLimitHit(subscription: .codexPersonal, window: .unknown, resetsAt: nil, observedAt: Self.t0)
    let limited = AgentInputStateMachine(subscription: .codexPersonal, generation: generation)
      .applying(AgentSignal(generation: generation, at: Self.t0, kind: .limitReported(hit)))
    func input(_ machine: AgentInputStateMachine, at seconds: TimeInterval) -> RotationInputState {
      let context = VerdictContext(writeGate: .allowed, terminal: TerminalModeTracker())
      let holds = machine.injectionVerdict(for: .handoffRequest, now: Self.t0.addingTimeInterval(seconds), context: context)
      return RotationObservationMaker.input(of: pane(provider: .codex, state: machine.state, holds: holds.holds))
    }
    guard case .busy = input(limited, at: 1) else { return XCTFail("\(input(limited, at: 1))") }
    let ended = limited.applying(
      AgentSignal(generation: generation, at: Self.t0.addingTimeInterval(2), kind: .turnEnded(TurnEnd(turnID: "t1"))))
    XCTAssertEqual(input(ended, at: 3), .limitBlocked)
  }

  /// ⟲ Gate FINAL #2: the reading carries its label and source, and whether it came after the last
  /// clean turn end.
  func testTheReadingKeepsItsLabelSourceAndTurnEndOrder() throws {
    let reading = ContextReading(
      provider: .claude, generation: 2, label: .exact, usedPercent: 72, usedTokens: 150_000, windowTokens: 200_000,
      observedAt: Self.t0.addingTimeInterval(10), source: .claudeStatusLine, reason: "")
    let after = pane(reading: reading, lastCleanTurnEndAt: Self.t0)
    let before = pane(reading: reading, lastCleanTurnEndAt: Self.t0.addingTimeInterval(20))

    let mapped = try XCTUnwrap(RotationObservationMaker.reading(of: after))
    XCTAssertEqual(mapped.generation, agent.generation)
    XCTAssertEqual(try XCTUnwrap(mapped.fraction), 0.72, accuracy: 0.0001, "the reading's own percent, not its tokens")
    XCTAssertEqual(mapped.confidence, .exact)
    XCTAssertEqual(mapped.source, .statusLine)
    XCTAssertTrue(mapped.isAfterLastTurnEnd)
    XCTAssertFalse(try XCTUnwrap(RotationObservationMaker.reading(of: before)).isAfterLastTurnEnd)
    XCTAssertFalse(
      try XCTUnwrap(RotationObservationMaker.reading(of: pane(reading: reading, lastCleanTurnEndAt: nil)))
        .isAfterLastTurnEnd, "no clean turn end yet")
  }

  func testAnEstimatedReadingStaysEstimatedAndANoneReadingIsNone() throws {
    let estimated = ContextReading(
      provider: .claude, generation: 2, label: .estimated, usedPercent: 40, usedTokens: nil, windowTokens: nil,
      observedAt: Self.t0, source: .claudeCompaction, reason: "")
    let none = ContextReading(
      provider: .claude, generation: 2, label: .unavailable, usedPercent: nil, usedTokens: nil, windowTokens: nil,
      observedAt: nil, source: .none, reason: "No reading yet.")

    let mapped = try XCTUnwrap(RotationObservationMaker.reading(of: pane(reading: estimated)))
    XCTAssertEqual(mapped.confidence, .estimated)
    XCTAssertEqual(try XCTUnwrap(mapped.fraction), 0.40, accuracy: 0.0001)
    XCTAssertNil(RotationObservationMaker.reading(of: pane(reading: none)))
  }

  func testSettingsMapToTheTrigger() {
    let trigger = RotationSettingsMapping.trigger(
      mode: .askFirst, pendingPercent: 70, forcePercent: 90, tokenCap: nil, noticeMinutes: 2, budgetTurns: 40,
      budgetWorkingMinutes: 120)

    XCTAssertEqual(
      trigger,
      RotationTrigger(
        softThreshold: 0.70, hardCeiling: 0.90, budgetTurns: 40, budgetWorkingTime: 7_200, tokenCap: nil,
        minimumNotice: 120, mode: .askFirst))
  }

  // MARK: Turn watch

  /// ⟲ §3.8: the handoff is the request turn's whole final reply — the Stop hook's when the spool kept it
  /// whole — never another turn's.
  func testTheRequestTurnEndsWithItsOwnWholeReply() async throws {
    let watch = RotationTurnWatch()
    let nonce = "0123456789abcdef"
    watch.feed(
      [
        signal(.promptSubmitted(promptID: "other", markers: []), at: 0),
        signal(.turnEnded(AgentSignalsCore.TurnEnd(promptID: "other", replyHead: "not it", replyLength: 6)), at: 1),
        signal(.promptSubmitted(promptID: "req", markers: [nonce]), at: 2),
        signal(.turnEnded(AgentSignalsCore.TurnEnd(promptID: "req", replyHead: "the handoff", replyLength: 11)), at: 3),
      ], of: agent)

    let end = try await watch.turnEnd(of: agent, .promptHolding(nonce.uppercased()))

    XCTAssertEqual(end, .finished("the handoff"))
  }

  /// ⟲ A turn that ended before the request went in never answers it, even with no prompt id to tell
  /// them apart.
  func testATurnEndBeforeTheRequestNeverAnswersIt() async throws {
    let watch = RotationTurnWatch()
    let nonce = "0123456789abcdef"
    watch.feed(
      [
        signal(.turnEnded(AgentSignalsCore.TurnEnd(replyHead: "not it", replyLength: 6)), at: 0),
        signal(.promptSubmitted(promptID: nil, markers: [nonce]), at: 1),
      ], of: agent)

    let waiting = Task { [agent] in try await watch.turnEnd(of: agent, .promptHolding(nonce)) }
    try await Task.sleep(nanoseconds: 50_000_000)
    watch.feed([signal(.turnEnded(AgentSignalsCore.TurnEnd(replyHead: "the handoff", replyLength: 11)), at: 2)], of: agent)

    let end = try await waiting.value
    XCTAssertEqual(end, .finished("the handoff"))
  }

  /// ⟲ A reply the spool cut (over 1 KB) waits for the transcript's turn, and takes its whole text.
  func testACutReplyWaitsForTheTranscriptTurn() async throws {
    let watch = RotationTurnWatch()
    let nonce = "0123456789abcdef"
    let whole = String(repeating: "x", count: 3_000)
    watch.feed(
      [
        signal(.promptSubmitted(promptID: "req", markers: [nonce]), at: 0),
        signal(
          .turnEnded(AgentSignalsCore.TurnEnd(promptID: "req", replyHead: String(whole.prefix(1_024)), replyLength: 3_000)),
          at: 1),
      ], of: agent)

    let waiting = Task { [agent] in try await watch.turnEnd(of: agent, .promptHolding(nonce)) }
    try await Task.sleep(nanoseconds: 50_000_000)
    watch.feed([.turn(try Self.claudeTurn(prompt: "Corc rotation \(nonce): x", promptID: "req", reply: whole))], of: agent)

    let end = try await waiting.value
    XCTAssertEqual(end, .finished(whole))
  }

  func testAFailedRequestTurnIsItsFailure() async throws {
    let watch = RotationTurnWatch()
    let nonce = "0123456789abcdef"
    watch.feed(
      [
        signal(.promptSubmitted(promptID: "req", markers: [nonce]), at: 0),
        signal(
          .turnFailed(
            AgentSignalsCore.TurnFailure(
              error: "invalid_request",
              kind: .contextExhausted(ContextExhaustion(source: .failedTurn, requestTokens: nil, limitTokens: nil)))),
          at: 1),
      ], of: agent)

    let end = try await watch.turnEnd(of: agent, .promptHolding(nonce))

    XCTAssertEqual(end, .failed(.contextFull))
  }

  func testTheFirstTurnIsTheSuccessorsReadinessReply() async throws {
    let watch = RotationTurnWatch()
    let waiting = Task { [agent] in try await watch.turnEnd(of: agent, .first) }
    try await Task.sleep(nanoseconds: 50_000_000)

    watch.feed(
      [
        signal(.promptSubmitted(promptID: "kick", markers: []), at: 0),
        signal(.turnEnded(AgentSignalsCore.TurnEnd(promptID: "kick", replyHead: "CORC-READY ab12cd34ef567890", replyLength: 27)), at: 1),
      ], of: agent)

    let end = try await waiting.value
    XCTAssertEqual(end, .finished("CORC-READY ab12cd34ef567890"))
  }

  func testAnotherGenerationsTurnNeverAnswers() async throws {
    let watch = RotationTurnWatch()
    let other = AgentRef(agentID: agent.agentID, generation: Generation(rawValue: 3)!)
    watch.feed([signal(.turnEnded(AgentSignalsCore.TurnEnd(replyHead: "hi", replyLength: 2)), at: 0)], of: other)

    let waiting = Task { [agent] in try await watch.turnEnd(of: agent, .first) }
    try await Task.sleep(nanoseconds: 50_000_000)
    waiting.cancel()

    do {
      _ = try await waiting.value
      XCTFail("another generation's turn answered")
    } catch is CancellationError {}
  }

  /// The coordinator cancels a wait at its deadline: the waiter returns at once.
  func testACancelledWaitReturnsPromptly() async throws {
    let watch = RotationTurnWatch()
    let waiting = Task { [agent] in try await watch.turnEnd(of: agent, .promptHolding("0123456789abcdef")) }
    try await Task.sleep(nanoseconds: 20_000_000)
    let started = Date()
    waiting.cancel()

    await XCTAssertThrowsCancellation { try await waiting.value }
    XCTAssertLessThan(Date().timeIntervalSince(started), 1)
  }

  // MARK: Helpers

  private func signal(_ kind: AgentSignal.Kind, at seconds: TimeInterval) -> PaneSignalEvent {
    .signal(AgentSignal(generation: agent.generation.signalValue, at: Self.t0.addingTimeInterval(seconds), kind: kind))
  }

  private func pane(
    provider: Provider = .claude, state: AgentInputState = .atPrompt(since: t0),
    holds: [InjectionHold]? = [], reading: ContextReading? = nil,
    lastCleanTurnEndAt: Date? = nil, isTurnOpen: Bool = false, dependents: SessionDependents = .none
  ) -> RotationPaneReading {
    RotationPaneReading(
      agent: agent, provider: provider, state: state, holds: holds,
      reading: reading
        ?? ContextReading(
          provider: provider, generation: nil, label: .unavailable, usedPercent: nil, usedTokens: nil,
          windowTokens: nil, observedAt: nil, source: .none, reason: "No reading yet."),
      lastCleanTurnEndAt: lastCleanTurnEndAt, isTurnOpen: isTurnOpen, dependents: dependents)
  }

  /// A Claude turn, read from transcript lines as the signals read them.
  /// `absorbing`: the turn took in a prompt the owner typed while it ran (a `queued_command`, V1i N(b)).
  /// `stamp`: every record's time, the turn's `turn_duration` included. A transcript turn counts as its
  /// prompt's end only when that record comes at or after a `Stop` of the prompt, so the default is later than
  /// every `Stop` these tests stamp.
  static func claudeTurn(
    prompt: String, promptID: String, reply: String, absorbing: Bool = false, stamp: String = "2027-06-01T12:00:00.000Z"
  ) throws -> ClaudeTurn {
    let queued: [[String: Any]] = [
      ["type": "attachment", "isSidechain": false, "timestamp": stamp,
       "attachment": ["type": "queued_command", "prompt": "what next?", "commandMode": "prompt", "origin": ["kind": "human"]]]
    ]
    let records: [[String: Any]] = [
      ["type": "user", "isSidechain": false, "promptId": promptID, "timestamp": stamp,
       "message": ["role": "user", "content": prompt]],
    ] + (absorbing ? queued : []) + [
      ["type": "assistant", "isSidechain": false, "timestamp": stamp,
       "message": ["id": "m-\(promptID)", "content": [["type": "text", "text": reply]]]],
      ["type": "system", "subtype": "turn_duration", "isSidechain": false, "timestamp": stamp],
    ]
    var assembler = ClaudeTurnAssembler()
    var turn: ClaudeTurn?
    for record in records {
      let step = assembler.adding(ClaudeTranscriptParser.parse(line: try JSONSerialization.data(withJSONObject: record)))
      assembler = step.assembler
      turn = step.turn ?? turn
    }
    return try XCTUnwrap(turn)
  }
}

private extension Generation {
  var signalValue: UInt64 { rawValue }
}

func XCTAssertThrowsCancellation(_ body: () async throws -> Any, file: StaticString = #filePath, line: UInt = #line) async {
  do {
    _ = try await body()
    XCTFail("no cancellation", file: file, line: line)
  } catch is CancellationError {
  } catch {
    XCTFail("threw \(error)", file: file, line: line)
  }
}

/// The turn watch when the CLI exits (a successor killed during `awaitingReady`).
final class RotationTurnWatchExitTests: XCTestCase {
  /// ⟲ A wait for a turn that never comes fails at the CLI's exit, not at the 5-minute deadline; a turn
  /// that ended before the exit still answers.
  func testAnExitFailsTheWaitAtOnce() async throws {
    let watch = RotationTurnWatch()
    let agent = AgentRef(agentID: AgentID(), generation: Generation(rawValue: 2)!)
    let waiting = Task { try await watch.turnEnd(of: agent, .first) }
    try await Task.sleep(nanoseconds: 50_000_000)

    watch.ended(agent)

    let end = await Self.value(of: waiting)
    XCTAssertEqual(end, .failed(.sessionEnded))
    let later = await Self.value(of: Task { try await watch.turnEnd(of: agent, .promptHolding("0123456789abcdef")) })
    XCTAssertEqual(later, .failed(.sessionEnded))
  }

  /// The wait's answer within 2 s; nil when it had none by then (it is cancelled).
  private static func value(of wait: Task<SessionRotation.TurnEnd, Error>) async -> SessionRotation.TurnEnd? {
    let deadline = Task {
      try await Task.sleep(nanoseconds: 2_000_000_000)
      wait.cancel()
    }
    defer { deadline.cancel() }
    return try? await wait.value
  }

  func testATurnBeforeTheExitStillAnswers() async throws {
    let watch = RotationTurnWatch()
    let agent = AgentRef(agentID: AgentID(), generation: .first)
    watch.feed(
      [.signal(AgentSignal(generation: 1, at: Date(), kind: .turnEnded(AgentSignalsCore.TurnEnd(replyHead: "CORC-READY x", replyLength: 12))))],
      of: agent)
    watch.ended(agent)

    let end = try await watch.turnEnd(of: agent, .first)
    XCTAssertEqual(end, .finished("CORC-READY x"))
  }
}

/// review-f3 M4, from its probe: approving the agent's own permission prompt in the handoff turn is
/// not "You typed in this session".
final class RotationDialogInputTests: XCTestCase {
  /// ⟲ The Enter that answers a permission prompt is no activity; a key at the prompt is.
  func testAnsweringAPermissionPromptIsNotTyping() {
    let t0 = Date(timeIntervalSince1970: 1_000)
    var machine = AgentInputStateMachine(subscription: .claudePersonal, generation: 1)
    machine = machine.applying(
      AgentSignal(generation: 1, at: t0, kind: .promptSubmitted(promptID: "p", markers: ["0123456789abcdef"])))
    machine = machine.applying(AgentSignal(generation: 1, at: t0.addingTimeInterval(1), kind: .permissionRequested(tool: "Bash")))
    let fold = RotationPaneFold(provider: .claude, seenPromptInputAt: machine.lastPromptInputAt)
    machine = machine.recordingUserInput(at: t0.addingTimeInterval(2), isSubmitKey: true)

    let answered = fold.applying([], lastPromptInputAt: machine.lastPromptInputAt)
    XCTAssertEqual(answered.activity, [], "the approval of the agent's own prompt stops the rotation as 'You typed'")

    machine = machine.applying(AgentSignal(generation: 1, at: t0.addingTimeInterval(3), kind: .turnEnded(AgentSignalsCore.TurnEnd())))
    machine = machine.recordingUserInput(at: t0.addingTimeInterval(4), isSubmitKey: false)
    XCTAssertEqual(answered.fold.applying([], lastPromptInputAt: machine.lastPromptInputAt).activity, [.userInput])
  }

  /// ⟲ review-f3 round 3 N1, its probe: Chase approves the predecessor's permission prompt in the handoff
  /// turn, then types a draft while the approved tool runs — before any hook line ends the dialog. That
  /// draft is typing: A9 stops the rotation, so retire never kills the pane with it (CT-76).
  func testProbeADraftAfterTheDialogAnswerIsStillTyping() {
    let t0 = Date(timeIntervalSince1970: 1_000)
    var machine = AgentInputStateMachine(subscription: .claudePersonal, generation: 1)
    machine = machine.applying(
      AgentSignal(generation: 1, at: t0, kind: .promptSubmitted(promptID: "p", markers: ["0123456789abcdef"])))
    machine = machine.applying(AgentSignal(generation: 1, at: t0.addingTimeInterval(1), kind: .permissionRequested(tool: "Bash")))
    var fold = RotationPaneFold(provider: .claude, seenPromptInputAt: machine.lastPromptInputAt)
    machine = machine.recordingUserInput(at: t0.addingTimeInterval(2), isSubmitKey: true)
    let answered = fold.applying([], lastPromptInputAt: machine.lastPromptInputAt)
    XCTAssertEqual(answered.activity, [], "the approval itself")
    fold = answered.fold

    machine = machine.recordingUserInput(at: t0.addingTimeInterval(3), isSubmitKey: false)

    XCTAssertEqual(
      fold.applying([], lastPromptInputAt: machine.lastPromptInputAt).activity, [.userInput],
      "a draft typed after the approval does not stop the rotation, and retire kills the pane with it")
    XCTAssertTrue(machine.hasUnsentDraft)
  }
}
