import AgentStateCore
import CommandOSShell
import Foundation
@testable import OrchestrationCore
import SessionAllocation
import SessionPaneCore
import XCTest

/// Who a relaunch starts (plan §3.2, I1, A23; review-i1a MED-3, MED-5, MED-6): the journal decides
/// between the same agent's next generation and a new agent; an agent already live in this process is
/// never started twice; a lineage that can't be used keeps the agent with reads only.
final class AgentRelaunchPlanTests: XCTestCase {
  private static let project = ProjectContext(name: "demo", url: URL(fileURLWithPath: "/private/tmp/demo"))

  private func generation(_ raw: UInt64) throws -> Generation {
    try XCTUnwrap(Generation(rawValue: raw))
  }

  private func descriptor(generation: Generation = .first, agentID: AgentID? = nil) -> AgentSessionDescriptor {
    AgentSessionDescriptor(
      id: UUID(), subscription: .claudePersonal, model: "opus", project: Self.project, agentID: agentID,
      generation: generation)
  }

  private func lineage(_ starts: [(UInt64, GenerationReason)]) throws -> AgentLineage {
    try starts.reduce(AgentLineage.empty) { lineage, start in
      try lineage.applying(
        LineageEvent(
          at: Date(timeIntervalSince1970: 1_000),
          change: .generationStarted(
            GenerationStart(
              generation: try generation(start.0), reason: start.1, account: .claudePersonal, model: "opus",
              conversation: nil))))
    }
  }

  private func decide(
    _ saved: AgentSessionDescriptor, _ lineage: LineageLoad, live: Set<AgentID> = [], fresh: AgentID = AgentID()
  ) -> AgentRelaunchDecision {
    AgentRelaunchPlan.decide(saved: saved, lineage: lineage, liveAgents: live, newAgentID: fresh)
  }

  // MARK: The journal decides (I1)

  /// ⟲ The active generation's entry starts the same agent's next generation, expecting its history.
  func testRelaunchingTheActiveGenerationStartsTheSameAgentsNextGeneration() throws {
    let agent = AgentID()
    let saved = descriptor(generation: try generation(2), agentID: agent)
    let decision = decide(saved, .loaded(try lineage([(1, .launch), (2, .relaunch)])))
    XCTAssertEqual(decision.identity, .sameAgent(AgentRef(agentID: agent, generation: try generation(3))))
    XCTAssertEqual(decision.identity.reason, .relaunch)
    XCTAssertTrue(decision.expectsHistory)
    XCTAssertEqual(decision.lineage, .usable)
    XCTAssertEqual(decision.savedAgent, saved.agent, "the entry keeps its generation until the record lands")
  }

  /// ⟲ (the reviewer's M23) A retired generation — another generation of its agent is active now —
  /// starts as a NEW agent at generation 1, so the agent never has two live generations (I1).
  func testRelaunchingARetiredGenerationStartsANewAgent() throws {
    let fresh = AgentID()
    let retired = descriptor(generation: .first, agentID: AgentID())
    let decision = decide(retired, .loaded(try lineage([(1, .launch), (2, .relaunch)])), fresh: fresh)
    XCTAssertEqual(decision, AgentRelaunchDecision(
      identity: .newAgent(AgentRef(agentID: fresh, generation: .first)), expectsHistory: false, lineage: .usable))
    XCTAssertEqual(decision.identity.reason, .launch)
  }

  /// An entry whose own start never reached the journal is not the active generation either: a new
  /// agent, never a generation that would supersede one the journal says is active.
  func testAnEntryTheJournalDoesNotKnowStartsANewAgent() throws {
    let fresh = AgentID()
    let ahead = descriptor(generation: try generation(3), agentID: AgentID())
    let decision = decide(ahead, .loaded(try lineage([(1, .launch), (2, .relaunch)])), fresh: fresh)
    XCTAssertEqual(decision.identity, .newAgent(AgentRef(agentID: fresh, generation: .first)))
  }

  /// No journal yet: the agent is kept at its next generation, recorded as its first — nothing expected.
  func testWithNoLineageYetTheAgentIsKept() throws {
    let saved = descriptor()
    let decision = decide(saved, .empty)
    XCTAssertEqual(decision.identity, .sameAgent(AgentRef(agentID: saved.agentID, generation: try generation(2))))
    XCTAssertFalse(decision.expectsHistory)
    XCTAssertEqual(decision.lineage, .usable)
  }

  // MARK: A live agent is never started twice (MED-5)

  /// ⟲ An agent a live pane of this process runs — or a relaunch is starting — gets a NEW agent, whatever
  /// its journal says: a missing, corrupt or even agreeing one.
  func testAnAgentAlreadyLiveHereStartsANewAgent() throws {
    let agent = AgentID()
    let fresh = AgentID()
    let saved = descriptor(generation: try generation(2), agentID: agent)
    let newAgent = AgentRelaunchDecision(
      identity: .newAgent(AgentRef(agentID: fresh, generation: .first)), expectsHistory: false, lineage: .usable)
    let agreeing = LineageLoad.loaded(try lineage([(1, .launch), (2, .relaunch)]))
    for load in [agreeing, .empty, .unusable(.missing), .unusable(.other("corrupt"))] {
      XCTAssertEqual(decide(saved, load, live: [agent], fresh: fresh), newAgent, "\(load)")
    }
    XCTAssertEqual(decide(saved, agreeing, live: [AgentID()]).identity.reason, .relaunch, "another agent is live")
  }

  /// ⟲ Two relaunches of one agent's entries: while the first is starting, the second decides a NEW
  /// agent; once the first is released, a decision sees only what it is told is live.
  func testAnAgentARelaunchIsStartingIsNotStartedTwice() throws {
    let agent = AgentID()
    let saved = descriptor(generation: .first, agentID: agent)
    let claims = AgentLaunchClaims()
    let decide = { (fresh: AgentID) in
      claims.claim { launching in
        AgentRelaunchPlan.decide(saved: saved, lineage: .unusable(.missing), liveAgents: launching, newAgentID: fresh)
      }
    }
    let first = decide(AgentID())
    XCTAssertEqual(first.identity.agent.agentID, agent)
    let fresh = AgentID()
    XCTAssertEqual(decide(fresh).identity, .newAgent(AgentRef(agentID: fresh, generation: .first)))
    claims.release(agent)
    XCTAssertEqual(decide(AgentID()).identity.agent.agentID, agent)
  }

  // MARK: An unusable lineage (A23, MED-6)

  /// ⟲ A journal that can't be used keeps the agent at its next generation — never dropped — with reads
  /// only, and says why.
  func testAnUnusableLineageKeepsTheAgentWithReadsOnly() throws {
    let saved = descriptor(generation: try generation(2))
    let decision = decide(saved, .unusable(.missing))
    XCTAssertEqual(decision.identity, .sameAgent(AgentRef(agentID: saved.agentID, generation: try generation(3))))
    XCTAssertEqual(decision.lineage, .readsOnly(LineageProblem.missing.description))
    XCTAssertFalse(decision.lineage.allowsWrites)
  }

  /// History is expected exactly when the entry is past generation 1 (only a recorded start moves it there).
  func testHistoryIsExpectedPastTheFirstGeneration() throws {
    XCTAssertFalse(AgentRelaunchPlan.expectsHistory(descriptor()))
    XCTAssertTrue(AgentRelaunchPlan.expectsHistory(descriptor(generation: try generation(2))))
  }
}
