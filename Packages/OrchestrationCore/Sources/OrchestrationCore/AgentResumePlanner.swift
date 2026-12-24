import CommandOSShell
import Foundation
import SessionAllocation
import SessionPaneCore

/// How an agent launch starts its CLI conversation.
public enum AgentConversationLaunch: Sendable, Equatable {
  /// A fresh conversation. Claude is given `sessionID` up front so it can be resumed later; Codex
  /// cannot take one (its id is found afterwards, see `CodexConversationLocator`).
  case new(sessionID: UUID)
  /// Continue an existing conversation.
  case resume(sessionID: String)

  /// It continues a conversation, so that conversation has turns from before this launch.
  public var isResume: Bool {
    if case .resume = self { return true }
    return false
  }
}

/// Why Relaunch could not resume. Relaunch never falls back to a fresh conversation (Chase ruling
/// 2026-09-24) — each case becomes a plain message instead.
public enum AgentResumeError: Error, Equatable, Sendable {
  /// Saved before Corc recorded conversations (descriptor schema v1).
  case noConversationRecorded
  /// No saved conversation exists for this session (e.g. it exited before the first message).
  case conversationNotFound(Provider)
  /// More than one Codex conversation started in this folder while the session ran.
  case ambiguousConversation(Provider)
  /// The Codex conversation was never identified while the session ran, and its exit time is unknown —
  /// searching up to "now" could pick a later conversation, so this refuses instead.
  case conversationNotIdentified(Provider)
  /// A live Corc session is running this conversation right now; a second process on it would
  /// write over the first one's turns.
  case conversationStillRunning(Provider)
  /// Another process (e.g. a Codex window outside Corc) has this conversation open. Resuming
  /// it anyway makes Codex offer a fork into a new conversation, so this refuses instead.
  case conversationOpenElsewhere(Provider)
  /// The agent ran in its own copy, and that copy's folder is gone. Never resumed in the main folder
  /// instead: the conversation's files and branch are in the copy.
  case worktreeMissing(branch: String)
  /// The agent's own copy was removed from the Worktrees sheet (O1: removal is final).
  case worktreeRemoved(branch: String)
}

/// Pure decision: which conversation id to resume for a finished agent session. File lookups are
/// injected so this stays testable; `AgentLauncher` passes the real locators.
public struct AgentResumePlanner: Sendable {
  public init() {}

  /// - Parameters:
  ///   - endedAt: when the session's process exited — the end of the Codex search window; nil when
  ///     unknown (e.g. a session saved by an earlier app run), which never widens to "now".
  ///   - liveConversationIDs: conversations running in a live Corc session right now — resuming
  ///     one of them is refused.
  ///   - claudeTranscriptExists: does Claude have a saved conversation with this id?
  ///   - codexClaims: what rules a Codex conversation out (see `CodexClaims`); a throw (e.g. the saved
  ///     sessions file is unreadable) fails the relaunch rather than searching without it.
  ///   - codexMetas: Codex rollout metadata to search when the id is not yet known.
  public func resumeSessionID(
    provider: Provider, conversation: AgentConversation?, projectDirectory: String, endedAt: Date?,
    liveConversationIDs: Set<String>, claudeTranscriptExists: (String) -> Bool,
    codexClaims: () throws -> CodexClaims, codexMetas: () -> [CodexSessionMeta]
  ) throws -> String {
    let sessionID = try conversationID(
      provider: provider, conversation: conversation, projectDirectory: projectDirectory, endedAt: endedAt,
      claudeTranscriptExists: claudeTranscriptExists, codexClaims: codexClaims, codexMetas: codexMetas)
    guard !liveConversationIDs.contains(sessionID) else {
      throw AgentResumeError.conversationStillRunning(provider)
    }
    return sessionID
  }

  private func conversationID(
    provider: Provider, conversation: AgentConversation?, projectDirectory: String, endedAt: Date?,
    claudeTranscriptExists: (String) -> Bool, codexClaims: () throws -> CodexClaims,
    codexMetas: () -> [CodexSessionMeta]
  ) throws -> String {
    guard let conversation else { throw AgentResumeError.noConversationRecorded }
    switch provider {
    case .claude:
      guard let sessionID = conversation.sessionID, claudeTranscriptExists(sessionID) else {
        throw AgentResumeError.conversationNotFound(.claude)
      }
      return sessionID
    case .codex:
      if let sessionID = conversation.sessionID { return sessionID }
      guard let endedAt else { throw AgentResumeError.conversationNotIdentified(.codex) }
      let claims = try codexClaims()
      switch CodexConversationLocator.match(
        codexMetas(), projectDirectory: projectDirectory, from: conversation.startedAt, until: endedAt,
        claims: claims)
      {
      case .found(let sessionID): return sessionID
      case .none: throw AgentResumeError.conversationNotFound(.codex)
      case .ambiguous: throw AgentResumeError.ambiguousConversation(.codex)
      }
    }
  }

  /// Where a relaunch runs: inside the agent's own copy when it had one — which must still exist
  /// (`.worktreeMissing` otherwise; never the main folder) — else the project folder.
  /// A copy marked removed (`isWorktreeRemoved`) is refused even if a folder exists at its path.
  public static func resumeDirectory(
    project: ProjectContext, worktree: AgentWorktree?, isWorktreeRemoved: Bool = false,
    directoryExists: (String) -> Bool
  ) throws -> String {
    guard let worktree else { return project.url.path }
    guard !isWorktreeRemoved else { throw AgentResumeError.worktreeRemoved(branch: worktree.branch) }
    guard directoryExists(worktree.launchDirectory) else {
      throw AgentResumeError.worktreeMissing(branch: worktree.branch)
    }
    return worktree.launchDirectory
  }

  /// Whether a saved session is running right now — it is itself a running agent, or a live pane holds
  /// its conversation. Internal: the app asks `OwnCopyLaunches.liveDescriptorIDs`, which passes the
  /// right `runningAgentIDs`.
  /// - Parameter runningAgentIDs: the live panes AND the Own-copy launches in progress
  ///   (`OwnCopyLaunches.runningAgentIDs`): a launch saves its session before its pane is live, and a
  ///   relaunch then would start a second process in the same copy.
  static func isLive(
    _ descriptor: AgentSessionDescriptor, runningAgentIDs: Set<UUID>, liveConversationIDs: Set<String>
  ) -> Bool {
    if runningAgentIDs.contains(descriptor.id) { return true }
    guard let sessionID = descriptor.conversation?.sessionID else { return false }
    return liveConversationIDs.contains(sessionID)
  }
}
