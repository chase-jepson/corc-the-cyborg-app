import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// C0b deltas 5 and 7 for the rotation's turn reads, on Codex rollout records in their live 0.157.1
/// shapes (`docs/evidence/core3-contract-probe/codex/c0b-rollout-turns.jsonl`): a handoff reply over
/// 1 KB reaches the capture whole; a steered turn's one reply answers the LAST prompt, so it never
/// counts as the handoff; a turn killed after `task_started` never ends.
final class CodexRotationTurnTests: XCTestCase {
  private let agent = AgentRef(agentID: AgentID(), generation: Generation(rawValue: 2)!)
  private let nonce = "0123456789abcdef"

  /// One rollout record as the pane's reader turns it into events (no record of its own: `.other`).
  private func events(_ json: String) -> [PaneSignalEvent] {
    let line = CodexRolloutRecordParser.parse(line: Data(json.utf8))
    return line.signal(generation: 2, subscription: .codexPersonal, receivedAt: Date()).map { [.signal($0)] } ?? []
  }

  private func taskStarted(_ time: String) -> String {
    #"{"timestamp":"2026-10-08T17:47:\#(time)Z","type":"event_msg","payload":{"type":"task_started","turn_id":"t2","model_context_window":258400}}"#
  }

  private func userMessage(_ text: String, _ time: String) -> String {
    let object: [String: Any] = [
      "timestamp": "2026-10-08T17:47:\(time)Z", "type": "response_item",
      "payload": ["type": "message", "role": "user", "content": [["type": "input_text", "text": text]]],
    ]
    return String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
  }

  private func taskComplete(_ reply: String, _ time: String) -> String {
    let object: [String: Any] = [
      "timestamp": "2026-10-08T17:47:\(time)Z", "type": "event_msg",
      "payload": [
        "type": "task_complete", "turn_id": "t2", "last_agent_message": reply, "completed_at": 1_791_481_679,
        "duration_ms": 10_974, "time_to_first_token_ms": 353,
      ],
    ]
    return String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
  }

  private var request: String { RotationTemplates.handoffRequest(nonce: nonce) }

  /// ⟲ Delta 5 (found here): the handoff request's turn ends with a reply over 1 KB — every real
  /// handoff — and the capture gets it whole, end marker and all. Cut to the spool's 1 KB, it never came
  /// (Codex has no transcript turn to fill it in): every Codex rotation would end "no handoff".
  func testALongCodexHandoffReachesTheCaptureWhole() async throws {
    let handoff = "Goal: ship it.\n" + String(repeating: "Done: one more step.\n", count: 200) + "STATUS: working"
    let reply = "\(RotationTemplates.handoffBegin(nonce))\n\(handoff)\n\(RotationTemplates.handoffEnd(nonce))"
    XCTAssertGreaterThan(reply.utf8.count, 4_000)
    let watch = RotationTurnWatch()
    watch.feed(
      events(taskStarted("48.323")) + events(userMessage(request, "48.416")) + events(taskComplete(reply, "59.298")),
      of: agent)

    let end = await value(of: Task { [agent, nonce] in try await watch.turnEnd(of: agent, .promptHolding(nonce)) })

    guard case .finished(let text)? = end else { return XCTFail("no whole reply: \(String(describing: end))") }
    XCTAssertEqual(HandoffCapture.extract(from: text, nonce: nonce)?.text, handoff)
  }

  /// Delta 5, C0b T2: the owner's prompt typed while the handoff turn runs joins it as a steer, and the
  /// ONE `task_complete` answers that prompt ("SECOND"), not the request. The reply carries no marker of
  /// this rotation's, so it is never taken as the handoff ("the agent's reply had no handoff"); and the
  /// steer itself is a second turn start, so the rotation stops as "You typed" first (A9).
  func testASteeredHandoffTurnNeverGivesItsReplyAsTheHandoff() async throws {
    let steer = "CommandOS request 5e2c0b9a: reply with the single word SECOND."
    let turn =
      events(taskStarted("48.323")) + events(userMessage(request, "48.416")) + events(userMessage(steer, "55.238"))
      + events(taskComplete("SECOND", "59.298"))
    let watch = RotationTurnWatch()
    watch.feed(turn, of: agent)

    let end = await value(of: Task { [agent, nonce] in try await watch.turnEnd(of: agent, .promptHolding(nonce)) })

    XCTAssertEqual(end, .finished("SECOND"))
    XCTAssertNil(HandoffCapture.extract(from: "SECOND", nonce: nonce))
    let activity = RotationPaneFold(provider: .codex).applying(turn, lastPromptInputAt: nil).activity
    let starts = activity.compactMap { if case .turnStarted(let prompt) = $0 { prompt } else { nil } }
    XCTAssertEqual(starts.count, 2, "the request and the steer")
    XCTAssertEqual(starts.filter { $0.contains(nonce) }.count, 1, "only the request holds the nonce")
  }

  /// ⟲ Delta 7: Codex killed mid-turn leaves `task_started`, the prompt and its `item_completed`, and no
  /// `task_complete` or `turn_aborted` (C0b T6). The turn never ends: the wait fails at the exit as
  /// "session ended", never with a reply.
  func testATurnKilledAfterTaskStartedNeverEnds() async throws {
    let itemCompleted =
      #"{"timestamp":"2026-10-08T17:50:49.130Z","type":"event_msg","payload":{"type":"item_completed","turn_id":"t6","item":{"type":"UserMessage"}}}"#
    let watch = RotationTurnWatch()
    watch.feed(events(taskStarted("49.084")) + events(userMessage(request, "49.129")) + events(itemCompleted), of: agent)
    let waiting = Task { [agent, nonce] in try await watch.turnEnd(of: agent, .promptHolding(nonce)) }
    try await Task.sleep(nanoseconds: 50_000_000)

    watch.ended(agent)

    let end = await value(of: waiting)
    XCTAssertEqual(end, .failed(.sessionEnded))
  }

  /// ⟲ Delta 7 and corc1's SIGTERM ruling: Codex reports a usage limit in its token count while the
  /// turn still runs, before that turn's `task_complete` (`codex/rate-limit-hit.synthetic.jsonl`). The
  /// pane reads limit-blocked, but a CommandOS-built handoff — the failover — must not start yet: it ends
  /// in the predecessor's SIGTERM, and SIGTERM mid-turn leaves the turn open (C0b T6). It starts once the
  /// failed `task_complete` lands.
  func testABuiltHandoffWaitsForTheTurnsTaskCompleteBeforeTheRetirement() {
    let limit = #"""
      {"timestamp":"2026-10-08T17:47:50.000Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"total_tokens":16707},"model_context_window":258400},"rate_limits":{"primary":{"used_percent":100.0,"window_minutes":10080,"resets_at":1791968433},"secondary":null,"rate_limit_reached_type":"rate_limit_reached","plan_type":"pro"}}}
      """#
    let failed = #"""
      {"timestamp":"2026-10-08T17:47:51.000Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"t2","last_agent_message":null,"error":{"message":"You've hit your usage limit.","codex_error_info":"usage_limit_exceeded"}}}
      """#
    let midTurn = events(taskStarted("48.323")) + events(userMessage("fix the bug", "48.416")) + events(limit)
    let blocked = machine(midTurn)
    guard case .limitBlocked = blocked.state else { return XCTFail("\(blocked.state)") }
    XCTAssertNotNil(SafePointRule.wait(for: observation(blocked), origin: .commandOSBuilt, overriddenProcesses: []))

    let ended = machine(midTurn + events(failed))
    guard case .limitBlocked = ended.state else { return XCTFail("\(ended.state)") }
    XCTAssertNil(SafePointRule.wait(for: observation(ended), origin: .commandOSBuilt, overriddenProcesses: []))
  }

  // MARK: C0b2 delta 5 — a manual /compact is a turn of its own

  /// The live `/compact` turn's records (`codex/c0b2-rollout-turns.jsonl` T5, codex-cli 0.161.0): no
  /// prompt record, a top-level `compacted`, and `task_complete` with a null reply.
  private let compactionTurn = [
    #"{"session": "A", "turn": "T5", "timestamp": "2026-10-09T00:34:24.455Z", "ordinal": 94, "type": "event_msg", "payload": {"type": "task_started", "turn_id": "00000000-0000-4000-8000-000000c0b242", "root_turn_id": "00000000-0000-4000-8000-000000c0b242", "started_at": 1791506064, "model_context_window": 258400, "collaboration_mode_kind": "default"}}"#,
    #"{"session": "A", "turn": "T5", "timestamp": "2026-10-09T00:34:27.989Z", "ordinal": 96, "type": "compacted", "payload": {"message": "", "replacement_history_items": 6}}"#,
    #"{"session": "A", "turn": "T5", "timestamp": "2026-10-09T00:34:27.994Z", "ordinal": 100, "type": "event_msg", "payload": {"type": "task_complete", "turn_id": "00000000-0000-4000-8000-000000c0b242", "last_agent_message": null, "started_at": 1791506064, "completed_at": 1791506067, "duration_ms": 3541}}"#,
  ]

  /// ⟲ A compaction turn that ends after the request's prompt went in — the request steered into a
  /// `/compact`, then answered in a turn of its own — is never the handoff turn, and never in its way:
  /// the capture takes the turn that holds the handoff.
  func testACompactionTurnIsNeverTheHandoffTurn() throws {
    let handoff = "Goal: ship it.\nSTATUS: working"
    let reply = "\(RotationTemplates.handoffBegin(nonce))\n\(handoff)\n\(RotationTemplates.handoffEnd(nonce))"
    let compaction = compactionTurn.flatMap(events)
    let ends = compaction.compactMap { event -> AgentSignalsCore.TurnEnd? in
      if case .signal(let signal) = event, case .turnEnded(let end) = signal.kind { return end }
      return nil
    }
    XCTAssertEqual(ends.map(\.replyHead), [nil], "the live compaction turn ends with no reply")
    let steered = Array(compaction.prefix(1)) + events(userMessage(request, "48.416")) + Array(compaction.dropFirst())
    let history = RotationTurnHistory().adding(steered)
    XCTAssertNil(history.end(of: .promptHolding(nonce)), "a turn with no reply is no handoff turn")
    XCTAssertNil(history.end(of: .first))

    let answered = history.adding(events(taskStarted("50.000")) + events(taskComplete(reply, "59.298")))
    XCTAssertEqual(answered.end(of: .promptHolding(nonce)), .finished(reply))
    XCTAssertEqual(answered.end(of: .first), .finished(reply))
  }

  /// ⟲ lane-cx3 (g), on the live records: the `/compact` turn is no turn for the budget, after a real one
  /// that is; and it is the owner's own `/compact`, so the generation does not count as compacted (Chase's Q117,
  /// 2026-10-12).
  func testTheLiveCompactionTurnIsNoTurnForTheBudget() {
    let reply = "Done."
    let real = events(taskStarted("48.323")) + events(userMessage("go on", "48.416")) + events(taskComplete(reply, "59.298"))
    let fold = RotationPaneFold(provider: .codex).applying(real + compactionTurn.flatMap(events), lastPromptInputAt: nil).fold

    XCTAssertEqual(fold.turns, 1)
    XCTAssertFalse(fold.compacted, "the owner's /compact marks nothing")
  }

  private func machine(_ events: [PaneSignalEvent]) -> AgentInputStateMachine {
    events.reduce(AgentInputStateMachine(subscription: .codexPersonal, generation: 2)) { machine, event in
      guard case .signal(let signal) = event else { return machine }
      return machine.applying(signal)
    }
  }

  /// The rotation's observation of a Codex pane with `machine`'s state and handoff-request verdict.
  private func observation(_ machine: AgentInputStateMachine) -> RotationObservation {
    let terminal = TerminalModeTracker().feeding(Data("\u{1B}[?2004h› ".utf8), at: Date(timeIntervalSince1970: 0))
    let verdict = machine.injectionVerdict(
      for: .handoffRequest, now: Date(timeIntervalSince1970: 1_791_481_700),
      context: VerdictContext(writeGate: .allowed, terminal: terminal, isRotationHold: true))
    let reading = RotationPaneReading(
      agent: agent, provider: .codex, state: machine.state, holds: verdict.holds,
      reading: ContextReadingFold(provider: .codex).reading, lastCleanTurnEndAt: machine.lastCleanTurnEndAt,
      isTurnOpen: machine.isTurnOpen, dependents: machine.dependents)
    return RotationObservationMaker.observation(
      reading, work: .none, protectedOperations: [], owner: nil, settings: RotationTrigger(), isOptedOut: false)
  }

  /// The wait's answer within 2 s; nil when it had none by then (it is cancelled).
  private func value(of wait: Task<SessionRotation.TurnEnd, Error>) async -> SessionRotation.TurnEnd? {
    let deadline = Task {
      try await Task.sleep(nanoseconds: 2_000_000_000)
      wait.cancel()
    }
    defer { deadline.cancel() }
    return try? await wait.value
  }
}

// MARK: review-cxw L3 — whole replies are held only where the capture reads them

extension CodexRotationTurnTests {
  private static let fourMegabytes = String(repeating: "y", count: 4 * 1024 * 1024)

  private func endedEntry(_ history: RotationTurnHistory, at index: Int) -> (reply: String?, isWhole: Bool)? {
    guard case .ended(let end) = history.entries[index] else { return nil }
    let (reply, isWhole) = (end.text, end.isWhole)
    return (reply, isWhole)
  }

  /// ⟲ 64 turns of 4 MB replies: the history keeps the newest two whole (its budget) and a 4 KB head of
  /// the other 62 — never 64 whole replies.
  func testTheTurnHistoryKeepsOnlyTheNewestWholeRepliesAndAHeadOfTheRest() {
    let ends = (0..<RotationTurnHistory.limit).map { index in
      PaneSignalEvent.signal(
        AgentSignal(
          generation: 2, at: Date(timeIntervalSince1970: Double(index)),
          kind: .turnEnded(
            TurnEnd(turnID: "t\(index)", replyHead: Self.fourMegabytes, replyLength: Self.fourMegabytes.utf8.count))))
    }

    let history = RotationTurnHistory().adding(ends)

    let held = history.entries.compactMap { entry -> Int? in
      guard case .ended(let end) = entry, let reply = end.text else { return nil }
      return reply.utf8.count
    }
    XCTAssertEqual(held.count, RotationTurnHistory.limit)
    XCTAssertLessThanOrEqual(
      held.reduce(0, +), RotationTurnHistory.wholeReplyBudget + RotationTurnHistory.limit * TurnEnd.heldReplyBytes)
    XCTAssertEqual(held.last, Self.fourMegabytes.utf8.count, "the newest reply is whole")
    XCTAssertEqual(endedEntry(history, at: 0)?.isWhole, false, "an old reply reads as partial")
    XCTAssertEqual(endedEntry(history, at: 0)?.reply?.utf8.count, TurnEnd.heldReplyBytes)
  }

  /// ⟲ The capture still gets a handoff of about 4 KB whole, after six other whole-reply turns went through.
  func testTheCaptureStillGetsTheWholeReplyAfterManyLargeTurns() async throws {
    let handoff = "Goal: ship it.\n" + String(repeating: "Done: one more step.\n", count: 200) + "STATUS: working"
    let reply = "\(RotationTemplates.handoffBegin(nonce))\n\(handoff)\n\(RotationTemplates.handoffEnd(nonce))"
    let watch = RotationTurnWatch()
    for index in 0..<6 {
      watch.feed(
        events(taskStarted("4\(index).1")) + events(taskComplete(Self.fourMegabytes, "4\(index).2")), of: agent)
    }
    watch.feed(
      events(taskStarted("48.323")) + events(userMessage(request, "48.416")) + events(taskComplete(reply, "59.298")),
      of: agent)

    let end = await value(of: Task { [agent, nonce] in try await watch.turnEnd(of: agent, .promptHolding(nonce)) })

    guard case .finished(let text)? = end else { return XCTFail("no whole reply: \(String(describing: end))") }
    XCTAssertEqual(HandoffCapture.extract(from: text, nonce: nonce)?.text, handoff)
  }

  /// ⟲ A waiter that asks late, after two later 4 MB Codex turns pushed the handoff's end past the budget:
  /// the cut head is never taken as the handoff. Codex has no transcript turn, so the capture gets nothing.
  func testACutReplyIsNeverTheHandoffForALateWaiter() async throws {
    let handoff = "Goal: ship it.\n" + String(repeating: "Done: one more step.\n", count: 200) + "STATUS: working"
    let reply = "\(RotationTemplates.handoffBegin(nonce))\n\(handoff)\n\(RotationTemplates.handoffEnd(nonce))"
    XCTAssertGreaterThan(reply.utf8.count, TurnEnd.heldReplyBytes)
    let watch = RotationTurnWatch()
    watch.feed(
      events(taskStarted("48.323")) + events(userMessage(request, "48.416")) + events(taskComplete(reply, "59.298")),
      of: agent)
    for second in ["59.5", "59.7"] {
      watch.feed(events(taskStarted(second)) + events(taskComplete(Self.fourMegabytes, second)), of: agent)
    }

    let end = await value(of: Task { [agent, nonce] in try await watch.turnEnd(of: agent, .promptHolding(nonce)) })

    XCTAssertNil(end, "a cut reply must never come back as the handoff: \(String(describing: end))")
  }
}
