import Foundation

/// The delivery lifecycle states (delivery state graph — plan of record ruling O-6, adopted from the
/// provider research doc). `queued` ->
/// `routing` -> `acceptedByTransport` -> `received` -> `acknowledged`, with the honest terminal
/// branches `held`, `refused`, `expired`, `retryableFailure`, and `permanentFailure`.
public enum DeliveryState: String, Codable, Sendable, Equatable {
  case queued
  case routing
  case acceptedByTransport
  case received
  case acknowledged
  case held
  case refused
  case expired
  case retryableFailure
  case permanentFailure
}

/// The CommandOS acknowledgement contract (O-7). A recipient echoes the logical `messageID`, the
/// per-delivery `nonce`, and its own `recipientGeneration`. Only a record that validates against all
/// three advances a delivery to `acknowledged`.
public struct AcknowledgementRecord: Codable, Sendable, Equatable {
  public let messageID: UUID
  public let nonce: UUID
  public let recipientGeneration: UInt64

  public init(messageID: UUID, nonce: UUID, recipientGeneration: UInt64) {
    self.messageID = messageID
    self.nonce = nonce
    self.recipientGeneration = recipientGeneration
  }
}

/// Events fed to the pure state machine. Each delivery attempt carries a unique `nonce`; the
/// `messageID` and `idempotencyKey` from the envelope stay stable across redeliveries.
public enum DeliveryEvent: Sendable, Equatable {
  case route
  case transportAccepted(nonce: UUID)
  case receiptObserved(nonce: UUID)
  case acknowledge(AcknowledgementRecord)
  case inboxHeld
  case inboxRefused
  case timedOut
  case retry
  case recipientRotated(newGeneration: UInt64)
}

/// Side effects the machine emits. `acknowledgedDelivery` is emitted EXACTLY once per logical
/// message — it is the only signal of a completed live delivery. `persistOutbox` is the durable
/// write that lets a crashed sender reload the same logical message.
public enum DeliveryEffect: Sendable, Equatable {
  case persistOutbox(messageID: UUID, idempotencyKey: UUID)
  case acknowledgedDelivery(messageID: UUID)
  case scheduleRetry(messageID: UUID)
}

/// The durable sender outbox (O-1). The sender writes the envelope here on routing; after a sender
/// crash the outbox is the only surviving record, so a restart reloads the SAME logical message
/// instead of losing it or re-issuing a fresh `messageID`.
public struct DurableOutbox: Sendable, Equatable {
  private var envelopes: [UUID: MessageEnvelope]

  public init() {
    envelopes = [:]
  }

  public var count: Int {
    envelopes.count
  }

  public mutating func apply(_ effects: [DeliveryEffect], envelope: MessageEnvelope) {
    for effect in effects {
      if case .persistOutbox(let messageID, _) = effect {
        envelopes[messageID] = envelope
      }
    }
  }

  public func reload(messageID: UUID) -> MessageEnvelope? {
    envelopes[messageID]
  }
}

/// Identifies one exact delivery attempt's acknowledgement, for duplicate-ack folding.
private struct AckKey: Hashable, Sendable {
  let messageID: UUID
  let nonce: UUID
}

/// The pure, immutable delivery state machine (sub-task 5a). `process(_:at:)` takes one event plus a
/// deterministic clock and returns a NEW machine value and the effects to run — it never mutates in
/// place, so crash/restart semantics are reproducible and every guard is mutation-provable.
public struct DeliveryStateMachine: Sendable, Equatable {
  public let envelope: MessageEnvelope
  public private(set) var state: DeliveryState

  private var recipientGeneration: UInt64
  private var deliveredNonces: Set<UUID>
  private var processedAckKeys: Set<AckKey>
  private var acknowledged: Bool
  private var acknowledgedNonce: UUID?

  public init(envelope: MessageEnvelope) {
    self.envelope = envelope
    self.state = .queued
    self.recipientGeneration = envelope.recipientGeneration
    self.deliveredNonces = []
    self.processedAckKeys = []
    self.acknowledged = false
    self.acknowledgedNonce = nil
  }

  /// A live delivery is ONLY a validated acknowledgement. Held, Refused, Expired, and the failure
  /// states are never success.
  public var isLiveDelivered: Bool {
    // MUTATION POINT 6: only `.acknowledged` is a live delivery — Held/Refused/Expired and the
    // failure states are never success.
    state == .acknowledged
  }

  /// The states that absorb every non-acknowledgement event — no later event resurrects them. A
  /// duplicate/redelivery ack still folds against `.acknowledged` (see `acknowledge(_:at:)`); every
  /// other event is a no-op once the machine is terminal.
  private var isTerminal: Bool {
    switch state {
    case .acknowledged, .held, .refused, .expired, .permanentFailure:
      return true
    case .queued, .routing, .acceptedByTransport, .received, .retryableFailure:
      return false
    }
  }

  public func process(_ event: DeliveryEvent, at now: Date) -> Transition {
    switch event {
    case .route:
      return route()
    case .transportAccepted(let nonce):
      return transportAccepted(nonce: nonce)
    case .receiptObserved(let nonce):
      return receiptObserved(nonce: nonce)
    case .acknowledge(let ack):
      return acknowledge(ack, at: now)
    case .inboxHeld:
      return settle(.held)
    case .inboxRefused:
      return settle(.refused)
    case .timedOut:
      return timedOut()
    case .retry:
      return retry()
    case .recipientRotated(let newGeneration):
      return rotate(to: newGeneration)
    }
  }

  public typealias Transition = (machine: DeliveryStateMachine, effects: [DeliveryEffect])

  private func route() -> Transition {
    guard state == .queued else { return (self, []) }
    var next = self
    next.state = .routing
    // MUTATION POINT 7: routing durably persists the envelope to the outbox, so a crashed sender
    // reloads the SAME logical message (same messageID) instead of losing or re-issuing it.
    return (next, [.persistOutbox(messageID: envelope.messageID, idempotencyKey: envelope.idempotencyKey)])
  }

  private func transportAccepted(nonce: UUID) -> Transition {
    // Sanctioned back-edge `.received -> .acceptedByTransport`: a recipient crash before ack means
    // the same logical message is redelivered as a new attempt (fresh nonce) while the prior receipt
    // still stands. The idempotency fold (MUTATION POINT 5) keeps it to one logical delivery.
    guard state == .routing || state == .acceptedByTransport || state == .received else {
      return (self, [])
    }
    var next = self
    next.deliveredNonces.insert(nonce)
    next.state = .acceptedByTransport
    // MUTATION POINT 4: transport acceptance is NOT delivery. It records the attempt and never
    // reports an acknowledgedDelivery — only a validated ack does. Emitting one here would report
    // delivery before acknowledgement (spec fault 4).
    return (next, [])
  }

  private func receiptObserved(nonce: UUID) -> Transition {
    guard state == .acceptedByTransport, deliveredNonces.contains(nonce) else {
      return (self, [])
    }
    var next = self
    next.state = .received
    return (next, [])
  }

  private func acknowledge(_ ack: AcknowledgementRecord, at now: Date) -> Transition {
    // A terminal inbox/expiry/refusal outcome is never reopened by a later ack.
    guard state != .held, state != .refused, state != .expired, state != .permanentFailure else {
      return (self, [])
    }
    // A completed delivery (`.acknowledged`) is never DEMOTED by a replayed ack. The expiry and
    // generation checks therefore run ONLY before acknowledgement; once acknowledged, a replayed,
    // duplicate, or redelivery ack folds through the dedup path below — matching `isTerminal`. This
    // closes two demotions: a replay after expiresAt flipping to Expired, and a replay echoing a
    // bumped generation (post-ack rotation is absorbed, so the machine's generation is frozen)
    // flipping to Refused.
    if state != .acknowledged {
      // MUTATION POINT 3: an acknowledgement after expiresAt is Expired — never re-delivered.
      if let expiresAt = envelope.expiresAt, now > expiresAt {
        var next = self
        next.state = .expired
        return (next, [])
      }
      // MUTATION POINT 2: the ack must echo the CURRENT recipient generation. A stale generation
      // (the recipient rotated) is Refused — a rotated predecessor is never awakened.
      guard ack.recipientGeneration == recipientGeneration else {
        var next = self
        next.state = .refused
        return (next, [])
      }
    }
    // The ack must echo this logical message and a nonce we actually delivered. A valid ack is
    // accepted directly from `.acceptedByTransport` (the sanctioned `.acceptedByTransport ->
    // .acknowledged` edge) — an explicit `.receiptObserved` is the harness-observed O-7 marker, not
    // a precondition for the recipient's own acknowledgement.
    guard ack.messageID == envelope.messageID, deliveredNonces.contains(ack.nonce) else {
      return (self, [])
    }
    let ackKey = AckKey(messageID: ack.messageID, nonce: ack.nonce)
    // MUTATION POINT 1: an exact-duplicate ack (same messageID + nonce) folds — no second
    // Acknowledged emission.
    if processedAckKeys.contains(ackKey) {
      return (self, [])
    }
    var next = self
    next.processedAckKeys.insert(ackKey)
    // MUTATION POINT 5: a redelivery ack (a DISTINCT nonce under an already-acknowledged logical
    // message) folds by idempotency — exactly one logical delivery, no second Acknowledged.
    if acknowledged && ack.nonce != acknowledgedNonce {
      next.state = .acknowledged
      return (next, [])
    }
    next.acknowledged = true
    next.acknowledgedNonce = ack.nonce
    next.state = .acknowledged
    return (next, [.acknowledgedDelivery(messageID: envelope.messageID)])
  }

  private func timedOut() -> Transition {
    // A bounded timeout applies ONLY to an in-flight delivery. It never fires from `.queued` — an
    // unrouted message has no durable outbox record (see route()), so advancing it into a retry
    // pipeline would let a sender crash lose it. Terminal states absorb it too.
    guard state == .routing || state == .acceptedByTransport || state == .received else {
      return (self, [])
    }
    var next = self
    // MUTATION POINT 8: a bounded-timeout expiry is an honest RetryableFailure — never Refused (a
    // recipient/inbox decision) and never silent omission.
    next.state = .retryableFailure
    return (next, [.scheduleRetry(messageID: envelope.messageID)])
  }

  private func retry() -> Transition {
    guard state == .retryableFailure else { return (self, []) }
    var next = self
    next.state = .routing
    return (next, [])
  }

  private func rotate(to newGeneration: UInt64) -> Transition {
    guard !isTerminal else { return (self, []) }
    var next = self
    next.recipientGeneration = newGeneration
    return (next, [])
  }

  private func settle(_ terminal: DeliveryState) -> Transition {
    // A terminal outcome is never overwritten by a later inbox decision.
    guard !isTerminal else { return (self, []) }
    var next = self
    next.state = terminal
    return (next, [])
  }
}
