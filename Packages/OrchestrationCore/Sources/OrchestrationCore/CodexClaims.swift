import Foundation
import SessionAllocation
import SessionPaneCore

/// What rules a Codex conversation out for a session searching by folder and time: ids another
/// Corc session (live, exited, or saved) already holds, and the running windows of other Codex
/// sessions in the same folder and account that have no conversation yet — a conversation that started
/// inside one of those could be theirs.
public struct CodexClaims: Sendable, Equatable {
  public let claimedIDs: Set<String>
  public let competingWindows: [DateInterval]

  public static let empty = CodexClaims(claimedIDs: [], competingWindows: [])

  public init(claimedIDs: Set<String>, competingWindows: [DateInterval]) {
    self.claimedIDs = claimedIDs
    self.competingWindows = competingWindows
  }
}

/// One agent session tracked in this app run, as `CodexClaims.gather` needs it.
public struct CodexClaimSource: Sendable, Equatable {
  public let paneID: UUID
  public let subscription: Subscription
  public let projectDirectory: String
  public let conversation: AgentConversation?
  /// When the session's process exited; nil while it runs.
  public let endedAt: Date?

  public init(
    paneID: UUID, subscription: Subscription, projectDirectory: String, conversation: AgentConversation?,
    endedAt: Date?
  ) {
    self.paneID = paneID
    self.subscription = subscription
    self.projectDirectory = projectDirectory
    self.conversation = conversation
    self.endedAt = endedAt
  }
}

extension CodexClaimSource {
  /// A tracked session as a claim source. Its folder is where it RUNS (`launchDirectory` — inside its
  /// own copy for an Own-copy agent), which is the `cwd` its Codex conversation records.
  public init(record: AgentSessionRecord, endedAt: Date?) {
    self.init(
      paneID: record.id, subscription: record.subscription, projectDirectory: record.launchDirectory,
      conversation: record.conversation, endedAt: endedAt)
  }
}

extension CodexClaims {
  /// The claims facing session `paneID` (a `subscription` session in `projectDirectory`): every
  /// conversation id held by another tracked session or a saved descriptor, plus the windows of other
  /// same-account, same-folder Codex sessions with no id yet (still running ones end at `now`).
  public static func gather(
    for paneID: UUID, subscription: Subscription, projectDirectory: String, tracked: [CodexClaimSource],
    saved: [AgentSessionDescriptor], now: Date
  ) -> CodexClaims {
    let others = tracked.filter { $0.paneID != paneID }
    let trackedIDs = others.compactMap { $0.conversation?.sessionID }
    let savedIDs = saved.filter { $0.id != paneID }.compactMap { $0.conversation?.sessionID }
    let folder = CodexConversationLocator.normalizedFolder(projectDirectory)
    let windows = others.compactMap { other -> DateInterval? in
      guard other.subscription == subscription,
        CodexConversationLocator.normalizedFolder(other.projectDirectory) == folder,
        let conversation = other.conversation, conversation.sessionID == nil
      else { return nil }
      let end = max(conversation.startedAt, other.endedAt ?? now)
      return DateInterval(start: conversation.startedAt, end: end)
    }
    return CodexClaims(claimedIDs: Set(trackedIDs + savedIDs), competingWindows: windows)
  }
}
