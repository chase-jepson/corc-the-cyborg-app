import Foundation

/// Counts the processes of one agent (plan §3.2): 1 at launch, +1 on every relaunch, rotation and
/// failover. One generation is one concrete CLI process. There is no generation 0, and the count never
/// wraps: `next()` at the top of the range throws.
///
/// One type for both former scalars: `SessionRotation.GenerationID` (a UUID) and
/// `MessageEnvelope.recipientGeneration` (a UInt64) both become `Generation`, with no bridge.
public struct Generation: Hashable, Comparable, Sendable, Codable, CustomStringConvertible {
  public let rawValue: UInt64

  /// The generation an agent starts at.
  public static let first = Generation(checked: 1)

  /// nil for 0: no process is generation 0.
  public init?(rawValue: UInt64) {
    guard rawValue >= 1 else { return nil }
    self.rawValue = rawValue
  }

  private init(checked rawValue: UInt64) {
    self.rawValue = rawValue
  }

  /// The generation after this one. Throws instead of wrapping to 0 at `UInt64.max`.
  public func next() throws -> Generation {
    let (value, didOverflow) = rawValue.addingReportingOverflow(1)
    guard !didOverflow else { throw AgentIdentityError.generationOverflow }
    return Generation(checked: value)
  }

  public var description: String { String(rawValue) }

  public static func < (lhs: Generation, rhs: Generation) -> Bool {
    lhs.rawValue < rhs.rawValue
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    let value = try container.decode(UInt64.self)
    guard let generation = Generation(rawValue: value) else {
      throw DecodingError.dataCorruptedError(in: container, debugDescription: "generation \(value) is below 1")
    }
    self = generation
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(rawValue)
  }
}

public enum AgentIdentityError: Error, Equatable, Sendable, CustomStringConvertible {
  /// `Generation.next()` at `UInt64.max`.
  case generationOverflow

  public var description: String {
    switch self {
    case .generationOverflow: "This agent has used every generation number."
    }
  }
}
