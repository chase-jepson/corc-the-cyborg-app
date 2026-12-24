import AgentStateCore
import Foundation
import SessionAllocation
import XCTest

@testable import SessionPaneCore

/// F1 #2 — `↻ N` beside a rotated agent's name comes from its journal lineage (core-three §4).
final class AgentTakeoversTests: XCTestCase {
  private func generation(_ value: UInt64) -> Generation { Generation(rawValue: value)! }

  private func started(_ value: UInt64, _ reason: GenerationReason) -> LineageEvent {
    LineageEvent(
      at: Date(timeIntervalSince1970: 1_000_000 + Double(value)),
      change: .generationStarted(
        GenerationStart(
          generation: generation(value), reason: reason, account: .claudePersonal, model: "opus", conversation: nil)))
  }

  private func cutover(_ from: UInt64, _ to: UInt64) -> LineageEvent {
    LineageEvent(
      at: Date(timeIntervalSince1970: 1_000_100 + Double(to)),
      change: .cutoverWon(from: generation(from), to: generation(to), conversation: ConversationID("conversation-\(to)")!))
  }

  private func rolledBack(_ from: UInt64, _ successor: UInt64) -> LineageEvent {
    LineageEvent(
      at: Date(timeIntervalSince1970: 1_000_200 + Double(successor)),
      change: .rolledBack(from: generation(from), successor: generation(successor), reason: "no handoff in 10 min"))
  }

  private func count(_ events: [LineageEvent]) throws -> Int {
    AgentTakeovers.count(in: try events.reduce(AgentLineage.empty) { try $0.applying($1) })
  }

  /// ⟲ Only a won cutover counts: a successor in flight or rolled back does not, nor does a relaunch;
  /// a rotation and a failover each count, also once a later relaunch superseded them.
  func testOnlyAWonCutoverCountsAsATakeover() throws {
    var events = [started(1, .launch)]
    XCTAssertEqual(try count(events), 0)
    events.append(started(2, .rotation))
    XCTAssertEqual(try count(events), 0, "a successor before its cutover")
    events.append(cutover(1, 2))
    XCTAssertEqual(try count(events), 1)
    events += [started(3, .rotation), rolledBack(2, 3)]
    XCTAssertEqual(try count(events), 1, "a rolled-back successor")
    events.append(started(4, .relaunch))
    XCTAssertEqual(try count(events), 1, "a relaunch, which supersedes the rotated generation")
    events += [started(5, .failover), cutover(4, 5)]
    XCTAssertEqual(try count(events), 2, "a failover")
  }
}
