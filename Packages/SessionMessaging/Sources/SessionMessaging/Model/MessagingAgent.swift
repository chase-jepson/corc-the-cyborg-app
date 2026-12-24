import AgentStateCore
import Foundation

/// The CLI an agent runs. A Codex recipient gets no automatic write before its first finished turn
/// (I25): Codex writes its session file only then, so nothing could confirm a delivery earlier.
public enum MessagingProvider: String, Codable, Sendable, Equatable {
  case claude
  case codex
}

/// One agent pane as messaging sees it: who it is now, what it was called, and which project's ledger
/// it uses. The App builds these from its descriptors; shells are never one (they cannot send or
/// receive).
public struct MessagingAgent: Sendable, Equatable {
  /// The agent and its active generation. A send from any other generation is refused (I3).
  public let ref: AgentRef
  /// The pane's display name now (`claude·personal·opus 2`). Not identity: a failover changes it.
  public let name: String
  /// Names this agent had before, in this project. A message may still name it by one.
  public let formerNames: [String]
  public let provider: MessagingProvider
  /// The ledger key: the descriptor's PROJECT root, never the folder the agent runs in (A25). An
  /// Own-copy agent runs in its own copy and still shares its project's ledger.
  public let project: ProjectKey
  /// Where the CLI runs: the project folder, or the agent's own copy of it. Never the ledger key.
  public let workingFolder: URL

  public init(
    ref: AgentRef, name: String, formerNames: [String] = [], provider: MessagingProvider, projectRoot: URL,
    workingFolder: URL
  ) {
    self.ref = ref
    self.name = name
    self.formerNames = formerNames
    self.provider = provider
    self.project = ProjectKey(projectRoot: projectRoot)
    self.workingFolder = workingFolder
  }

  public var agentID: AgentID { ref.agentID }
}
