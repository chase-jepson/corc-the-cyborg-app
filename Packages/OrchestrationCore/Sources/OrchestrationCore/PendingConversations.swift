import AgentStateCore
import Foundation

/// Conversations found after launch — a Codex rollout, which every generation's record must carry (A23)
/// — that wait until their generation's start is in the agent's journal (review-i1a LOW-4). A binding
/// can come before the launch record lands, or while it is being written; it is never written onto a
/// lineage that lacks its generation, and never dropped without the caller saying so.
public struct PendingConversations: Sendable, Equatable {
  public struct Binding: Sendable, Equatable {
    public let generation: Generation
    public let conversation: ConversationID

    public init(generation: Generation, conversation: ConversationID) {
      self.generation = generation
      self.conversation = conversation
    }
  }

  private var waiting: [AgentID: [Binding]] = [:]

  public init() {}

  /// Queues `conversation` for `agent`'s generation.
  public mutating func add(_ conversation: ConversationID, of agent: AgentRef) {
    waiting[agent.agentID, default: []].append(Binding(generation: agent.generation, conversation: conversation))
  }

  /// The bindings of `agent` whose generation `lineage` holds now, in the order they came; they leave
  /// the queue. The others keep waiting.
  public mutating func takeReady(for agent: AgentID, in lineage: AgentLineage) -> [Binding] {
    let queued = waiting[agent] ?? []
    let ready = queued.filter { lineage.record(of: $0.generation) != nil }
    let rest = queued.filter { lineage.record(of: $0.generation) == nil }
    waiting[agent] = rest.isEmpty ? nil : rest
    return ready
  }

  /// Every binding of `agent` still waiting: its journal can't take them (the caller logs each).
  public mutating func drop(_ agent: AgentID) -> [Binding] {
    waiting.removeValue(forKey: agent) ?? []
  }
}
