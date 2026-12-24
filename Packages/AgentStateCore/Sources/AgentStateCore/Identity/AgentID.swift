import Foundation

/// Names one agent for its whole life (plan §3.2): relaunch, rotation and failover keep it. A pane's
/// display name (`claude·personal·opus 2`) is not identity — it changes on a failover. An agent saved
/// before descriptor v5 takes its pane id as its `AgentID`; relaunching a retired generation from
/// Previous sessions makes a new agent with a new id.
///
/// Written lowercase everywhere — in JSON and as its folder name under `agents/` — so one agent never
/// has two spellings on a case-sensitive volume. Reading accepts either case.
public struct AgentID: Hashable, Sendable, Codable, CustomStringConvertible {
  public let uuid: UUID

  public init(_ uuid: UUID) {
    self.uuid = uuid
  }

  /// A new agent.
  public init() {
    self.init(UUID())
  }

  public init?(_ string: String) {
    guard let uuid = UUID(uuidString: string) else { return nil }
    self.init(uuid)
  }

  /// The lowercase id: the agent's folder name and its JSON form.
  public var description: String { uuid.uuidString.lowercased() }

  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    let string = try container.decode(String.self)
    guard let id = AgentID(string) else {
      throw DecodingError.dataCorruptedError(in: container, debugDescription: "\(string.prefix(40)) is not an agent id")
    }
    self = id
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(description)
  }
}
