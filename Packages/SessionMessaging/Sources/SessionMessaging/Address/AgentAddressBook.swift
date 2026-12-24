import AgentStateCore
import Foundation

/// The agents of one project an agent may message (plan §3.9, P2-Q1): same project only. A message names
/// its recipient by the agent's current display name, one of its former names in this project, or its
/// `AgentID` (what `list_sessions` returns). A name two agents answer to is refused, never guessed.
public struct AgentAddressBook: Sendable, Equatable {
  public let project: ProjectKey
  /// The project's agents, in the order given. Agents of other projects are left out: they can't be
  /// reached from here.
  public let agents: [MessagingAgent]

  public init(project: ProjectKey, agents: [MessagingAgent]) {
    self.project = project
    var seen = Set<AgentID>()
    self.agents = agents.filter { $0.project == project && seen.insert($0.agentID).inserted }
  }

  public func agent(_ id: AgentID) -> MessagingAgent? {
    agents.first { $0.agentID == id }
  }

  /// The one agent `address` names in this project.
  public func resolve(_ address: String) -> Result<MessagingAgent, AddressRefusal> {
    let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return .failure(.empty) }
    if let id = AgentID(trimmed) {
      return agent(id).map { .success($0) } ?? .failure(.unknown(trimmed))
    }
    let key = Self.nameKey(trimmed)
    let matches = agents.filter { agent in
      ([agent.name] + agent.formerNames).contains { Self.nameKey($0) == key }
    }
    switch matches.count {
    case 0: return .failure(.unknown(trimmed))
    case 1: return .success(matches[0])
    default: return .failure(.ambiguous(trimmed, candidates: matches.map(\.name)))
    }
  }

  /// Names compare without case and with runs of spaces as one.
  static func nameKey(_ name: String) -> String {
    name.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
}

/// Why `to` named no single agent. `description` is what the sending agent's tool call returns.
public enum AddressRefusal: Error, Equatable, Sendable, CustomStringConvertible {
  case empty
  case unknown(String)
  case ambiguous(String, candidates: [String])

  public var description: String {
    switch self {
    case .empty:
      "Say which agent to message: a name or an agent id from list_sessions."
    case .unknown(let address):
      "No agent in this project is called \"\(address.prefix(80))\". Use list_sessions to see the agents."
    case .ambiguous(let address, let candidates):
      "\"\(address.prefix(80))\" could be \(candidates.joined(separator: " or ")). Use the agent id from list_sessions."
    }
  }
}
