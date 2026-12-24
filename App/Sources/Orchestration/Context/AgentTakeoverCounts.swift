import AgentStateCore
import Foundation
import Observation
import SessionPaneCore

/// `↻ N` for each agent on screen (core-three §4): how many times a fresh session took it over, from the
/// lineage the automation registry last loaded or recorded (`AgentTakeovers`). Read-only: it never opens
/// or reads a journal itself, so it can't race a launch record.
@MainActor
@Observable
final class AgentTakeoverCounts {
  /// How often a grid reads the counts again: a cutover shows within this.
  static let refreshInterval = Duration.seconds(2)

  private(set) var counts: [AgentID: Int] = [:]

  /// The count for `pane`'s agent; 0 for a shell, an agent that never rotated, or one not loaded yet.
  func count(pane: UUID, automation: AgentAutomationController?) -> Int {
    automation?.hub.agent(ofPane: pane).flatMap { counts[$0.agentID] } ?? 0
  }

  /// Reads the counts of the agents in `panes` once.
  func refresh(panes: [UUID], automation: AgentAutomationController?) async {
    guard let automation, let registry = automation.hub.registry else { return }
    var next: [AgentID: Int] = [:]
    for pane in panes {
      guard let agent = automation.hub.agent(ofPane: pane) else { continue }
      if case .loaded(let lineage)? = await registry.lastLineage(of: agent.agentID) {
        next[agent.agentID] = AgentTakeovers.count(in: lineage)
      }
    }
    if next != counts { counts = next }
  }

  /// Keeps the counts of the agents `panes` lists current until the task is cancelled.
  func follow(panes: @escaping @MainActor () -> [UUID], automation: AgentAutomationController?) async {
    guard automation != nil else { return }
    while !Task.isCancelled {
      await refresh(panes: panes(), automation: automation)
      try? await Task.sleep(for: Self.refreshInterval)
    }
  }
}
