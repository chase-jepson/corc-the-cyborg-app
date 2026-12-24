import Foundation

/// The recipient's turn state at delivery time (O-9). `idle` → a queued `turn/start` at the safe
/// boundary; `active` → a `turn/steer` appended into a KNOWN in-flight turn with its `expectedTurnId`;
/// `busy` → the live busy self-pair: the transport STARTS the pinned multi-step task as the active turn,
/// captures its turn id, then `turn/steer`s the message into it after `injectDelay` (O-9 / spec 393).
public enum CodexTurnDisposition: Sendable, Equatable {
  case idle
  case active(turnId: String)
  case busy(taskPrompt: String, injectDelay: TimeInterval)
}

/// The typed result of an app-server delivery attempt (spec line 390). `staleTurn` is the correctness
/// bit: an `expectedTurnId` that is no longer current must NOT append (the turn moved on) and must NOT
/// fall back to steering text into whatever turn is now active — it is an honest retry signal.
public enum CodexDeliveryResult: Sendable, Equatable {
  case accepted
  case staleTurn
  case unavailable(reason: String)
}

/// The Codex app-server transport the adapter drives — provider-specific by construction (spec line
/// 364). The REAL conformer (unit K) speaks the documented app-server protocol (`turn/steer` /
/// `turn/start`); the offline tests inject a fake so no adapter ever launches a real app-server.
public protocol CodexAppServerTransport: Sendable {
  /// Deliver via `turn/steer` (active turn, with `expectedTurnId`) or `turn/start` (idle, queued).
  func deliver(_ payload: DeliveryPayload, disposition: CodexTurnDisposition) -> CodexDeliveryResult
  /// Poll the O-7 ack drop for this logical message until `deadline`.
  func pollAck(messageID: UUID, deadline: Date, now: () -> Date) -> ObservedAck?
  /// Whether the recipient's active BUSY task completed UNCANCELLED (spec 393 DONE marker). A busy leg
  /// passes only if the DONE marker is present — proof the steer did not cancel the live work. Idle /
  /// active legs run no busy task; the default is `true`.
  func doneMarkerObserved() -> Bool
}

extension CodexAppServerTransport {
  public func doneMarkerObserved() -> Bool { true }
}

/// Codex recipients: the documented app-server. `turn/steer` with a valid `expectedTurnId` appends into
/// an active turn (busy → pass, O-9); `turn/start` queues at the safe boundary when idle. A stale
/// `expectedTurnId` is a typed retry — never text into the wrong turn (spec line 390).
public struct CodexAppServerAdapter: RecipientAdapter {
  public let mechanism: DeliveryMechanism = .providerDirect
  private let transport: CodexAppServerTransport
  private let disposition: CodexTurnDisposition
  /// Busy legs require the DONE marker (spec 393); idle legs run no busy task, so they do not.
  private let requiresDoneMarker: Bool
  /// How often the busy leg re-checks the DONE marker while polling for it (bounded by the ack deadline).
  private let doneMarkerPollInterval: TimeInterval

  public init(
    transport: CodexAppServerTransport, disposition: CodexTurnDisposition,
    requiresDoneMarker: Bool = false, doneMarkerPollInterval: TimeInterval = 0.5
  ) {
    self.transport = transport
    self.disposition = disposition
    self.requiresDoneMarker = requiresDoneMarker
    self.doneMarkerPollInterval = doneMarkerPollInterval
  }

  public func deliver(
    _ payload: DeliveryPayload, to target: TargetSessionDescriptor,
    deadline: Date, now: @escaping () -> Date
  ) -> AdapterOutcome {
    switch transport.deliver(payload, disposition: disposition) {
    case .unavailable(let reason):
      return .blocked(reason: reason)
    case .staleTurn:
      // MUTATION POINT (5c-codex): a stale expectedTurnId is an honest retry. Dropping this arm would
      // let the delivery append text into whatever turn is now active (spec line 390 violation).
      return .retryableFailure(reason: "stale expectedTurnId: turn advanced, retry with the current turn")
    case .accepted:
      break
    }
    // MUTATION POINT (5c-4 codex-busy): a busy leg passes ONLY if the DONE marker proves the active work
    // completed UNCANCELLED. The marker is POLLED to `deadline` (the 2026-08-22 live-canary fix): the
    // pinned task finishes its steps and writes the marker in the SECONDS AFTER the steer, so a one-shot
    // check ~0.4 s after the steer races the recipient and blocks every cell. The poll is bounded by
    // `deadline` (the same ack deadline pollAck uses), so it never hangs. Dropping the guard (a pass
    // without the marker) is the spec-393 false pass; dropping the WAIT is the live-canary bug.
    if requiresDoneMarker && !awaitDoneMarker(until: deadline, now: now) {
      return .retryableFailure(
        reason: "busy task DONE marker not observed — the active work did not complete uncancelled")
    }
    guard let ack = transport.pollAck(messageID: payload.envelope.messageID, deadline: deadline, now: now)
    else {
      return .acceptedNoAck(nonce: payload.nonce)
    }
    guard
      AckValidation.isValid(
        ack, forNonce: payload.nonce, messageID: payload.envelope.messageID,
        generation: target.recipientGeneration)
    else {
      return .acceptedNoAck(nonce: payload.nonce)
    }
    return .acknowledged(ack.record, receivedAt: ack.receivedAt, ackAt: ack.ackAt)
  }

  /// Poll the transport's DONE marker until it is observed or `deadline` passes (mirrors pollAck's bound).
  /// The busy task writes the marker as its FINAL step, seconds after the steer, so the observation must
  /// WAIT for it — a single check races the recipient. Bounded by `deadline`: it never hangs.
  private func awaitDoneMarker(until deadline: Date, now: () -> Date) -> Bool {
    while true {
      if transport.doneMarkerObserved() { return true }
      if now() >= deadline { return false }
      Thread.sleep(forTimeInterval: doneMarkerPollInterval)
    }
  }
}
