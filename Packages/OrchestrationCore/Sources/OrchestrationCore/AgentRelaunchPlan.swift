import AgentStateCore
import Foundation
import SessionPaneCore

/// The agent and generation a relaunch starts, and why (plan §3.2, I1).
public enum AgentRelaunchIdentity: Sendable, Equatable {
  /// The same agent's next generation: reason `relaunch`, resuming its conversation.
  case sameAgent(AgentRef)
  /// A new agent at generation 1, reason `launch`: a retired generation started again, or an agent
  /// that already runs in this process.
  case newAgent(AgentRef)

  public var agent: AgentRef {
    switch self {
    case .sameAgent(let agent), .newAgent(let agent): agent
    }
  }

  public var reason: GenerationReason {
    switch self {
    case .sameAgent: .relaunch
    case .newAgent: .launch
    }
  }
}

/// Who a relaunch of a saved entry is, and what its automation may do.
public struct AgentRelaunchDecision: Sendable, Equatable {
  public let identity: AgentRelaunchIdentity
  /// The agent's journal holds its earlier generations, so an empty one was lost (A23).
  public let expectsHistory: Bool
  public let lineage: AgentLineageUse
  /// What the saved entry names until the launch record lands (review-i1a LOW-1): the entry's own agent
  /// and generation for the same agent; the new agent itself.
  public let savedAgent: AgentRef

  /// `savedAgent` nil: the identity's agent.
  public init(
    identity: AgentRelaunchIdentity, expectsHistory: Bool, lineage: AgentLineageUse, savedAgent: AgentRef? = nil
  ) {
    self.identity = identity
    self.expectsHistory = expectsHistory
    self.lineage = lineage
    self.savedAgent = savedAgent ?? identity.agent
  }
}

/// The lineage → identity step of every relaunch (plan §3.2, I1, A23; review-i1a MED-3, MED-5, MED-6) —
/// the one place it is decided. The App reads the agent's lineage and the agents its live panes run,
/// then launches what this returns.
public enum AgentRelaunchPlan {
  /// Whether `saved`'s lineage read expects history. An entry moves past generation 1 only once a
  /// generation's start is in its journal (review-i1a LOW-1), so an empty journal then was lost.
  public static func expectsHistory(_ saved: AgentSessionDescriptor) -> Bool {
    saved.generation > .first
  }

  /// What relaunching `saved` starts:
  /// - an agent a live pane of this process already runs, or one a relaunch is starting (`liveAgents`)
  ///   → a NEW agent named `newAgentID`, whatever the journal says: one agent never has two live
  ///   generations (I1, MED-5);
  /// - a lineage whose active generation is another than the entry's (a rotation, a failover or a later
  ///   relaunch took over, or the entry's own start never reached the journal) → a new agent;
  /// - the active generation's entry → the same agent's next generation;
  /// - no lineage yet → the same agent's next generation, recorded as its first;
  /// - a lineage that can't be used → the agent is kept at its next generation with reads only (A23,
  ///   MED-6): the journal can't say another generation runs, and it is never dropped.
  public static func decide(
    saved: AgentSessionDescriptor, lineage: LineageLoad, liveAgents: Set<AgentID>, newAgentID: AgentID
  ) -> AgentRelaunchDecision {
    let newAgent = AgentRelaunchDecision(
      identity: .newAgent(AgentRef(agentID: newAgentID, generation: .first)), expectsHistory: false, lineage: .usable)
    guard !liveAgents.contains(saved.agentID) else { return newAgent }
    let highest: Generation
    let expectsHistory: Bool
    let use: AgentLineageUse
    switch lineage {
    case .loaded(let loaded):
      guard loaded.activeGeneration == saved.generation else { return newAgent }
      let recorded = loaded.highestGeneration ?? saved.generation
      (highest, expectsHistory, use) = (max(recorded, saved.generation), true, .usable)
    case .empty:
      (highest, expectsHistory, use) = (saved.generation, false, .usable)
    case .unusable(let problem):
      (highest, expectsHistory, use) = (saved.generation, true, .readsOnly(problem.description))
    }
    guard let next = try? highest.next() else { return newAgent }
    return AgentRelaunchDecision(
      identity: .sameAgent(AgentRef(agentID: saved.agentID, generation: next)), expectsHistory: expectsHistory,
      lineage: use, savedAgent: saved.agent)
  }
}

extension AgentRelaunchDecision {
  /// A new agent's first launch: named by its first pane's id, at generation 1, with nothing to expect
  /// of its journal (plan §3.2).
  public static func firstLaunch(paneID: UUID) -> AgentRelaunchDecision {
    AgentRelaunchDecision(
      identity: .newAgent(AgentRef(agentID: AgentID(paneID), generation: .first)), expectsHistory: false,
      lineage: .usable)
  }
}

/// The agents a relaunch is starting right now (review-i1a MED-5): from its decision until its pane is
/// tracked, an agent is as good as live, so a second relaunch that decides meanwhile makes a new agent.
public final class AgentLaunchClaims: @unchecked Sendable {
  private let lock = NSLock()
  private var claimed: Set<AgentID> = []

  public init() {}

  /// Runs `decide` with the agents being started, under one lock, and holds the agent it returns until
  /// `release`.
  public func claim(_ decide: (Set<AgentID>) -> AgentRelaunchDecision) -> AgentRelaunchDecision {
    lock.withLock {
      let decision = decide(claimed)
      claimed.insert(decision.identity.agent.agentID)
      return decision
    }
  }

  public func release(_ agent: AgentID) {
    _ = lock.withLock { claimed.remove(agent) }
  }
}
