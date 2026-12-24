import AgentStateCore
import Foundation

/// What the delivery loop does next for one recipient.
public enum DeliveryStep: Sendable, Equatable {
  /// Nothing waits.
  case idle
  /// A message is being typed; its outcome is pending. One in flight per recipient.
  case inFlight(LedgerMessage)
  /// The next message waits, and why (the `✉` badge's hover).
  case wait(LedgerMessage, DeliveryHold)
  /// Type this attempt now.
  case type(MessageAttempt)
}

/// Picks a recipient's next delivery (plan §3.9, S2 #5). Pure: the state, the pane's status and the time
/// in; a step out.
///
/// - FIFO: the oldest waiting message goes first; Deliver Now takes the one Chase picked.
/// - One in flight per recipient: nothing new while a message is being typed.
/// - Each attempt is stamped with the recipient's active generation now (I3), so after a cutover the
///   waiting messages go to the successor; with no live pane, messages wait.
/// - Only a pane whose verdict is `ready` gets a write; a Codex pane never before its first finished
///   turn (I25), and no pane after `messageTurnsInARow` message turns in a row unless Chase said Deliver
///   Now (A13).
/// - Delivered, not-confirmed and closed messages are never picked: nothing is typed twice on its own.
/// - Every attempt carries a fresh body nonce (`nonce`; tests pass their own).
public enum DeliveryPlanner {
  public static func next(
    for status: RecipientStatus, in state: MessageLedgerState, now: Date, limits: MessageLimits = .standard,
    deliverNow: UUID? = nil, nonce: BodyNonce = .fresh()
  ) -> DeliveryStep {
    let messages = state.messages(to: status.agent)
    if let typing = messages.first(where: { $0.state == .typing }) { return .inFlight(typing) }
    let waiting = messages.filter { $0.state == .queued && $0.message.expiresAt > now }
    let picked = deliverNow.flatMap { id in waiting.first { $0.id == id } }
    guard let message = picked ?? waiting.first else { return .idle }
    guard let generation = status.activeGeneration else { return .wait(message, .notRunning) }
    // Past a won cutover the shown pane may still be the predecessor's until adopt: it waits (A3).
    if let floor = state.floor(of: status.agent), generation < floor { return .wait(message, .rotationInProgress) }
    if status.provider == .codex, !status.hasFinishedFirstTurn {
      // The owner's draft is the wait that stands when the verdict says so (#63): words only, it waits either way.
      return .wait(message, status.readiness == .hold(.userTyping) ? .userTyping : .waitingForFirstTurn)
    }
    let streak = state.turns(of: status.agent).streak
    if picked == nil, streak >= limits.messageTurnsInARow { return .wait(message, .messageTurnsInARow(streak)) }
    if case .hold(let reason) = status.readiness { return .wait(message, reason) }
    let recipient = AgentRef(agentID: status.agent, generation: generation)
    return .type(MessageAttempt(message: message, into: recipient, bodyNonce: nonce))
  }
}
