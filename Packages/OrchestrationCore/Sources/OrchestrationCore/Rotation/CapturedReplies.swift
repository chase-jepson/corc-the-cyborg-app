import AgentSignalsCore
import AgentStateCore
import Foundation

/// Where the rotation's turn watch gets the whole reply of a Claude `Stop` whose line names a kept one
/// (`ReplyCapture`, R-C1b). Every call reads or removes files: `RotationTurnWatch` makes them on its own queue,
/// never on its caller's thread (the main thread) and never under its lock.
public protocol CapturedReplySource: Sendable {
  /// The kept reply `capture` names for `agent`'s generation, taken: read, then removed, also when it can't be
  /// used. nil when there is none to read.
  func take(_ capture: ReplyCapture.Reference, of agent: AgentRef) -> Data?
  /// `agent`'s pane is gone: what its generation left goes.
  func removeAll(of agent: AgentRef)
  /// At launch: every agent's old leftovers go.
  func removeLeftovers()
}

/// The kept replies under Corc's data folder (`agents/<id>/replies/`, `ReplyCaptureStore`).
public struct LayoutCapturedReplies: CapturedReplySource {
  public let layout: AgentDataLayout

  public init(layout: AgentDataLayout) {
    self.layout = layout
  }

  public func take(_ capture: ReplyCapture.Reference, of agent: AgentRef) -> Data? {
    ReplyCaptureStore(layout: layout, agent: agent.agentID).take(capture.file, generation: agent.generation)
  }

  public func removeAll(of agent: AgentRef) {
    ReplyCaptureStore(layout: layout, agent: agent.agentID).removeAll(of: agent.generation)
  }

  public func removeLeftovers() {
    ReplyCaptureStore.removeLeftovers(in: layout)
  }
}
