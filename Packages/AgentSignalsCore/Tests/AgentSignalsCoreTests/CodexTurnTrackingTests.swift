import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// review-cxw R1–R3, on rollout records in their 0.157.1 shapes: which Codex turns are open, and when a
/// usage limit counts as the ending turn's own. Codex starts a user's turn only when idle — input while
/// busy is a steer (C0b-2) — so a turn that recorded a user prompt, when it ends, ends every older one.
final class CodexTurnTrackingTests: XCTestCase {
  private func rollout(_ lines: [String]) -> AgentInputStateMachine {
    AgentInputStateMachine(subscription: .codexPersonal, generation: 1).applying(lines.compactMap {
      CodexRolloutRecordParser.parse(line: Data($0.utf8)).signal(generation: 1, subscription: .codexPersonal, receivedAt: Clock.at(0))
    })
  }

  private func started(_ id: String, _ time: String) -> String {
    #"{"timestamp":"2026-10-08T17:47:\#(time)Z","type":"event_msg","payload":{"type":"task_started","turn_id":"\#(id)"}}"#
  }

  private func complete(_ id: String, _ time: String) -> String {
    #"{"timestamp":"2026-10-08T17:47:\#(time)Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"\#(id)","last_agent_message":"done"}}"#
  }

  private func aborted(_ id: String, _ time: String) -> String {
    #"{"timestamp":"2026-10-08T17:47:\#(time)Z","type":"event_msg","payload":{"type":"turn_aborted","turn_id":"\#(id)","reason":"interrupted"}}"#
  }

  private func abortedWithoutID(_ time: String) -> String {
    #"{"timestamp":"2026-10-08T17:47:\#(time)Z","type":"event_msg","payload":{"type":"turn_aborted","reason":"interrupted"}}"#
  }

  private func user(_ time: String) -> String {
    #"{"timestamp":"2026-10-08T17:47:\#(time)Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"go"}]}}"#
  }

  private func limit(_ time: String) -> String {
    #"{"timestamp":"2026-10-08T17:47:\#(time)Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"total_tokens":16707},"model_context_window":258400},"rate_limits":{"primary":{"used_percent":100.0,"window_minutes":10080,"resets_at":1791968433},"secondary":null,"rate_limit_reached_type":"rate_limit_reached","plan_type":"pro"}}}"#
  }

  private func isAllowed(_ machine: AgentInputStateMachine) -> Bool {
    let now = SignalTime.isoDate("2026-10-08T17:47:59.000Z")!
    return WriteKind.allCases.allSatisfy { machine.injectionVerdict(for: $0, now: now, context: openContext()).isAllowed }
  }

  private func isAtPrompt(_ machine: AgentInputStateMachine) -> Bool {
    if case .atPrompt = machine.state { return true }
    return false
  }

  // MARK: R1 — every open turn

  /// ⟲ Probe P4b: a nested turn with its own `task_started` ends while its parent runs — the pane is not
  /// idle. The parent's own `task_complete` releases it.
  func testANestedTurnsEndIsNotIdleWhileItsParentRuns() {
    let nested = [started("parent", "10.000"), user("10.100"), started("child", "11.000"), complete("child", "12.000")]
    let childDone = rollout(nested)
    XCTAssertFalse(isAtPrompt(childDone), "\(childDone.state)")
    XCTAssertFalse(isAllowed(childDone))
    XCTAssertTrue(isAtPrompt(rollout(nested + [complete("parent", "13.000")])))
  }

  /// ⟲ `turn_aborted` closes its turn, but an interrupted turn is no turn end: the pane holds ("may have
  /// been interrupted") until the next clean `task_complete`.
  func testAnAbortedTurnHoldsUntilTheNextCleanEnd() {
    let interrupted = rollout([started("a", "10.000"), user("10.100"), aborted("a", "11.000")])
    XCTAssertEqual(interrupted.state, .unknown(InjectionHold.turnInterrupted.text))
    XCTAssertFalse(isAllowed(interrupted))
    let next = rollout([
      started("a", "10.000"), user("10.100"), aborted("a", "11.000"), started("b", "20.000"), user("20.100"),
      complete("b", "25.000"),
    ])
    XCTAssertTrue(isAtPrompt(next))
  }

  /// ⟲ review-cxr (deaf pane): a `turn_aborted` with no `turn_id` while two turns are open names neither,
  /// so it closes neither. Closing one (the newest, or all) could release the pane at the other's end
  /// while a turn still runs. The pane holds until every listed turn ends, or a user's turn ends them.
  /// With one turn open, the abort is that turn's.
  func testAnAbortWithNoTurnIDClosesNoneOfTwoOpenTurns() {
    let open = [started("parent", "10.000"), user("10.100"), started("child", "11.000"), abortedWithoutID("12.000")]
    let parentDone = rollout(open + [complete("parent", "13.000")])
    XCTAssertFalse(isAtPrompt(parentDone), "the abort closed the child, so the parent's end released the pane")
    XCTAssertFalse(isAllowed(parentDone))
    XCTAssertTrue(isAtPrompt(rollout(open + [complete("parent", "13.000"), complete("child", "14.000")])))
    let single = rollout([started("a", "10.000"), user("10.100"), abortedWithoutID("11.000")])
    XCTAssertEqual(single.state, .unknown(InjectionHold.turnInterrupted.text))
  }

  /// Probe P7 stays: an Esc-interrupted turn A whose end was never read, then a user's turn B that ends
  /// cleanly — Codex started B only because A was over.
  func testAUsersTurnEndsEveryOlderTurn() {
    let machine = rollout([started("a", "10.000"), user("10.100"), started("b", "20.000"), user("20.100"), complete("b", "25.000")])
    XCTAssertTrue(isAtPrompt(machine), "\(machine.state)")
  }

  /// Probe P4 stays: a `task_complete` of a turn that never started here, while one runs, holds.
  func testAnUnknownTurnsEndHolds() {
    let machine = rollout([started("parent", "10.000"), user("10.100"), complete("child", "12.000")])
    XCTAssertEqual(machine.state, .unknown("Codex ended a turn other than the one it started."))
  }

  // MARK: R2, R3 — whose limit it is

  /// ⟲ R2, probe P1b: the turn's `task_started` was never read (a rollout followed mid-turn). A limit
  /// before its clean end counts as that turn's own — it stands (fail closed).
  func testALimitInATurnOfUnknownStartStands() {
    guard case .limitBlocked = rollout([limit("12.000"), complete("a", "13.000")]).state else {
      return XCTFail("the limit was cleared by the end of a turn whose start nobody saw")
    }
  }

  /// ⟲ review-cxr P1c: the turn's `task_started` was never read, and the first user message read is a steer
  /// that came after the limit. A user message only bounds the start from above, so the limit stands.
  func testASteerAfterALimitIsNoTurnStart() {
    let machine = rollout([limit("12.000"), user("12.500"), complete("a", "13.000")])
    guard case .limitBlocked = machine.state else {
      return XCTFail("a steer read after the limit stood in for the turn's unread start: \(machine.state)")
    }
  }

  /// ⟲ R3, probe P6: an Esc-interrupted turn A reports a limit; a NEW turn B, started after it, ends
  /// cleanly — the limit was A's, so B's end clears it. P1 (the limit in the ending turn itself) stands.
  func testALimitOfAnEarlierTurnClearsAtTheNextTurnsEnd() {
    let p6 = rollout([
      started("a", "10.000"), user("10.100"), limit("12.000"), started("b", "20.000"), user("20.100"),
      complete("b", "25.000"),
    ])
    XCTAssertTrue(isAtPrompt(p6), "\(p6.state)")
    guard case .limitBlocked = rollout([started("a", "10.000"), user("10.100"), limit("12.000"), complete("a", "13.000")]).state
    else { return XCTFail("P1: the turn's own limit was cleared") }
  }

  /// ⟲ lane-cx5 residual: a rollout is one ordered file, so whose limit it is goes by arrival, not by stamp.
  /// A limit read before turn B's start, stamped in the same millisecond, is the earlier turn's: B's clean
  /// end clears it. One read after B's start, in that same millisecond, is B's own: it stands.
  func testALimitStampedAsTheNextTurnStartsGoesByArrival() {
    let before = rollout([
      started("a", "10.000"), user("10.100"), limit("12.000"), started("b", "12.000"), user("12.100"),
      complete("b", "25.000"),
    ])
    XCTAssertTrue(isAtPrompt(before), "\(before.state)")
    let after = rollout([started("b", "12.000"), limit("12.000"), user("12.100"), complete("b", "25.000")])
    guard case .limitBlocked = after.state else { return XCTFail("the turn's own limit was cleared: \(after.state)") }
  }

  /// ⟲ The limit read last decides: one before turn B and another during B leave B's end limit-blocked.
  func testALimitDuringTheTurnStandsThoughAnEarlierOneCameBeforeIt() {
    let machine = rollout([
      started("a", "10.000"), user("10.100"), limit("12.000"), complete("a", "13.000"), started("b", "20.000"),
      user("20.100"), limit("21.000"), complete("b", "25.000"),
    ])
    guard case .limitBlocked = machine.state else { return XCTFail("B's own limit was cleared: \(machine.state)") }
  }
}
