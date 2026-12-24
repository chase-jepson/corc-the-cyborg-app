import AgentStateCore
import Foundation

/// The panes the rotation service watches, tick by tick (core-three F3): which went since the last tick
/// (their turn history is dropped) and which CLI exited (their turn waits fail at once), each told once.
/// Only live panes are kept, so neither list grows over a long run (review-f3 B7).
public struct WatchedPanes: Sendable, Equatable {
  public struct Pane: Sendable, Equatable {
    public let id: UUID
    public let agent: AgentRef
    public let hasExited: Bool

    public init(id: UUID, agent: AgentRef, hasExited: Bool) {
      self.id = id
      self.agent = agent
      self.hasExited = hasExited
    }
  }

  public struct Changes: Sendable, Equatable {
    /// Generations whose pane is gone since the last tick.
    public let gone: [AgentRef]
    /// Generations whose CLI exited since the last tick.
    public let exited: [AgentRef]
  }

  private var agents: [UUID: AgentRef] = [:]
  private var exitedAgents: Set<AgentRef> = []

  public init() {}

  /// The exited generations still kept: only those whose pane is still listed.
  public var exited: Set<AgentRef> { exitedAgents }

  /// This tick's panes.
  public mutating func update(_ panes: [Pane]) -> Changes {
    let ids = Set(panes.map(\.id))
    let gone = agents.filter { !ids.contains($0.key) }.map(\.value)
    agents = Dictionary(panes.map { ($0.id, $0.agent) }, uniquingKeysWith: { _, last in last })
    exitedAgents.formIntersection(panes.map(\.agent))
    var exited: [AgentRef] = []
    for pane in panes where pane.hasExited && exitedAgents.insert(pane.agent).inserted {
      exited.append(pane.agent)
    }
    return Changes(gone: gone, exited: exited)
  }
}
