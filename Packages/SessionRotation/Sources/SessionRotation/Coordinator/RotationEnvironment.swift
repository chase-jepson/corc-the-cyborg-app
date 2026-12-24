import AgentStateCore
import Foundation

/// What one agent's coordinator reaches for. I1a builds one per agent; F3 and I1c supply the live
/// conformers.
public struct RotationEnvironment: Sendable {
  /// The agent's lineage journal: the truth for the active generation and the cutover CAS (§3.2).
  /// Its calls block on disk; the coordinator is its own actor, never the main actor. One journal per
  /// agent per process (open it through `AgentDataLayout.openAgentJournal`).
  public let store: LineageStore
  public let arbiter: AgentAutomationArbiter
  public let control: any RotationSessionControl
  public let launcher: any SuccessorLauncher
  public let turnEnds: any TurnEndSource
  public let archive: any HandoffArchive
  public let collector: any HandoffInputCollector
  public let messages: any RotationMessages
  public let clock: any RotationClock
  /// A fresh nonce for each handoff request and each readiness check.
  public let makeNonce: @Sendable () -> String
  /// Called with every status change (banners, the chip).
  public let onStatus: @Sendable (RotationStatus) -> Void

  public init(
    store: LineageStore,
    arbiter: AgentAutomationArbiter,
    control: any RotationSessionControl,
    launcher: any SuccessorLauncher,
    turnEnds: any TurnEndSource,
    archive: any HandoffArchive,
    collector: any HandoffInputCollector,
    messages: any RotationMessages,
    clock: any RotationClock = SystemRotationClock(),
    makeNonce: @escaping @Sendable () -> String = RotationEnvironment.randomNonce,
    onStatus: @escaping @Sendable (RotationStatus) -> Void = { _ in }
  ) {
    self.store = store
    self.arbiter = arbiter
    self.control = control
    self.launcher = launcher
    self.turnEnds = turnEnds
    self.archive = archive
    self.collector = collector
    self.messages = messages
    self.clock = clock
    self.makeNonce = makeNonce
    self.onStatus = onStatus
  }

  /// 16 uppercase hex characters (64 random bits).
  public static func randomNonce() -> String {
    String(format: "%016llX", UInt64.random(in: .min ... .max))
  }
}

/// What an agent's pane did: in the predecessor it may stop a running rotation (A9); in a successor
/// it drops a held Continue.
public enum AgentActivity: Sendable, Equatable {
  /// A key, paste or drop in its pane (A10).
  case userInput
  /// A turn started (`UserPromptSubmit`, a queued prompt, Codex `task_started`), with the recorded
  /// prompt text when the source has it.
  case turnStarted(prompt: String?)
  /// Codex started a turn on its own, with no input: a goal continuation (C0b2 R5).
  case turnStartedOnItsOwn
  /// Claude started a turn on its own, with no input: a background task finished (V1h V2), or a record says a
  /// turn that looked typed was Claude's — a cron or `/loop` fire, an auto-continuation (V1j delta 1).
  case backgroundTaskTurnStarted
  /// One of the above, read from a record in the CLI's own file, with that record's time. A transcript
  /// tail can lag past its turn's end and the quiet window, so a record can arrive after a rotation began
  /// that it is older than: a running rotation ignores one from before its start (review-cl1b LOW-2).
  indirect case recorded(AgentActivity, at: Date)
}
