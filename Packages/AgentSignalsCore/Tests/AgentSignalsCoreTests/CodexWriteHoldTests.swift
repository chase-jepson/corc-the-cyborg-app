import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// The C0b contract deltas for Codex writes, with Codex writes ON in the fixtures (A20: the gate stays
/// off in the app until corc1 turns it on). Delta 1: a large body gets its Enter. Delta 3: an approval
/// dialog writes no record, so a pane after a tool call with no `task_complete` gets no byte of any
/// kind. Delta 5: busy input would be a steer, so a busy pane gets none either. Delta 9: a pane at the
/// trust dialog (no rollout yet) gets none — Enter there trusts the folder and saves it.
final class CodexWriteHoldTests: XCTestCase {
  /// A Codex pane at its prompt after one owner turn, quiet for 2 s.
  private func readyPane() async throws -> FakeCodexPane {
    let pane = try FakeCodexPane()
    await pane.start()
    try await pane.ownerTurn()
    await pane.advance(2)
    return pane
  }

  private func run(_ write: AutomationWrite, _ pane: FakeCodexPane) async -> AutomationWriteOutcome {
    await pane.runner().run(write, into: pane, writeAhead: CodexWriteAhead())
  }

  /// Every write kind, with a rotation hold on and off (the handoff request is the one write a rotation
  /// hold lets through).
  private var everyWrite: [(kind: WriteKind, rotationHold: Bool)] {
    WriteKind.withNoLimitStanding.flatMap { kind in [(kind, false), (kind, true)] }
  }

  // MARK: Delta 1 — the guarded Enter for a large Codex body

  /// ⟲ The whole path on the fake Codex: preface paste, body paste (drawn as `[Pasted Content N chars]`),
  /// the guarded CR, and Codex's own record of ONE user message holding both markers.
  func testALargeCodexMessageGetsItsEnterAndIsRecorded() async throws {
    let pane = try await readyPane()
    let write = try messageWrite()
    let outcome = await run(write, pane)
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
    let writes = await pane.writes
    XCTAssertEqual(writes, [write.injection.lineWrite, try XCTUnwrap(write.injection.startingBodyOnItsOwnLine().bodyWrite), Data([0x0D])])
    let breakers = await pane.breakerReasons
    XCTAssertEqual(breakers, [])
  }

  // MARK: Delta 3 — an approval dialog leaves no record

  /// ⟲ A tool call with no `task_complete` after it — what an approval dialog leaves in the rollout —
  /// holds every write kind, Deliver Now and the handoff request included: not one byte. Enter would
  /// approve the command (C0b-2).
  func testAPaneWaitingAtAnApprovalGetsNoByteOfAnyKind() async throws {
    for (kind, rotationHold) in everyWrite {
      let pane = try await readyPane()
      try await pane.type("run pwd with escalated permissions")
      try await pane.enter()
      await pane.advance(1)
      try await pane.showApprovalDialog()
      await pane.advance(20)
      await pane.set { $0.isRotationHold = rotationHold }
      let outcome = await run(try lineWrite(kind: kind), pane)
      XCTAssertEqual(outcome, .notWritten(InjectionHold.agentWorking.text), "\(kind), hold \(rotationHold)")
      let writes = await pane.writes
      XCTAssertEqual(writes, [], "\(kind), hold \(rotationHold)")
    }
  }

  /// ⟲ The same from the LIVE records (`codex/c0b-rollout-turns.jsonl`): after T2's clean end, T3's
  /// `exec` call and its `token_usage_record` (T3's `task_started` and prompt, which the fixture does not
  /// keep, are added in their live shape) — the 19.7 s wait shows no record, and every kind holds. Only
  /// T3's own `task_complete` lets a write through.
  func testTheLiveApprovalWaitHoldsEveryKindUntilItsTaskComplete() throws {
    let lines = try [C0bFixture.sessionMeta()] + C0bFixture.rollout("T1") + C0bFixture.rollout("T2")
    let t3 = try C0bFixture.rollout("T3")
    let head = [
      #"{"timestamp":"2026-10-08T17:48:19.012Z","type":"event_msg","payload":{"type":"task_started","turn_id":"00000000-0000-4000-8000-000000000011"}}"#,
      #"{"timestamp":"2026-10-08T17:48:19.050Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Run the shell command pwd once, requesting escalated permissions. Then reply DONE."}]}}"#,
    ].map { Data($0.utf8) }
    let waiting = try machine(lines + head + t3.prefix(2))
    let now = try XCTUnwrap(SignalTime.isoDate("2026-10-08T17:48:40.000Z"))
    for (kind, rotationHold) in everyWrite {
      let verdict = waiting.injectionVerdict(for: kind, now: now, context: openContext(rotationHold: rotationHold))
      XCTAssertEqual(verdict.holds, working(kind, rotationHold: rotationHold), "\(kind), hold \(rotationHold)")
    }
    let answered = try machine(lines + head + t3)
    XCTAssertTrue(answered.injectionVerdict(for: .message, now: now.addingTimeInterval(10), context: openContext()).isAllowed)
  }

  /// ⟲ Belt and braces: a rollout user message is always inside a turn (a new one or a steer), so it
  /// holds by itself, even if its `task_started` were never read.
  func testARolloutUserMessageAloneHolds() throws {
    let lines = try [C0bFixture.sessionMeta()] + C0bFixture.rollout("T1")
    let prompt = Data(
      #"{"timestamp":"2026-10-08T17:48:19.050Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"hello"}]}}"#
        .utf8)
    let now = try XCTUnwrap(SignalTime.isoDate("2026-10-08T17:48:30.000Z"))
    XCTAssertTrue(try machine(lines).injectionVerdict(for: .message, now: now, context: openContext()).isAllowed)
    XCTAssertEqual(
      try machine(lines + [prompt]).injectionVerdict(for: .deliverNow, now: now, context: openContext()).holds, [.agentWorking])
  }

  // MARK: C0b2 delta 1 — a goal starts the next turn on its own

  /// A Codex pane whose goal turn just ended, its screen quiet for 1.1 s already: the quiet-output rule
  /// alone would let a write through at once.
  private func goalTurnJustEnded() async throws -> FakeCodexPane {
    let pane = try FakeCodexPane()
    await pane.start()
    try await pane.type("set a goal and work on it")
    try await pane.enter()
    await pane.advance(2)
    try await pane.finishTurn(reply: "ONE", quietFor: 1.1)
    return pane
  }

  /// ⟲ Right after a Codex turn end, no write of any kind starts: the paste waits out the settle window,
  /// since a goal starts the next turn 7 ms after `task_complete` and a paste then lands in a busy
  /// composer. Not one byte.
  func testNoWriteStartsWhileACodexTurnEndSettles() async throws {
    for kind in WriteKind.allCases {
      let pane = try await goalTurnJustEnded()
      await pane.advance(0.003)
      let outcome = await run(try lineWrite(kind: kind), pane)
      XCTAssertEqual(outcome, .notWritten(InjectionHold.turnSettling.text), "\(kind)")
      let writes = await pane.writes
      XCTAssertEqual(writes, [], "\(kind)")
    }
  }

  /// ⟲ After the window, the pane drained right before write 1a shows the continuation that started in
  /// the meantime: nothing is typed. With no continuation, the write goes in.
  func testAfterTheSettleWindowTheContinuationHoldsAndNoneLetsTheWriteIn() async throws {
    let busy = try await goalTurnJustEnded()
    try await busy.goalContinuation(after: 0.007)
    await busy.advance(AgentInputStateMachine.codexTurnSettleSeconds)
    let held = await run(try messageWrite(), busy)
    XCTAssertEqual(held, .notWritten(InjectionHold.agentWorking.text))
    let busyWrites = await busy.writes
    XCTAssertEqual(busyWrites, [])

    let idle = try await goalTurnJustEnded()
    await idle.advance(AgentInputStateMachine.codexTurnSettleSeconds)
    let outcome = await run(try messageWrite(), idle)
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
  }

  // MARK: Delta 5 — busy input is a steer

  /// ⟲ Never into a busy Codex pane: typed while a turn runs, a prompt would join it as a steer, and the
  /// one `task_complete` would answer it instead of the turn's first prompt (C0b-2, T2). Every kind holds
  /// while T2 streams its first answer.
  func testABusyCodexPaneGetsNoByteOfAnyKind() throws {
    let lines = try [C0bFixture.sessionMeta()] + C0bFixture.rollout("T1")
    let streaming = try machine(lines + C0bFixture.rollout("T2").prefix(4))
    let now = try XCTUnwrap(SignalTime.isoDate("2026-10-08T17:47:55.300Z"))
    for (kind, rotationHold) in everyWrite {
      let verdict = streaming.injectionVerdict(for: kind, now: now, context: openContext(rotationHold: rotationHold))
      XCTAssertEqual(verdict.holds, working(kind, rotationHold: rotationHold), "\(kind), hold \(rotationHold)")
    }
  }

  /// The same on the fake: a write into a running turn types nothing.
  func testAWriteIntoARunningCodexTurnTypesNothing() async throws {
    let pane = try await readyPane()
    try await pane.type("write the numbers 1 to 200")
    try await pane.enter()
    await pane.advance(5)
    for kind in WriteKind.allCases {
      let outcome = await run(try lineWrite(kind: kind), pane)
      XCTAssertEqual(outcome, .notWritten(InjectionHold.agentWorking.text), "\(kind)")
    }
    let writes = await pane.writes
    XCTAssertEqual(writes, [])
  }

  // MARK: Delta 7 — a mid-turn kill leaves the turn open

  /// ⟲ The live T6 tail: SIGTERM mid-turn leaves `task_started`, `turn_context`, the prompt and its
  /// `item_completed` — no `task_complete`, no `turn_aborted`. The pane reads working (never at its
  /// prompt) until its process is gone, then ended: no turn end is ever made up, and nothing is typed.
  func testAKillAfterTaskStartedIsNeverATurnEnd() throws {
    let folder = try TempFolder()
    defer { folder.remove() }
    try folder.write("signals.jsonl", "")
    let lines = try [C0bFixture.sessionMeta()] + C0bFixture.rollout("T5") + C0bFixture.rollout("T6")
    try folder.write("rollout.jsonl", lines.map { String(decoding: $0, as: UTF8.self) + "\n" }.joined())
    let pane = AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: .codexPersonal, spoolPath: folder.path("signals.jsonl"),
        launchedAt: Clock.at(0), launchVersion: "0.157.1", expectsStatusLine: false)
    ).followingCLIFile(folder.path("rollout.jsonl")).withHistoryScanned()
    let now = try XCTUnwrap(SignalTime.isoDate("2026-10-08T17:50:55.000Z"))
    let (read, events) = pane.draining(now: now)
    XCTAssertEqual(read.machine.state, .working)
    let ends = events.filter { if case .signal(let signal) = $0, case .turnEnded = signal.kind { true } else { false } }
    XCTAssertEqual(ends.count, 1, "T5's end only")

    let exited = read.notingExit(at: now)
    XCTAssertEqual(exited.machine.state, .exited)
    for kind in WriteKind.withNoLimitStanding {
      XCTAssertEqual(exited.machine.injectionVerdict(for: kind, now: now, context: openContext()).holds, [.sessionEnded], "\(kind)")
    }
  }

  // MARK: Turn ids (review-cxw S1)

  /// ⟲ Probe P4: a `task_complete` of ANOTHER turn id while a turn runs (a nested or mirrored turn) is not
  /// that turn's end: the pane holds. The open turn's own `task_complete` releases it.
  func testATaskCompleteOfAnotherTurnIdHolds() {
    let started = #"{"timestamp":"2026-10-08T17:47:48.323Z","type":"event_msg","payload":{"type":"task_started","turn_id":"parent"}}"#
    let prompt = #"{"timestamp":"2026-10-08T17:47:48.416Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"go"}]}}"#
    let child = #"{"timestamp":"2026-10-08T17:47:50.000Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"child","last_agent_message":"child done"}}"#
    let parent = #"{"timestamp":"2026-10-08T17:47:55.000Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"parent","last_agent_message":"done"}}"#
    let now = SignalTime.isoDate("2026-10-08T17:47:52.000Z")!
    let mismatched = try! machine([started, prompt, child].map { Data($0.utf8) })
    for kind in WriteKind.allCases {
      XCTAssertFalse(mismatched.injectionVerdict(for: kind, now: now, context: openContext()).isAllowed, "\(kind)")
    }
    let matched = try! machine([started, prompt, child, parent].map { Data($0.utf8) })
    XCTAssertTrue(matched.injectionVerdict(for: .message, now: now.addingTimeInterval(10), context: openContext()).isAllowed)
  }

  // MARK: A reply over the tailer's cap

  /// ⟲ A Codex reply is kept whole, up to the tailer's line cap (4 MB). A `task_complete` line over it is
  /// skipped whole: the pane reports a missed signal and holds — the reply is unavailable — and no turn
  /// end is made from it, so nothing ever reads a cut reply as the whole one.
  func testATurnEndOverTheTailersCapIsAMissedSignalNeverAShortReply() throws {
    let folder = try TempFolder()
    defer { folder.remove() }
    try folder.write("signals.jsonl", "")
    let reply = String(repeating: "x", count: JSONLLineSplitter.defaultMaxLineBytes + 1_024)
    let complete: [String: Any] = [
      "timestamp": "2026-10-08T17:50:34.325Z", "type": "event_msg",
      "payload": ["type": "task_complete", "turn_id": "t5", "last_agent_message": reply],
    ]
    let lines = try [C0bFixture.sessionMeta()] + C0bFixture.rollout("T1")
      + [try JSONSerialization.data(withJSONObject: complete)]
    try folder.write("rollout.jsonl", lines.map { String(decoding: $0, as: UTF8.self) + "\n" }.joined())
    let pane = AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: .codexPersonal, spoolPath: folder.path("signals.jsonl"),
        launchedAt: Clock.at(0), launchVersion: "0.157.1", expectsStatusLine: false)
    ).followingCLIFile(folder.path("rollout.jsonl"))

    let now = try XCTUnwrap(SignalTime.isoDate("2026-10-08T17:50:40.000Z"))
    let (read, events) = pane.draining(now: now)

    let kinds = events.compactMap { if case .signal(let signal) = $0 { signal.kind } else { nil } }
    let replies = kinds.compactMap { if case .turnEnded(let end) = $0 { end.replyHead } else { nil } }
    XCTAssertEqual(replies, ["Sent `PAPAYA-5512` to claude·peer 7Q2K and acknowledged message `c0b1a2b3c4d5e6f7`."], "T1's only")
    XCTAssertTrue(kinds.contains { if case .unrecognized(let reason) = $0 { reason.contains("skipped a") } else { false } })
    guard case .unknown = read.machine.state else { return XCTFail("\(read.machine.state)") }
    XCTAssertFalse(read.machine.injectionVerdict(for: .handoffRequest, now: now, context: openContext()).isAllowed)
  }

  // MARK: Delta 9 — the trust dialog

  /// ⟲ A Codex pane at its trust dialog (a folder its config does not trust) has no rollout and no
  /// turn: every kind holds — Enter there would trust the folder and save it to the owner's config.
  func testAPaneAtTheTrustDialogGetsNoByteOfAnyKind() async throws {
    for (kind, rotationHold) in everyWrite {
      let pane = try FakeCodexPane()
      try await pane.startAtTrustDialog()
      await pane.advance(60)
      await pane.set { $0.isRotationHold = rotationHold }
      let outcome = await run(try lineWrite(kind: kind), pane)
      XCTAssertEqual(outcome, .notWritten(InjectionHold.firstTurnPending.text), "\(kind), hold \(rotationHold)")
      let writes = await pane.writes
      XCTAssertEqual(writes, [], "\(kind), hold \(rotationHold)")
    }
  }

  // MARK: Helpers

  /// The holds of a working pane: the work itself, and a rotation hold for every kind but the handoff
  /// request.
  private func working(_ kind: WriteKind, rotationHold: Bool) -> [InjectionHold] {
    [.agentWorking] + (rotationHold && kind != .handoffRequest ? [.rotationHold] : [])
  }

  /// A Codex generation-1 machine fed `lines` as the pane's rollout reader would.
  private func machine(_ lines: [Data]) throws -> AgentInputStateMachine {
    let signals = lines.compactMap { line in
      CodexRolloutRecordParser.parse(line: line).signal(generation: 1, subscription: .codexPersonal, receivedAt: Clock.at(0))
    }
    return AgentInputStateMachine(subscription: .codexPersonal, generation: 1).applying(signals)
  }
}

/// A write-ahead record that keeps nothing.
private struct CodexWriteAhead: AutomationWriteAhead {
  func typing(_ write: AutomationWrite) async throws {}
  func finished(_ write: AutomationWrite, outcome: AutomationWriteOutcome) async {}
}
