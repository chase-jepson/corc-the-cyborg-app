import Foundation

/// The provider-independent delivery mechanisms (spec line 367, binding contract). CommandOS models
/// each provider direction against one of these — it never pretends both providers share a single
/// transport. Production eligibility per mechanism is classified in sub-task 5b (rulings O-3/O-4).
public enum DeliveryMechanism: String, Codable, Sendable {
  case providerDirect
  case commandOSControlChannel
  case safePointPromptInjection
  case documentFallback
}

/// The durable logical message CommandOS routes to a recipient (spec line 374, binding contract).
///
/// The stored-property contract is field-exact with the spec snippet (same field names, types,
/// optionality, and order under the repo's 2-space convention, plus the required public memberwise
/// initializer): a stable `messageID`, the
/// targeted `recipientGeneration`, an `idempotencyKey` that folds redeliveries of the same logical
/// operation, and an optional `expiresAt`. The memberwise initializer is `public` so the delivery
/// harness and its tests can construct envelopes across the module boundary.
public struct MessageEnvelope: Codable, Sendable, Equatable {
  public let messageID: UUID
  public let projectID: UUID
  public let senderRole: String
  public let recipientRole: String
  public let recipientGeneration: UInt64
  public let createdAt: Date
  public let expiresAt: Date?
  public let idempotencyKey: UUID
  public let body: String

  public init(
    messageID: UUID,
    projectID: UUID,
    senderRole: String,
    recipientRole: String,
    recipientGeneration: UInt64,
    createdAt: Date,
    expiresAt: Date?,
    idempotencyKey: UUID,
    body: String
  ) {
    self.messageID = messageID
    self.projectID = projectID
    self.senderRole = senderRole
    self.recipientRole = recipientRole
    self.recipientGeneration = recipientGeneration
    self.createdAt = createdAt
    self.expiresAt = expiresAt
    self.idempotencyKey = idempotencyKey
    self.body = body
  }
}

extension MessageEnvelope {
  /// The on-wire delivery JSON the recipient parses: `messageID` + the per-delivery `nonce` +
  /// `recipientGeneration` + `body` (the same four fields the O-7 bootstrap contract reads — NOT the whole
  /// envelope). Encoded with `JSONEncoder` so a `body` that contains `"`, `\`, a newline, or a control
  /// character is escaped correctly and round-trips. The prior form interpolated `body` raw into the JSON
  /// string, which produced INVALID JSON (and a false delivery FAIL) the moment a body held any of those —
  /// a body is arbitrary user text, never trusted to be JSON-safe. `messageID`/`nonce`/`recipientGeneration`
  /// are already JSON-safe scalars; encoding them together keeps one serializer for the whole line.
  public func deliveryJSON(nonce: UUID) -> String {
    // Declaration order fixes the emitted key order (synthesized Codable encodes in property order): the
    // documented messageID, nonce, recipientGeneration, body — the recipient parses order-independently.
    struct DeliveryWire: Encodable {
      let messageID: String
      let nonce: String
      let recipientGeneration: UInt64
      let body: String
    }
    let wire = DeliveryWire(
      messageID: messageID.uuidString, nonce: nonce.uuidString,
      recipientGeneration: recipientGeneration, body: body)
    // All four fields are encodable scalars, so this cannot realistically throw; the guard fails CLOSED to
    // syntactically valid JSON rather than emitting a malformed line (never a silently corrupt envelope).
    guard let data = try? JSONEncoder().encode(wire), let json = String(data: data, encoding: .utf8) else {
      return "{}"
    }
    return json
  }
}
