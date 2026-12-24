import Foundation

/// The opaque target a message is delivered to: a recipient role, the generation the sender targeted,
/// and an OPAQUE proof-home label (never a real path — evidence carries labels only, spec line 397).
public struct TargetSessionDescriptor: Sendable, Equatable {
  public let recipientRole: String
  public let recipientGeneration: UInt64
  public let homeLabel: String

  public init(recipientRole: String, recipientGeneration: UInt64, homeLabel: String) {
    self.recipientRole = recipientRole
    self.recipientGeneration = recipientGeneration
    self.homeLabel = homeLabel
  }
}

/// What a live sender writes to its durable outbox (O-1): the envelope verbatim plus the per-delivery
/// `nonce`. The nonce is unique per delivery attempt; the envelope's `messageID`/`idempotencyKey` stay
/// stable across redeliveries so duplicate transport events fold to one logical delivery.
public struct DeliveryPayload: Sendable, Equatable {
  public let envelope: MessageEnvelope
  public let nonce: UUID

  public init(envelope: MessageEnvelope, nonce: UUID) {
    self.envelope = envelope
    self.nonce = nonce
  }
}

/// Whether a transport accepted the payload for delivery. Acceptance is NEVER success — it only lets
/// the state machine advance to `acceptedByTransport`. `unavailable` is an honest prerequisite failure
/// (CLI absent, dead endpoint, login expired) that becomes a `blocked` outcome (O-2), never `rejected`.
public enum TransportAcceptance: Sendable, Equatable {
  case accepted
  case unavailable(reason: String)
}

/// The O-7 two-phase acknowledgement as OBSERVED from the ack drop: the recipient's ack record plus the
/// `received`-marker timestamp and the ack timestamp. Only a record that validates against the delivered
/// nonce + messageID + current generation advances a delivery to acknowledged.
public struct ObservedAck: Sendable, Equatable {
  public let record: AcknowledgementRecord
  public let receivedAt: Date
  public let ackAt: Date

  public init(record: AcknowledgementRecord, receivedAt: Date, ackAt: Date) {
    self.record = record
    self.receivedAt = receivedAt
    self.ackAt = ackAt
  }
}

/// The TYPED outcome an adapter reports. The 5a `DeliveryStateMachine` owns truth — an adapter never
/// claims a live delivery on its own; it reports what it OBSERVED and the driver folds it into the
/// state graph. `acknowledged` is the only outcome that can become a live delivery.
///
/// Two SINKS (keep the eventual fold total — every case routes to exactly one):
///   - state-machine sink: `.acknowledged` → `acknowledge` event; `.acceptedNoAck` →
///     `transportAccepted`/`receiptObserved` (never `acknowledged`); `.held` → `inboxHeld`;
///     `.retryableFailure` → `timedOut`/`RetryableFailure`. These advance the delivery state graph.
///   - cell-verdict sink: `.blocked` → `CellVerdict.blocked` (O-2, an unavailable prerequisite);
///     `.degraded` → NOT-live (spec 394 document fallback / disabled mechanism). These never advance
///     the state graph; they classify the cell.
public enum AdapterOutcome: Sendable, Equatable {
  /// A validated O-7 ack was observed for THIS delivery (nonce + messageID + generation all matched).
  case acknowledged(AcknowledgementRecord, receivedAt: Date, ackAt: Date)
  /// The transport accepted the payload but no validated ack arrived within the deadline. This is
  /// `acceptedByTransport` — NEVER a delivery (spec fault 4).
  case acceptedNoAck(nonce: UUID)
  /// A busy recipient: the message is HELD to be delivered at the next observed safe boundary (O-9).
  case held(reason: String)
  /// The mechanism is unavailable or intentionally degraded (document fallback, missing app-server
  /// method, dead endpoint) — labeled degraded, never a live delivery (spec line 394).
  case degraded(reason: String)
  /// A prerequisite was unavailable (CLI absent, login expired, gate off) → blocked, never failed (O-2).
  case blocked(reason: String)
  /// A typed, honest retry outcome (a bounded-timeout expiry, or a stale Codex `expectedTurnId`) →
  /// `RetryableFailure` in the state machine — NEVER text steered into the wrong turn, never `Refused`.
  case retryableFailure(reason: String)
}

/// The injected transport a recipient adapter drives. The REAL conformer (unit K) wraps the Task-4
/// `PTYSession` / cross-session surface; the offline tests inject a fake so no adapter ever spawns a
/// real CLI under test. This is the seam that keeps units A–I free of any Terminal type.
public protocol RecipientTransport: Sendable {
  /// Deliver the payload to the recipient. Returns whether the transport accepted it (never success).
  func send(_ payload: DeliveryPayload) -> TransportAcceptance
  /// Poll the O-7 ack drop for this logical message until `deadline`. Returns the observed ack or nil.
  func pollAck(messageID: UUID, deadline: Date, now: () -> Date) -> ObservedAck?
  /// Whether the recipient's active BUSY task completed UNCANCELLED (spec 393 DONE marker). The cross-session
  /// busy self-pair (O-9 queue-drain) passes only if the per-cell DONE is present + FRESH — proof the queued
  /// message drained at the next tool-call round without cancelling the pinned task. Idle legs run no busy
  /// task, so the default is `true`.
  func doneMarkerObserved() -> Bool
}

extension RecipientTransport {
  public func doneMarkerObserved() -> Bool { true }
}

/// Validates an observed O-7 ack against the delivery it claims to acknowledge. An ack counts ONLY when
/// it echoes the delivered `nonce`, the logical `messageID`, AND the recipient's current generation.
/// This is the shared guard the concrete adapters reuse — 5c mutation 2 deletes the nonce check here.
enum AckValidation {
  static func isValid(
    _ ack: ObservedAck, forNonce nonce: UUID, messageID: UUID, generation: UInt64
  ) -> Bool {
    // MUTATION POINT (5c-2): the ack must echo the DELIVERED nonce. Dropping this check accepts an ack
    // meant for a different delivery (or a forged one) as this delivery's ack.
    guard ack.record.nonce == nonce else { return false }
    guard ack.record.messageID == messageID else { return false }
    guard ack.record.recipientGeneration == generation else { return false }
    return true
  }
}

/// A recipient adapter turns a payload + target into a TYPED transport outcome. It performs the
/// send-then-observe-ack choreography for its mechanism; it NEVER advances the delivery state itself.
public protocol RecipientAdapter: Sendable {
  var mechanism: DeliveryMechanism { get }
  func deliver(
    _ payload: DeliveryPayload, to target: TargetSessionDescriptor,
    deadline: Date, now: @escaping () -> Date
  ) -> AdapterOutcome
}

extension RecipientAdapter {
  /// The shared send → observe-ack path used by the transport-backed adapters (cross-session,
  /// app-server). Returns `.blocked` if the transport is unavailable, `.acknowledged` on a validated
  /// O-7 ack, and `.acceptedNoAck` when the transport accepted but no valid ack arrived by the deadline.
  func sendAndObserve(
    _ payload: DeliveryPayload, to target: TargetSessionDescriptor,
    over transport: RecipientTransport, deadline: Date, now: @escaping () -> Date
  ) -> AdapterOutcome {
    switch transport.send(payload) {
    case .unavailable(let reason):
      return .blocked(reason: reason)
    case .accepted:
      break
    }
    guard let ack = transport.pollAck(messageID: payload.envelope.messageID, deadline: deadline, now: now)
    else {
      // MUTATION POINT (5c-1): no validated ack observed → acceptedByTransport, NEVER acknowledged.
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
}

/// Claude same-home direction: official cross-session messaging is the SOLE transport (O-1). The harness
/// suppresses its own routing for these cells; the outbox write proves origination and the expected ack
/// count is exactly one.
public struct ClaudeCrossSessionAdapter: RecipientAdapter {
  public let mechanism: DeliveryMechanism = .providerDirect
  private let transport: RecipientTransport
  /// The (Claude, cross-session) BUSY self-pair (O-8, O-9 queue-drain) requires the DONE marker: the message
  /// is `SendMessage`d while the recipient runs a pinned task, queues, and drains at the recipient's next
  /// tool-call round; a busy pass needs the FRESH per-cell DONE proving the task completed uncancelled. Idle
  /// legs run no busy task, so they do not require it.
  private let requiresDoneMarker: Bool
  /// How often the busy leg re-checks the DONE marker while polling for it (bounded by the ack deadline).
  private let doneMarkerPollInterval: TimeInterval

  public init(
    transport: RecipientTransport, requiresDoneMarker: Bool = false,
    doneMarkerPollInterval: TimeInterval = 0.5
  ) {
    self.transport = transport
    self.requiresDoneMarker = requiresDoneMarker
    self.doneMarkerPollInterval = doneMarkerPollInterval
  }

  public func deliver(
    _ payload: DeliveryPayload, to target: TargetSessionDescriptor,
    deadline: Date, now: @escaping () -> Date
  ) -> AdapterOutcome {
    // Idle self-pair legs keep the shared send → observe-ack path unchanged (no busy task).
    guard requiresDoneMarker else {
      return sendAndObserve(payload, to: target, over: transport, deadline: deadline, now: now)
    }
    // BUSY self-pair (O-9 cross-session queue-drain): send makes the recipient busy + `SendMessage`s the
    // peer; the CLI queues the message and drains it at the recipient's next tool-call round.
    switch transport.send(payload) {
    case .unavailable(let reason):
      return .blocked(reason: reason)
    case .accepted:
      break
    }
    // MUTATION POINT (xsession-busy-done): a busy leg passes ONLY if the DONE marker proves the queued
    // message drained WITHOUT cancelling the active task (spec 393). The marker is POLLED to `deadline`
    // (mirrors the codex/prompt-boundary busy fix): the recipient writes DONE as its final step after
    // draining the message, so a one-shot check races it. Bounded by `deadline` — never hangs. Dropping the
    // guard is the spec-393 false pass (a busy cell acknowledged with no proof its work survived the drain).
    if !awaitDoneMarker(until: deadline, now: now) {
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

  /// Poll the transport's DONE marker until observed or `deadline` passes (mirrors pollAck's bound and the
  /// codex/prompt-boundary busy adapters). The busy task writes the marker as its FINAL step, so the
  /// observation must WAIT for it — a single check races the recipient. Bounded: it never hangs.
  private func awaitDoneMarker(until deadline: Date, now: () -> Date) -> Bool {
    while true {
      if transport.doneMarkerObserved() { return true }
      if now() >= deadline { return false }
      Thread.sleep(forTimeInterval: doneMarkerPollInterval)
    }
  }
}

/// The document fallback (spec line 394): implemented, labeled degraded, PROVEN never to satisfy the
/// live gate. It writes a handoff document but NEVER reports an acknowledged live delivery — a handoff
/// is not delivery. 5c mutation 3 makes it claim a live delivery; the degraded-honesty test then fails.
public struct DocumentFallbackAdapter: RecipientAdapter {
  public let mechanism: DeliveryMechanism = .documentFallback
  private let transport: RecipientTransport

  public init(transport: RecipientTransport) {
    self.transport = transport
  }

  public func deliver(
    _ payload: DeliveryPayload, to target: TargetSessionDescriptor,
    deadline: Date, now: @escaping () -> Date
  ) -> AdapterOutcome {
    // MUTATION POINT (5c-3): the document fallback is degraded by construction — it records a handoff
    // artifact but is NEVER a live delivery, regardless of what the transport reports.
    _ = transport.send(payload)
    return .degraded(reason: "document fallback: handoff written, not a live delivery")
  }
}
