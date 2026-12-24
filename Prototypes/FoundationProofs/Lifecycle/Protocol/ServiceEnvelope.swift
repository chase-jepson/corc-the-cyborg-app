import Foundation

// Versioned service envelope contract for the CommandOS lifecycle proof.
//
// This file is a disposable foundation prototype. It defines the pure, transport-free
// value types and sequencing logic that the app/engine XPC boundary carries as `Data`.
// No process, XPC, or I/O lives here.

// MARK: - Versioned handshake payloads (byte-exact to the approved plan)

public struct ServiceHello: Codable, Sendable, Equatable {
  public let appVersion: String
  public let protocolVersion: Int
  public let schemaVersion: Int
  public let lastSeenSequence: UInt64

  public init(
    appVersion: String,
    protocolVersion: Int,
    schemaVersion: Int,
    lastSeenSequence: UInt64
  ) {
    self.appVersion = appVersion
    self.protocolVersion = protocolVersion
    self.schemaVersion = schemaVersion
    self.lastSeenSequence = lastSeenSequence
  }
}

public struct ServiceWelcome: Codable, Sendable, Equatable {
  public let engineVersion: String
  public let protocolVersion: Int
  public let schemaVersion: Int
  public let currentSequence: UInt64
  public let capabilities: Set<String>

  public init(
    engineVersion: String,
    protocolVersion: Int,
    schemaVersion: Int,
    currentSequence: UInt64,
    capabilities: Set<String>
  ) {
    self.engineVersion = engineVersion
    self.protocolVersion = protocolVersion
    self.schemaVersion = schemaVersion
    self.currentSequence = currentSequence
    self.capabilities = capabilities
  }

  private enum CodingKeys: String, CodingKey {
    case engineVersion, protocolVersion, schemaVersion, currentSequence, capabilities
  }

  // `capabilities` is a `Set<String>`, whose iteration order is randomized per process. Encode it as
  // a sorted array so the wire bytes are deterministic; the synthesized decoder reads the array back
  // into the set. The `init(from:)` is synthesized from `CodingKeys`.
  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(engineVersion, forKey: .engineVersion)
    try container.encode(protocolVersion, forKey: .protocolVersion)
    try container.encode(schemaVersion, forKey: .schemaVersion)
    try container.encode(currentSequence, forKey: .currentSequence)
    try container.encode(capabilities.sorted(), forKey: .capabilities)
  }
}

// MARK: - Rejection with a stable reason code

public struct Rejection: Codable, Sendable, Equatable {
  public enum Code: String, Codable, Sendable, CaseIterable {
    case incompatibleProtocolVersion = "incompatible-protocol-version"
    case incompatibleSchemaVersion = "incompatible-schema-version"
    case duplicateCommand = "duplicate-command"
    case sequenceGap = "sequence-gap"
    case unknownField = "unknown-field"
    case unauthorizedPeer = "unauthorized-peer"
  }

  public let code: Code

  public init(code: Code) {
    self.code = code
  }
}

public enum HandshakeOutcome: Sendable, Equatable {
  case welcome(ServiceWelcome)
  case rejected(Rejection)
}

// MARK: - Engine identity and handshake policy (pure)

public struct EngineIdentity: Sendable, Equatable {
  public let engineVersion: String
  public let protocolVersion: Int
  public let schemaVersion: Int
  public let currentSequence: UInt64
  public let capabilities: Set<String>

  public init(
    engineVersion: String,
    protocolVersion: Int,
    schemaVersion: Int,
    currentSequence: UInt64,
    capabilities: Set<String>
  ) {
    self.engineVersion = engineVersion
    self.protocolVersion = protocolVersion
    self.schemaVersion = schemaVersion
    self.currentSequence = currentSequence
    self.capabilities = capabilities
  }
}

public enum ServiceHandshake {
  /// Evaluate a client hello against the engine identity. An incompatible protocol
  /// or schema version is rejected read-only with a stable reason code and never
  /// grants a mutating capability.
  public static func evaluate(hello: ServiceHello, engine: EngineIdentity) -> HandshakeOutcome {
    // MUTATION POINT 1 (protocol-version comparison): reject incompatible versions read-only.
    guard hello.protocolVersion == engine.protocolVersion else {
      return .rejected(Rejection(code: .incompatibleProtocolVersion))
    }
    guard hello.schemaVersion == engine.schemaVersion else {
      return .rejected(Rejection(code: .incompatibleSchemaVersion))
    }
    let accepted = ServiceWelcome(
      engineVersion: engine.engineVersion,
      protocolVersion: engine.protocolVersion,
      schemaVersion: engine.schemaVersion,
      currentSequence: engine.currentSequence,
      capabilities: engine.capabilities
    )
    return .welcome(accepted)
  }
}

// MARK: - Mutating command envelope and idempotent ledger

public struct CommandEnvelope: Codable, Sendable, Equatable {
  public let commandID: String
  public let expectedRevision: Int
  public let payload: Data

  public init(commandID: String, expectedRevision: Int, payload: Data) {
    self.commandID = commandID
    self.expectedRevision = expectedRevision
    self.payload = payload
  }
}

public struct CommandOutcome: Codable, Sendable, Equatable {
  public let commandID: String
  public let appliedRevision: Int

  public init(commandID: String, appliedRevision: Int) {
    self.commandID = commandID
    self.appliedRevision = appliedRevision
  }
}

public enum CommandDisposition: Sendable, Equatable {
  case applied(CommandOutcome)
  /// Idempotent replay: the first recorded outcome is returned and the command is not re-applied.
  case replayed(CommandOutcome)
}

public struct CommandLedger: Sendable, Equatable {
  private var outcomes: [String: CommandOutcome]
  public private(set) var applyCount: Int

  public init() {
    outcomes = [:]
    applyCount = 0
  }

  /// Record a command. A previously seen `commandID` returns the first outcome without
  /// re-applying. Returns a new ledger value plus the disposition (no in-place mutation).
  public func recording(
    _ envelope: CommandEnvelope,
    apply: (CommandEnvelope) -> CommandOutcome
  ) -> (CommandLedger, CommandDisposition) {
    // MUTATION POINT 2 (duplicate commandID dedup): a seen command replays its first outcome.
    if let existing = outcomes[envelope.commandID] {
      return (self, .replayed(existing))
    }
    let outcome = apply(envelope)
    var copy = self
    copy.outcomes[envelope.commandID] = outcome
    copy.applyCount += 1
    return (copy, .applied(outcome))
  }
}

// MARK: - Event envelope and deterministic sequencer

public struct EventEnvelope: Codable, Sendable, Equatable {
  public let sequence: UInt64
  public let payload: Data

  public init(sequence: UInt64, payload: Data) {
    self.sequence = sequence
    self.payload = payload
  }
}

public enum SequenceDecision: Sendable, Equatable {
  /// Delivered in order; the cursor advanced to this sequence.
  case delivered(UInt64)
  /// A duplicate or out-of-order sequence; dropped deterministically, cursor unchanged.
  case dropped(UInt64)
  /// A forward gap; the consumer must take a snapshot and replay from the cursor.
  case gapDetected(expected: UInt64, received: UInt64)
}

public struct EnvelopeSequencer: Sendable, Equatable {
  public private(set) var lastDelivered: UInt64

  public init(lastDelivered: UInt64 = 0) {
    self.lastDelivered = lastDelivered
  }

  /// Ingest one event. Returns a new sequencer value plus the decision.
  public func ingesting(_ event: EventEnvelope) -> (EnvelopeSequencer, SequenceDecision) {
    let expected = lastDelivered + 1
    // MUTATION POINT 3 (gap detection): only the in-order successor advances the cursor;
    // stale sequences drop deterministically and a forward gap triggers snapshot+replay.
    if event.sequence == expected {
      var copy = self
      copy.lastDelivered = event.sequence
      return (copy, .delivered(event.sequence))
    }
    if event.sequence < expected {
      return (self, .dropped(event.sequence))
    }
    return (self, .gapDetected(expected: expected, received: event.sequence))
  }
}

// MARK: - Reconnect replay window

public enum EventReplay {
  /// Events a reconnecting client must receive after `lastSeenSequence`: exactly N+1 and later,
  /// in ascending order, with no loss and no duplicate.
  public static func events(
    after lastSeenSequence: UInt64,
    in log: [EventEnvelope]
  ) -> [EventEnvelope] {
    // MUTATION POINT 4 (N+1 off-by-one): deliver strictly after N, never re-send the seen N.
    log.filter { $0.sequence > lastSeenSequence }
      .sorted { $0.sequence < $1.sequence }
  }
}

// MARK: - Deterministic wire codec with strict unknown-field rejection

public enum EnvelopeCodingError: Error, Equatable {
  case unknownField(String)
  case malformed
}

public enum EnvelopeCoding {
  private static func encoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return encoder
  }

  public static func encode<Value: Encodable>(_ value: Value) throws -> Data {
    try encoder().encode(value)
  }

  public static func decodeHello(_ data: Data) throws -> ServiceHello {
    try strictDecode(
      data,
      allowedKeys: ["appVersion", "protocolVersion", "schemaVersion", "lastSeenSequence"]
    )
  }

  public static func decodeWelcome(_ data: Data) throws -> ServiceWelcome {
    try strictDecode(
      data,
      allowedKeys: [
        "engineVersion", "protocolVersion", "schemaVersion", "currentSequence", "capabilities",
      ]
    )
  }

  // Rejects unknown keys at the top level only; nested object keys are the value type's concern.
  private static func strictDecode<Value: Decodable>(
    _ data: Data,
    allowedKeys: Set<String>
  ) throws -> Value {
    let object = try JSONSerialization.jsonObject(with: data)
    guard let dictionary = object as? [String: Any] else {
      throw EnvelopeCodingError.malformed
    }
    if let unknown = Set(dictionary.keys).subtracting(allowedKeys).sorted().first {
      throw EnvelopeCodingError.unknownField(unknown)
    }
    return try JSONDecoder().decode(Value.self, from: data)
  }
}

// MARK: - Secure-coding transport wrapper (single Data boundary)

public enum SecureEnvelopeTransport {
  /// Seal an encoded envelope for the XPC boundary using secure coding.
  public static func seal(_ payload: Data) throws -> Data {
    try NSKeyedArchiver.archivedData(withRootObject: payload as NSData, requiringSecureCoding: true)
  }

  /// Open a sealed envelope, requiring secure coding and the exact expected class.
  public static func open(_ sealed: Data) throws -> Data {
    guard
      let payload = try NSKeyedUnarchiver.unarchivedObject(ofClass: NSData.self, from: sealed)
    else {
      throw EnvelopeCodingError.malformed
    }
    return payload as Data
  }
}
