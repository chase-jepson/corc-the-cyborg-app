import AgentStateCore
import Foundation

/// A ledger event as one flat JSON object, readable in the file:
///
/// ```text
/// {"at":1759871234123,"id":"…","kind":"typing","agent":"…","generation":2,"v":1}
/// ```
extension LedgerEvent: Codable {
  private enum Kind: String {
    case queued, typing, returned, delivered, uncertain, acknowledged, bodyRead, requeued, failed, expired, cancelled
    case ownerPrompted, keepDelivering, generationFloor
  }

  private enum Key: String, CodingKey {
    case v, at, kind, id, wire, request, sender, senderGeneration, senderName, recipient, recipientName, body, hop
    case expiresAt, agent, generation, nonce, evidence, reason, detail, code, look, resentFrom
  }

  /// Thrown by `init(from:)` before anything but the version is read.
  struct UnsupportedVersion: Error {
    let version: Int
  }

  /// The event's journal payload: sorted keys, times in whole milliseconds.
  public func encoded() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(self)
  }

  /// A journal payload back to its event: `unsupportedVersion` for a version this build does not know,
  /// `unreadable` for anything else wrong.
  public static func decode(_ payload: Data, revision: UInt64) throws -> LedgerEvent {
    do {
      return try JSONDecoder().decode(LedgerEvent.self, from: payload)
    } catch let unsupported as UnsupportedVersion {
      throw LedgerError.unsupportedVersion(revision: revision, version: unsupported.version)
    } catch {
      throw LedgerError.unreadable(revision: revision, reason: "it is not a message ledger event")
    }
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: Key.self)
    let version = try container.decode(Int.self, forKey: .v)
    guard version == Self.currentVersion else { throw UnsupportedVersion(version: version) }
    let at = Date(epochMilliseconds: try container.decode(Int64.self, forKey: .at))
    let kindName = try container.decode(String.self, forKey: .kind)
    guard let kind = Kind(rawValue: kindName) else {
      throw DecodingError.dataCorruptedError(forKey: .kind, in: container, debugDescription: "unknown kind")
    }
    self.init(version: version, at: at, change: try Self.change(kind, from: container))
  }

  private static func change(_ kind: Kind, from container: KeyedDecodingContainer<Key>) throws -> LedgerChange {
    let id = { try container.decode(UUID.self, forKey: .id) }
    let agentRef = {
      AgentRef(
        agentID: try container.decode(AgentID.self, forKey: .agent),
        generation: try container.decode(Generation.self, forKey: .generation))
    }
    switch kind {
    case .queued: return .queued(try queued(from: container))
    case .typing:
      return .typing(try id(), into: try agentRef(), bodyNonce: try container.decode(BodyNonce.self, forKey: .nonce))
    case .returned: return .returned(try id(), detail: try container.decode(String.self, forKey: .detail))
    case .delivered: return .delivered(try id(), try container.decode(DeliveryEvidence.self, forKey: .evidence))
    case .uncertain:
      // `code` and `detail` came with lane-paste R3, `look` with lane-prec: an event from before has none.
      let code = try container.decodeIfPresent(String.self, forKey: .code)
      let detail = try container.decodeIfPresent(String.self, forKey: .detail)
      // A look is a tester's facts: one that does not read is dropped, never the event (review LOW-1).
      let look = (try? container.decodeIfPresent(WithheldLook.self, forKey: .look)) ?? nil
      return .uncertain(
        try id(), try container.decode(UncertainReason.self, forKey: .reason),
        why: code.map { WithheldEnter(code: $0, detail: detail ?? "", look: look) })
    case .acknowledged: return .acknowledged(try id(), by: try agentRef())
    case .bodyRead: return .bodyRead(try id(), by: try agentRef())
    case .requeued: return .requeued(try id())
    case .failed: return .failed(try id(), try container.decode(FailureReason.self, forKey: .reason))
    case .expired: return .expired(try id())
    case .cancelled: return .cancelled(try id())
    case .ownerPrompted: return .ownerPrompted(try container.decode(AgentID.self, forKey: .agent))
    case .keepDelivering: return .keepDelivering(try container.decode(AgentID.self, forKey: .agent))
    case .generationFloor:
      return .generationFloor(
        try container.decode(AgentID.self, forKey: .agent), try container.decode(Generation.self, forKey: .generation))
    }
  }

  private static func queued(from container: KeyedDecodingContainer<Key>) throws -> QueuedMessage {
    let text = try container.decode(String.self, forKey: .body)
    guard let body = MessageBody.stored(text) else {
      throw DecodingError.dataCorruptedError(forKey: .body, in: container, debugDescription: "not a cleaned body")
    }
    return QueuedMessage(
      id: try container.decode(UUID.self, forKey: .id),
      wireID: try container.decode(MessageWireID.self, forKey: .wire),
      requestID: try container.decode(UUID.self, forKey: .request),
      sender: AgentRef(
        agentID: try container.decode(AgentID.self, forKey: .sender),
        generation: try container.decode(Generation.self, forKey: .senderGeneration)),
      senderName: try container.decode(String.self, forKey: .senderName),
      recipient: try container.decode(AgentID.self, forKey: .recipient),
      recipientName: try container.decode(String.self, forKey: .recipientName),
      body: body,
      hop: try container.decode(Int.self, forKey: .hop),
      expiresAt: Date(epochMilliseconds: try container.decode(Int64.self, forKey: .expiresAt)),
      // Send Again came with lane-msg1: an event from before, or an agent's own send, has none.
      resentFrom: try container.decodeIfPresent(UUID.self, forKey: .resentFrom))
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: Key.self)
    try container.encode(version, forKey: .v)
    try container.encode(at.epochMilliseconds, forKey: .at)
    func kind(_ kind: Kind, _ id: UUID? = nil) throws {
      try container.encode(kind.rawValue, forKey: .kind)
      try container.encodeIfPresent(id, forKey: .id)
    }
    func ref(_ ref: AgentRef) throws {
      try container.encode(ref.agentID, forKey: .agent)
      try container.encode(ref.generation, forKey: .generation)
    }
    switch change {
    case .queued(let message):
      try kind(.queued, message.id)
      try container.encode(message.wireID, forKey: .wire)
      try container.encode(message.requestID, forKey: .request)
      try container.encode(message.sender.agentID, forKey: .sender)
      try container.encode(message.sender.generation, forKey: .senderGeneration)
      try container.encode(message.senderName, forKey: .senderName)
      try container.encode(message.recipient, forKey: .recipient)
      try container.encode(message.recipientName, forKey: .recipientName)
      try container.encode(message.body.text, forKey: .body)
      try container.encode(message.hop, forKey: .hop)
      try container.encode(message.expiresAt.epochMilliseconds, forKey: .expiresAt)
      try container.encodeIfPresent(message.resentFrom, forKey: .resentFrom)
    case .typing(let id, let into, let bodyNonce):
      try kind(.typing, id)
      try ref(into)
      try container.encode(bodyNonce, forKey: .nonce)
    case .returned(let id, let detail):
      try kind(.returned, id)
      try container.encode(detail, forKey: .detail)
    case .delivered(let id, let evidence):
      try kind(.delivered, id)
      try container.encode(evidence, forKey: .evidence)
    case .uncertain(let id, let reason, let why):
      try kind(.uncertain, id)
      try container.encode(reason, forKey: .reason)
      try container.encodeIfPresent(why?.code, forKey: .code)
      try container.encodeIfPresent(why?.detail, forKey: .detail)
      try container.encodeIfPresent(why?.look, forKey: .look)
    case .acknowledged(let id, let by):
      try kind(.acknowledged, id)
      try ref(by)
    case .bodyRead(let id, let by):
      try kind(.bodyRead, id)
      try ref(by)
    case .requeued(let id): try kind(.requeued, id)
    case .failed(let id, let reason):
      try kind(.failed, id)
      try container.encode(reason, forKey: .reason)
    case .expired(let id): try kind(.expired, id)
    case .cancelled(let id): try kind(.cancelled, id)
    case .ownerPrompted(let agent):
      try kind(.ownerPrompted)
      try container.encode(agent, forKey: .agent)
    case .keepDelivering(let agent):
      try kind(.keepDelivering)
      try container.encode(agent, forKey: .agent)
    case .generationFloor(let agent, let generation):
      try kind(.generationFloor)
      try container.encode(agent, forKey: .agent)
      try container.encode(generation, forKey: .generation)
    }
  }
}
