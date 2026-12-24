import AgentStateCore
import Foundation
import SessionPaneCore

/// A rotation's or failover's next generation while nobody sees it (core-three §3.8, A6): a real pane
/// that runs its kickoff until the cutover, then takes its predecessor's cell.
public struct StagedSuccessor: Sendable, Equatable {
  /// What the launcher records for it at adopt (`SuccessorAdoption.record`): its pane, generation,
  /// account, model and conversation, in the predecessor's project and Own copy.
  public let record: AgentSessionRecord
  public let predecessor: AgentRef
  public let predecessorPaneID: UUID

  public init(record: AgentSessionRecord, predecessor: AgentRef, predecessorPaneID: UUID) {
    self.record = record
    self.predecessor = predecessor
    self.predecessorPaneID = predecessorPaneID
  }

  public var paneID: UUID { record.id }
  /// The successor: the predecessor's agent, the next generation.
  public var agent: AgentRef { record.agent }
  public var projectID: String { record.project.id }
}

/// The one place a hidden successor is hidden (I22). Every agent-pane listing (`AgentPaneCollection`:
/// the grid's `panes(projectID:)`, `allPanes` for the waiting alerts and the attention dots,
/// `activeSessionIDs`) skips a staged pane; the launcher puts it in the tracker, the saved sessions and
/// the name numbers only when it adopts it. A pane is staged BEFORE it is registered, so no listing
/// ever sees it, and leaves staging exactly once — adopted or discarded (`take`).
public final class SuccessorStaging: @unchecked Sendable {
  public enum StageError: Error, Equatable, Sendable {
    /// A second staged pane for one generation, or for one pane id.
    case alreadyStaged(AgentRef)
  }

  private let lock = NSLock()
  private var staged: [UUID: StagedSuccessor] = [:]

  public init() {}

  /// Hides `successor`'s pane from every listing until `take`.
  public func stage(_ successor: StagedSuccessor) throws {
    try lock.withLock {
      guard staged[successor.paneID] == nil, !staged.values.contains(where: { $0.agent == successor.agent }) else {
        throw StageError.alreadyStaged(successor.agent)
      }
      staged[successor.paneID] = successor
    }
  }

  public func isStaged(_ paneID: UUID) -> Bool {
    lock.withLock { staged[paneID] != nil }
  }

  public func successor(_ paneID: UUID) -> StagedSuccessor? {
    lock.withLock { staged[paneID] }
  }

  /// The staged pane that runs exactly `agent` (that generation), if any.
  public func successor(of agent: AgentRef) -> StagedSuccessor? {
    lock.withLock { staged.values.first { $0.agent == agent } }
  }

  public var all: [StagedSuccessor] {
    lock.withLock { Array(staged.values) }
  }

  /// Ends `paneID`'s staging — to adopt it, or to discard it — and returns what it was. nil when it is
  /// not staged (never was, or was taken already): of two callers, exactly one gets it.
  public func take(_ paneID: UUID) -> StagedSuccessor? {
    lock.withLock { staged.removeValue(forKey: paneID) }
  }

  /// `items` without the staged ones.
  public func hiding<Item>(_ items: [Item], paneID: (Item) -> UUID) -> [Item] {
    let hidden = lock.withLock { Set(staged.keys) }
    return items.filter { !hidden.contains(paneID($0)) }
  }
}

/// The launcher's agent panes as every consumer sees them: its registry without the staged successors
/// (I22). The grid, the waiting alerts, the attention dots and the Agents list read only these.
public struct AgentPaneCollection: Sendable {
  public let registry: SessionRegistry
  public let staging: SuccessorStaging

  public init(registry: SessionRegistry, staging: SuccessorStaging) {
    self.registry = registry
    self.staging = staging
  }

  /// This project's shown agent panes (running or exited), oldest launch first.
  public func panes(projectID: String) -> [SessionPane] {
    staging.hiding(registry.panes(projectID: projectID), paneID: \.id)
  }

  /// Every shown agent pane, across all projects.
  public var allPanes: [SessionPane] {
    staging.hiding(registry.activeSessionIDs, paneID: { $0 }).compactMap(registry.pane)
  }

  /// Every shown agent pane's id.
  public var activeSessionIDs: Set<UUID> {
    Set(staging.hiding(registry.activeSessionIDs, paneID: { $0 }))
  }

  /// A shown pane; nil for a staged one.
  public func pane(_ id: UUID) -> SessionPane? {
    staging.isStaged(id) ? nil : registry.pane(id)
  }

  /// A staged successor's hidden pane; nil for any other.
  public func stagedPane(_ id: UUID) -> SessionPane? {
    staging.isStaged(id) ? registry.pane(id) : nil
  }

  /// Shown panes whose process has not exited.
  public var livePaneIDs: Set<UUID> {
    Set(allPanes.filter { $0.activity.snapshot().exit == nil }.map(\.id))
  }
}
