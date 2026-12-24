import AgentStateCore
import Foundation
import SessionPaneCore

/// Launch recovery's saved entry (core-three I8, F3 #6): after a crash past a won cutover and before
/// adopt saved the successor's entry, the saved session still names the predecessor's generation and
/// conversation. Rebuilt from the journal, it names the successor's: Relaunch then resumes the session
/// that took over, as the same agent (A23). Pure.
public enum RecoveredDescriptor {
  /// What a Relaunch of `saved` resumes, read AFTER the agent's lineage (review-f3 B1): the entry
  /// rebuilt onto a won cutover's successor when the journal names one the entry missed, else the entry
  /// as saved. `isRebuilt`: the conversation is the journal's, never the entry's or an in-run record's.
  public static func forRelaunch(
    _ saved: AgentSessionDescriptor, lineage: LineageLoad
  ) -> (descriptor: AgentSessionDescriptor, isRebuilt: Bool) {
    guard let rebuilt = lineage.lineage.flatMap({ rebuilt(saved, from: $0) }) else { return (saved, false) }
    return (rebuilt, true)
  }

  /// `saved` rebuilt onto the lineage's active generation; nil when it already names it, or when the
  /// active generation is no rotation's or failover's successor of it with a conversation on record. On the
  /// same Claude account it keeps the name the session showed while the model is of its family (K2,
  /// `AgentName.nameModel(keeping:for:)`); on another account, or Codex, it is named by its model.
  public static func rebuilt(_ saved: AgentSessionDescriptor, from lineage: AgentLineage) -> AgentSessionDescriptor? {
    guard let active = lineage.active,
      active.generation.rawValue > saved.generation.rawValue, lineage.record(of: saved.generation) != nil,
      active.start.reason == .rotation || active.start.reason == .failover,
      let conversation = active.conversation
    else { return nil }
    return AgentSessionDescriptor(
      id: saved.id, subscription: active.start.account, model: active.start.model, project: saved.project,
      conversation: AgentConversation(sessionID: conversation.rawValue, startedAt: active.startedAt),
      worktree: saved.worktree, worktreeRemovedAt: saved.worktreeRemovedAt, nameOrdinal: saved.nameOrdinal,
      agentID: saved.agentID, generation: active.generation, rotationOptOut: saved.rotationOptOut,
      nameModel: active.start.account == saved.subscription && active.start.account.provider == .claude
        ? AgentName.nameModel(keeping: saved.nameModel ?? saved.model, for: active.start.model) : nil)
  }
}
