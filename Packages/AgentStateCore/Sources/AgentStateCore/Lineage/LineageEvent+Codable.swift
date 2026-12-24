import Foundation
import SessionAllocation

/// A lineage event as one flat JSON object, readable in the file:
///
/// ```text
/// {"account":{"provider":"claude","workspace":"personal"},"at":1759871234123,"generation":2,
///  "kind":"generationStarted","model":"opus","reason":"rotation","v":1}
/// ```
extension LineageEvent: Codable {
  private enum Kind: String {
    case generationStarted, processAttached, conversationBound, rotationPhase, cutoverWon, rolledBack, retired
  }

  private enum Key: String, CodingKey {
    case v, at, kind, generation, reason, account, model, conversation, pid, startMicroseconds, phase, successor
    case from, to, detail
  }

  /// Thrown by `init(from:)` before anything but the version is read.
  struct UnsupportedVersion: Error {
    let version: Int
  }

  /// The event's journal payload: sorted keys, the time in whole milliseconds.
  public func encoded() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(self)
  }

  /// A journal payload back to its event. Throws `LineageError.unsupportedVersion` for a version this
  /// build does not know, and `unreadable` for anything else wrong.
  public static func decode(_ payload: Data, revision: UInt64) throws -> LineageEvent {
    do {
      return try JSONDecoder().decode(LineageEvent.self, from: payload)
    } catch let unsupported as UnsupportedVersion {
      throw LineageError.unsupportedVersion(revision: revision, version: unsupported.version)
    } catch {
      throw LineageError.unreadable(revision: revision, reason: "it is not a lineage event")
    }
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: Key.self)
    let version = try container.decode(Int.self, forKey: .v)
    guard version == Self.currentVersion else { throw UnsupportedVersion(version: version) }
    let at = Date(milliseconds: try container.decode(Int64.self, forKey: .at))
    let kindName = try container.decode(String.self, forKey: .kind)
    guard let kind = Kind(rawValue: kindName) else {
      throw DecodingError.dataCorruptedError(forKey: .kind, in: container, debugDescription: "unknown kind")
    }
    self.init(version: version, at: at, change: try Self.change(kind, from: container))
  }

  private static func change(_ kind: Kind, from container: KeyedDecodingContainer<Key>) throws -> LineageChange {
    switch kind {
    case .generationStarted:
      return .generationStarted(
        GenerationStart(
          generation: try container.decode(Generation.self, forKey: .generation),
          reason: try container.decode(GenerationReason.self, forKey: .reason),
          account: try container.decode(Subscription.self, forKey: .account),
          model: try container.decode(String.self, forKey: .model),
          conversation: try container.decodeIfPresent(ConversationID.self, forKey: .conversation)))
    case .processAttached:
      let process = AgentProcessIdentity(
        pid: try container.decode(Int32.self, forKey: .pid),
        startMicroseconds: try container.decode(UInt64.self, forKey: .startMicroseconds))
      return .processAttached(try container.decode(Generation.self, forKey: .generation), process)
    case .conversationBound:
      return .conversationBound(
        try container.decode(Generation.self, forKey: .generation),
        try container.decode(ConversationID.self, forKey: .conversation))
    case .rotationPhase:
      return .rotationPhase(
        phase: try container.decode(String.self, forKey: .phase),
        successor: try container.decodeIfPresent(Generation.self, forKey: .successor))
    case .cutoverWon:
      return .cutoverWon(
        from: try container.decode(Generation.self, forKey: .from),
        to: try container.decode(Generation.self, forKey: .to),
        conversation: try container.decode(ConversationID.self, forKey: .conversation))
    case .rolledBack:
      return .rolledBack(
        from: try container.decode(Generation.self, forKey: .from),
        successor: try container.decodeIfPresent(Generation.self, forKey: .successor),
        reason: try container.decode(String.self, forKey: .detail))
    case .retired:
      return .retired(try container.decode(Generation.self, forKey: .generation))
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: Key.self)
    try container.encode(version, forKey: .v)
    try container.encode(at.milliseconds, forKey: .at)
    switch change {
    case .generationStarted(let start):
      try container.encode(Kind.generationStarted.rawValue, forKey: .kind)
      try container.encode(start.generation, forKey: .generation)
      try container.encode(start.reason, forKey: .reason)
      try container.encode(start.account, forKey: .account)
      try container.encode(start.model, forKey: .model)
      try container.encodeIfPresent(start.conversation, forKey: .conversation)
    case .processAttached(let generation, let process):
      try container.encode(Kind.processAttached.rawValue, forKey: .kind)
      try container.encode(generation, forKey: .generation)
      try container.encode(process.pid, forKey: .pid)
      try container.encode(process.startMicroseconds, forKey: .startMicroseconds)
    case .conversationBound(let generation, let conversation):
      try container.encode(Kind.conversationBound.rawValue, forKey: .kind)
      try container.encode(generation, forKey: .generation)
      try container.encode(conversation, forKey: .conversation)
    case .rotationPhase(let phase, let successor):
      try container.encode(Kind.rotationPhase.rawValue, forKey: .kind)
      try container.encode(phase, forKey: .phase)
      try container.encodeIfPresent(successor, forKey: .successor)
    case .cutoverWon(let from, let to, let conversation):
      try container.encode(Kind.cutoverWon.rawValue, forKey: .kind)
      try container.encode(from, forKey: .from)
      try container.encode(to, forKey: .to)
      try container.encode(conversation, forKey: .conversation)
    case .rolledBack(let from, let successor, let reason):
      try container.encode(Kind.rolledBack.rawValue, forKey: .kind)
      try container.encode(from, forKey: .from)
      try container.encodeIfPresent(successor, forKey: .successor)
      try container.encode(reason, forKey: .detail)
    case .retired(let generation):
      try container.encode(Kind.retired.rawValue, forKey: .kind)
      try container.encode(generation, forKey: .generation)
    }
  }
}
