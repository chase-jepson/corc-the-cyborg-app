import Foundation
import SessionAllocation

/// What one drain of a pane's sources found, in order (core-three I1b #1). The App's signals service
/// hands these to the services that act on them: F2 (recorded prompts), F3 (turns, readings), F4
/// (limit signals).
public enum PaneSignalEvent: Sendable, Equatable {
  /// A lifecycle signal of this generation, as the input state machine applied it.
  case signal(AgentSignal)
  /// A prompt the agent itself recorded.
  case prompt(PanePrompt)
  /// A Claude turn, assembled from the transcript once its `turn_duration` landed.
  case turn(ClaudeTurn)
  /// A Claude `Stop` line whose reply holds a rotation marker, as it was read from the spool: before its turn's
  /// end is confirmed (`ClaudeStopConfirmation`), and whether or not that `Stop` is ever passed on — a later
  /// `Stop` of the same prompt takes a waiting one's place. It ends no turn and moves no state. The rotation's
  /// turn watch reads the reply now and takes it only once that turn has ended (`RotationTurnWatch`).
  case stopReply(TurnEnd, at: Date)
  /// A Claude status-line update (the context source; passive rate limits, PF12).
  case statusLine(StatusLineSample)
  /// The Codex pane now follows another rollout: the owner's `/new`, `/resume` or `/fork` in the same process. What was counted of the thread it left is not this thread's.
  case codexThreadSwitched
  /// The followed Codex file was replaced or truncated at the same path. An old limit wait
  /// cannot use exit evidence from the new contents, even when its turn id repeats.
  case codexRolloutReset
  /// A Codex goal's own turn started (its trigger, its root, or its opening item said so). What was compacted before it was during that goal (Chase's G3 ruling).
  case codexGoalTurnStarted
  /// The watched child process actually exited, after a bounded rollout reconciliation. The
  /// optional turn and filtered lines exist only if this monitor read the same turn through clean EOF;
  /// nil and empty lines report exit without claiming an unresolved limit turn.
  case processExited(CodexProcessExit)

  /// The pane asks its owner something: a permission prompt or an elicitation dialog shows — the pane's own,
  /// a sub-agent's permission prompt, which shows in the same pane, or a Codex approval overlay. That wait alerts whoever started the
  /// turn (review-i1a MED-7), so the App tells the turn ledger the moment this is folded, before it publishes
  /// the pane (N1).
  public var asksOwner: Bool {
    guard case .signal(let signal) = self else { return false }
    switch signal.kind {
    case .permissionRequested, .notice(.permissionPrompt), .notice(.elicitationDialog), .screenDialogShown: return true
    case .subAgent(let subAgent):
      if case .permissionRequested = subAgent.event { return true }
      return false
    default: return false
    }
  }
}

public struct CodexProcessExit: Sendable, Equatable {
  public let pane: UUID
  public let monitorID: UUID
  public let generation: UInt64
  public let subscription: Subscription
  public let at: Date
  public let turnID: String?
  public let limitLines: [String]

  public init(pane: UUID, monitorID: UUID, generation: UInt64, subscription: Subscription, at: Date, turnID: String?, limitLines: [String]) {
    self.pane = pane
    self.monitorID = monitorID
    self.generation = generation
    self.subscription = subscription
    self.at = at
    self.turnID = turnID
    self.limitLines = limitLines
  }
}

/// A prompt the agent recorded (A11): Claude's `UserPromptSubmit`, a Claude transcript user record, a
/// Codex rollout user message. The same prompt can come from two sources; SessionMessaging counts it
/// once.
public struct PanePrompt: Sendable, Equatable {
  public enum Source: Sendable, Equatable {
    case hook
    case transcript
    case rollout
  }

  public let generation: UInt64
  public let at: Date
  /// The Corc ids and nonces in the whole prompt, the pasted body included (`PromptMarkers`).
  public let markers: [String]
  public let promptID: String?
  public let source: Source
  /// The owner's own prompt, proven by the keystroke tap (`OwnerPromptProof`). A transcript record
  /// takes the proof of the `UserPromptSubmit` with the same prompt id; with none, it is not proven.
  public let isOwnerProven: Bool

  public init(
    generation: UInt64, at: Date, markers: [String], promptID: String?, source: Source, isOwnerProven: Bool
  ) {
    self.generation = generation
    self.at = at
    self.markers = markers
    self.promptID = promptID
    self.source = source
    self.isOwnerProven = isOwnerProven
  }
}
