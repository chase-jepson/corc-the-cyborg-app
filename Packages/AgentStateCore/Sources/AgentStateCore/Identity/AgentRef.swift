import Foundation

/// One generation of one agent: whom a write, a message delivery or a bridge key belongs to. A message
/// stamped with a generation that is no longer the active one is refused and re-stamped (I3).
public struct AgentRef: Hashable, Sendable, Codable, CustomStringConvertible {
  public let agentID: AgentID
  public let generation: Generation

  public init(agentID: AgentID, generation: Generation) {
    self.agentID = agentID
    self.generation = generation
  }

  /// `<agent id>#<generation>`, for logs.
  public var description: String { "\(agentID)#\(generation)" }
}

/// The agent CLI's own conversation id: Claude's `--session-id` (known at launch), or the Codex rollout
/// the generation is bound to (found after launch). Relaunch resumes it (ruling 2026-09-24), and a
/// cutover records the successor's (A23). It goes into a CLI's argv later, so it is 1–256 characters of
/// `A–Z a–z 0–9 . _ : -` and never starts with `-` (it would read as a flag).
public struct ConversationID: Hashable, Sendable, Codable, CustomStringConvertible {
  public static let maximumLength = 256

  public let rawValue: String

  public init?(_ rawValue: String) {
    guard rawValue.count <= Self.maximumLength, ArgumentText.isSafe(rawValue, extra: []) else { return nil }
    self.rawValue = rawValue
  }

  public var description: String { rawValue }

  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    let string = try container.decode(String.self)
    guard let id = ConversationID(string) else {
      throw DecodingError.dataCorruptedError(in: container, debugDescription: "not a conversation id")
    }
    self = id
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(rawValue)
  }
}

/// Text that goes into a CLI's argv: ASCII letters, digits, `.`, `_`, `:`, `-` and any `extra`
/// characters, not empty, and never a leading `-` (a value that reads as a flag).
enum ArgumentText {
  static func isSafe(_ text: String, extra: Set<Unicode.Scalar>) -> Bool {
    guard let first = text.unicodeScalars.first, first != "-" else { return false }
    return text.unicodeScalars.allSatisfy { scalar in
      ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar)
        || "._:-".unicodeScalars.contains(scalar) || extra.contains(scalar)
    }
  }
}
