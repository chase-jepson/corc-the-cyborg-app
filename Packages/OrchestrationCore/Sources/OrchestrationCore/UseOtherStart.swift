import Foundation

/// Where an ask's "Use <other>" starts its NEW session (R23): in a new Own copy, or in the project's folder.
public enum UseOtherPlace: Sendable, Equatable {
  case ownCopy
  case folder
}

/// What an ask's "Use <other>" does (R23) — a grid cell's Relaunch ask's, or History's Resume ask's (CT-151): a
/// new Own copy for an agent that ran in one, which no other agent works in; else the project's folder, after
/// New Session's shared-folder question while another live agent works there (P7, review-hres S7). The
/// question's Use Own Copy fits too: the new session starts a new conversation.
public enum UseOtherStart: Sendable, Equatable {
  case at(UseOtherPlace)
  /// New Session's question first (`WorkspaceOverlap`); only an answer starts the session, at the place it names.
  case confirmSharedFolder

  /// `liveLaunchDirectories`: the folders of the agents that run now — never the exited session a cell's
  /// ask is about, whose place the new session takes. History's running session counts: the new session
  /// starts beside it.
  public static func of(inOwnCopy: Bool, folder: String, liveLaunchDirectories: [String]) -> UseOtherStart {
    if inOwnCopy { return .at(.ownCopy) }
    return WorkspaceOverlap.isOccupied(folder, byAnyOf: liveLaunchDirectories) ? .confirmSharedFolder : .at(.folder)
  }
}
