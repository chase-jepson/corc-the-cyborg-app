import AgentStateCore
import Foundation
@testable import OrchestrationCore
import SessionAllocation
import XCTest

/// A conversation found after launch waits for its generation's start to be in the journal
/// (review-i1a LOW-4): bound after the launch record, in the order found, never onto a lineage
/// without its generation.
final class PendingConversationsTests: XCTestCase {
  private let agent = AgentID()

  private func generation(_ raw: UInt64) throws -> Generation {
    try XCTUnwrap(Generation(rawValue: raw))
  }

  private func lineage(through highest: UInt64) throws -> AgentLineage {
    try (1...highest).reduce(AgentLineage.empty) { lineage, raw in
      try lineage.applying(
        LineageEvent(
          at: Date(timeIntervalSince1970: 1_000),
          change: .generationStarted(
            GenerationStart(
              generation: try generation(raw), reason: raw == 1 ? .launch : .relaunch, account: .codexPersonal,
              model: "gpt", conversation: nil))))
    }
  }

  private func conversation(_ raw: String) throws -> ConversationID {
    try XCTUnwrap(ConversationID(raw))
  }

  /// ⟲ A binding that came before its generation's start waits; once the lineage holds that start it is
  /// ready — in the order found — and leaves the queue.
  func testABindingWaitsForItsGenerationsStart() throws {
    var pending = PendingConversations()
    let second = AgentRef(agentID: agent, generation: try generation(2))
    pending.add(try conversation("c-a"), of: second)
    pending.add(try conversation("c-b"), of: second)
    XCTAssertEqual(pending.takeReady(for: agent, in: try lineage(through: 1)), [], "the start isn't in the journal yet")
    XCTAssertEqual(
      pending.takeReady(for: agent, in: try lineage(through: 2)).map(\.conversation),
      [try conversation("c-a"), try conversation("c-b")])
    XCTAssertEqual(pending.takeReady(for: agent, in: try lineage(through: 2)), [], "taken once")
  }

  /// Only the ready ones leave; another agent's bindings are untouched; a drop hands back the rest.
  func testOnlyReadyBindingsLeaveAndADropHandsBackTheRest() throws {
    var pending = PendingConversations()
    let other = AgentID()
    pending.add(try conversation("c-1"), of: AgentRef(agentID: agent, generation: .first))
    pending.add(try conversation("c-3"), of: AgentRef(agentID: agent, generation: try generation(3)))
    pending.add(try conversation("c-x"), of: AgentRef(agentID: other, generation: .first))
    XCTAssertEqual(pending.takeReady(for: agent, in: try lineage(through: 1)).map(\.conversation), [try conversation("c-1")])
    XCTAssertEqual(pending.drop(agent).map(\.conversation), [try conversation("c-3")])
    XCTAssertEqual(pending.drop(agent), [])
    XCTAssertEqual(pending.takeReady(for: other, in: try lineage(through: 1)).map(\.conversation), [try conversation("c-x")])
  }
}
