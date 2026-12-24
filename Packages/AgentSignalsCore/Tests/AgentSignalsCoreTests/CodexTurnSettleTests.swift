import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// C0b2 delta 1 (codex-cli 0.161.0, `codex/c0b2-rollout-turns.jsonl` G1 → G2): with a goal active, Codex
/// started its next turn on its own 7 ms after `task_complete`. A Codex turn end is not "idle" until it
/// has stood `codexTurnSettleSeconds`: no paste starts before then, and a turn that started meanwhile
/// holds the write.
final class CodexTurnSettleTests: XCTestCase {
  /// A Codex machine fed `lines` as the pane's rollout reader would.
  private func machine(_ lines: [Data]) -> AgentInputStateMachine {
    let signals = lines.compactMap { line in
      CodexRolloutRecordParser.parse(line: line).signal(generation: 1, subscription: .codexPersonal, receivedAt: Clock.at(0))
    }
    return AgentInputStateMachine(subscription: .codexPersonal, generation: 1).applying(signals)
  }

  private func time(_ line: Data) throws -> Date {
    try XCTUnwrap(CodexRolloutRecordParser.parse(line: line).at)
  }

  /// G1's records, and G2's `task_started` (7 ms after G1's `task_complete`).
  private func goal() throws -> (g1: [Data], g1End: Date, g2Start: Data) {
    let g1 = try C0b2Fixture.records(session: "G", turns: ["launch", "G1"])
    let g2Start = try XCTUnwrap(try C0b2Fixture.records(session: "G", turns: ["G2"]).first)
    return (g1, try time(try XCTUnwrap(g1.last)), g2Start)
  }

  /// ⟲ The live gap: right after G1's end, every write kind holds for the settle window (before the paste
  /// only: the guards after it check that no signal came since). G2's `task_started` lands 7 ms in; read
  /// after the window, it holds as work.
  func testTheLiveGoalGapHoldsTheWriteAndTheContinuationShows() throws {
    let (g1, end, g2Start) = try goal()
    XCTAssertEqual(try time(g2Start).timeIntervalSince(end), 0.007, accuracy: 0.0005)
    let ended = machine(g1)
    for kind in WriteKind.withNoLimitStanding {
      let soon = ended.injectionVerdict(for: kind, now: end.addingTimeInterval(0.003), context: openContext())
      XCTAssertEqual(soon.holds, [.turnSettling], "\(kind)")
      let afterPaste = ended.injectionVerdict(
        for: kind, checkpoint: .beforeEnter, now: end.addingTimeInterval(0.003), context: openContext())
      XCTAssertTrue(afterPaste.isAllowed, "\(kind): \(afterPaste.reason)")
    }
    let window = AgentInputStateMachine.codexTurnSettleSeconds
    XCTAssertTrue(ended.injectionVerdict(for: .message, now: end.addingTimeInterval(window), context: openContext()).isAllowed)
    let continued = machine(g1 + [g2Start])
    XCTAssertEqual(
      continued.injectionVerdict(for: .message, now: end.addingTimeInterval(window), context: openContext()).holds,
      [.agentWorking])
  }

  /// ⟲ `turnSettle`: running during G1 and G2, settling right after G1's end, settled once the window
  /// has passed.
  func testTheTurnSettlesOnlyAfterTheWindow() throws {
    let (g1, end, g2Start) = try goal()
    XCTAssertEqual(machine(Array(g1.dropLast())).turnSettle(now: end), .turnRunning)
    guard case .settling(let remaining) = machine(g1).turnSettle(now: end.addingTimeInterval(0.1)) else {
      return XCTFail("\(machine(g1).turnSettle(now: end.addingTimeInterval(0.1)))")
    }
    XCTAssertEqual(remaining, AgentInputStateMachine.codexTurnSettleSeconds - 0.1, accuracy: 0.0001)
    XCTAssertEqual(machine(g1).turnSettle(now: end.addingTimeInterval(AgentInputStateMachine.codexTurnSettleSeconds)), .settled)
    XCTAssertEqual(machine(g1 + [g2Start]).turnSettle(now: end.addingTimeInterval(5)), .turnRunning)
  }

  /// Claude starts a turn only from a prompt: its turn end is settled at once, and no write waits on it.
  func testAClaudeTurnEndIsSettledAtOnce() {
    let claude = AgentInputStateMachine.claudeAtPrompt()
    XCTAssertEqual(claude.turnSettle(now: Clock.at(5.01)), .settled)
    XCTAssertTrue(claude.injectionVerdict(for: .message, now: Clock.at(5.01), context: openContext()).isAllowed)
  }
}
