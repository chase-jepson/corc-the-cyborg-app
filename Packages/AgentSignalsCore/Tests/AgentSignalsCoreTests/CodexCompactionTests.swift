import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// C0b2 delta 5 (codex-cli 0.161.0, `codex/c0b2-rollout-turns.jsonl` T5): a manual `/compact` is its own
/// turn — `task_started`, a top-level `compacted`, a `token_count` 3 ms later, then `task_complete` with
/// a null reply and no prompt record. The size after a compaction was never read live, so the reading
/// stays "Compacted" (provisional) until a later turn counts; the compaction turn's own count is not that.
final class CodexCompactionTests: XCTestCase {
  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  /// Session A's records through T5, then `after`, followed as the App follows a rollout.
  private func sessionA(after: [String] = []) throws -> AgentPaneSignals {
    let lines = try C0b2Fixture.records(session: "A", turns: ["launch", "T1", "T2", "T3", "T4", "T5"])
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    let text = lines.map { String(decoding: $0, as: UTF8.self) } + after
    try folder.write("rollout.jsonl", text.joined(separator: "\n") + "\n")
    return AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: .codexPersonal, spoolPath: folder.path("signals.jsonl"),
        launchedAt: Clock.at(0), launchVersion: "0.161.0", expectsStatusLine: false))
      .followingCLIFile(folder.path("rollout.jsonl")) { _ in Clock.at(1) }
      .draining(now: Self.now).signals
  }

  private static let now = SignalTime.isoDate("2026-10-09T00:35:00.000Z")!

  /// ⟲ After the live `/compact` turn the meter shows "Compacted" with the provisional label — the count
  /// Codex wrote inside that turn does not end it — and the pane is at its prompt.
  func testTheCompactionTurnsOwnCountIsNoReading() throws {
    let signals = try sessionA()
    let reading = signals.reading(now: Self.now)
    XCTAssertEqual(reading.reason, "Compacted — the size shows after the next turn.")
    XCTAssertEqual(reading.label, .unavailable)
    XCTAssertTrue(reading.caveats.contains(.provisionalParser), "\(reading.caveats)")
    guard case .atPrompt = signals.machine.state else { return XCTFail("\(signals.machine.state)") }
    XCTAssertEqual(signals.machine.lastTurnEnd?.replyHead, nil, "a compaction turn has no reply")
  }

  /// ⟲ The next turn's own count is the size again: exact, on a checked version (0.161.0).
  func testTheNextTurnsCountIsTheSize() throws {
    let next = [
      #"{"timestamp":"2026-10-09T00:34:40.000Z","type":"event_msg","payload":{"type":"task_started","turn_id":"t7","root_turn_id":"t7","model_context_window":258400}}"#,
      #"{"timestamp":"2026-10-09T00:34:43.000Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"total_tokens":25840},"model_context_window":258400},"rate_limits":null}}"#,
    ]
    let reading = try sessionA(after: next).reading(now: Self.now)
    XCTAssertEqual(reading.usedTokens, 25_840)
    XCTAssertEqual(reading.caveats, [])
    XCTAssertEqual(reading.label, .exact)
    XCTAssertEqual(reading.reason, "From Codex's token count (Codex's own formula).")
  }

  /// A count before the next turn starts — the compaction turn's, or one Codex writes between turns —
  /// still shows nothing.
  func testACountBeforeTheNextTurnStartsShowsNothing() throws {
    let between = [
      #"{"timestamp":"2026-10-09T00:34:30.000Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"total_tokens":25840},"model_context_window":258400},"rate_limits":null}}"#,
    ]
    let reading = try sessionA(after: between).reading(now: Self.now)
    XCTAssertEqual(reading.label, .unavailable)
    XCTAssertTrue(reading.caveats.contains(.provisionalParser))
  }
}
