import AgentStateCore
import Foundation

/// The `HandoffArchive` over the data folder: `agents/<id>/handoffs/<gen>-<time>.md` (0600, written
/// whole, never replaced). The file carries the generation it came from: the predecessor's for a
/// handoff, the successor's for a kickoff.
public struct LayoutHandoffArchive: HandoffArchive {
  public let layout: AgentDataLayout
  private let clock: any RotationClock

  public init(layout: AgentDataLayout, clock: any RotationClock = SystemRotationClock()) {
    self.layout = layout
    self.clock = clock
  }

  /// The write blocks until it is on disk: this runs off the caller's actor.
  @concurrent
  public func save(_ text: String, of agent: AgentRef, kind: HandoffKind) async throws -> URL {
    try layout.writeHandoff(text, agent: agent.agentID, generation: agent.generation, savedAt: clock.now(), kind: kind)
  }
}
