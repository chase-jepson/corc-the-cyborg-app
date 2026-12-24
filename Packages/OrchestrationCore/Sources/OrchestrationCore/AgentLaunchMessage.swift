import Foundation
import SessionAllocation
import SessionPaneCore
import TerminalCore

/// Short plain-English text for a launch failure, shown in the launch views instead of
/// `String(describing: error)` (which printed type dumps like `unsupportedSubscription(...)`). Known
/// launch, launcher, terminal, and saved-session errors map to fixed sentences; anything else falls
/// back to its `localizedDescription`. `savedSessionsFile` (already home-abbreviated, see
/// `abbreviatingHome`) is named in saved-session errors so Chase can find the file.
public enum AgentLaunchMessage {
  public static func text(for error: Error, savedSessionsFile: String? = nil) -> String {
    switch error {
    case let error as AgentLaunchError: text(for: error)
    case let error as AgentResumeError: text(for: error)
    case let error as SessionLauncherError: text(for: error)
    case let error as AgentSessionDescriptorStoreError: text(for: error, savedSessionsFile: savedSessionsFile)
    case let error as OwnCopyLaunchError: text(for: error, savedSessionsFile: savedSessionsFile)
    case let error as PTYSessionError: text(for: error)
    case ProcessTreeControllerError.leaderIdentityUnavailable: "The program exited before it could be tracked."
    default: error.localizedDescription
    }
  }

  /// `path` with a leading `home` directory shown as `~` (only on a whole path-component match).
  public static func abbreviatingHome(_ path: String, home: String) -> String {
    guard !home.isEmpty, path == home || path.hasPrefix(home + "/") else { return path }
    return "~" + path.dropFirst(home.count)
  }

  private static func text(for error: AgentLaunchError) -> String {
    switch error {
    case .missingExecutablePath(let provider): notInstalled(provider)
    case .unsupportedSubscription(let subscription):
      "The \(displayName(subscription.provider)) \(subscription.workspace.rawValue.capitalized) account "
        + "isn't set up on this Mac."
    case .emptyModel: "Enter a model name."
    case .emptyProjectDirectory: "Open a project folder first."
    }
  }

  private static func text(for error: AgentResumeError) -> String {
    switch error {
    case .noConversationRecorded:
      "This session was saved by an older version of Corc, so its conversation can't be resumed. "
        + "Launch a new session instead."
    case .conversationNotFound(let provider):
      "\(displayName(provider)) has no saved conversation for this session. "
        + "It may have closed before you sent a message."
    case .ambiguousConversation(let provider):
      "More than one \(displayName(provider)) conversation started in this folder while this session ran. "
        + "Run \"\(provider.rawValue) resume\" in a terminal to pick one."
    case .conversationNotIdentified(let provider):
      "Corc couldn't tell which \(displayName(provider)) conversation this session had, so it won't guess. "
        + "Run \"\(provider.rawValue) resume\" in a terminal to pick one."
    case .conversationStillRunning(let provider):
      "This \(displayName(provider)) conversation is already running in Corc. Switch to its session instead."
    case .conversationOpenElsewhere(let provider):
      "This \(displayName(provider)) conversation is open in another \(displayName(provider)) window. "
        + "Close it there, then Relaunch."
    case .worktreeMissing(let branch):
      "This session ran in its own copy (\(branch)), and that copy's folder is gone. "
        + "Corc won't resume it in your main folder."
    case .worktreeRemoved(let branch):
      "This session's own copy (\(branch)) was removed, so its conversation can't be relaunched."
    }
  }

  private static func text(for error: SessionLauncherError) -> String {
    switch error {
    case .configuredExecutableUnusable(let path): "The program at \(path) can't be run."
    case .executableNotFoundOnPath(let command): "Couldn't find \"\(command)\" on this Mac."
    case .projectDirectoryMissing(let path): "The folder \(path) no longer exists."
    }
  }

  private static func text(for error: AgentSessionDescriptorStoreError, savedSessionsFile: String?) -> String {
    switch error {
    case .corruptData:
      savedSessionsFile.map { "The saved sessions file couldn't be read (\($0))." }
        ?? "The saved sessions file couldn't be read."
    case .unsupportedSchemaVersion:
      "The saved sessions file\(savedSessionsFile.map { " (\($0))" } ?? "") is from a newer version of Corc."
    }
  }

  private static func text(for error: OwnCopyLaunchError, savedSessionsFile: String?) -> String {
    switch error {
    case .savedSessionsUnreadable(let cause):
      "Own copy records the copy in the saved sessions file, so it can't start while that file is unusable. "
        + text(for: cause, savedSessionsFile: savedSessionsFile)
    case .failedLeavingCopy(let path, let cause):
      text(for: cause, savedSessionsFile: savedSessionsFile)
        + " The copy made for it at \(path) couldn't be removed safely, so it was kept."
    }
  }

  private static func text(for error: PTYSessionError) -> String {
    switch error {
    case .openptyFailed(let code), .forkptyFailed(let code):
      "Couldn't open a terminal for the program (\(reason(code)))."
    case .posixSpawnFailed(let code): "Couldn't start the program (\(reason(code)))."
    case .notStarted: "The session isn't running."
    case .alreadyStarted: "The session is already running."
    case .resizeFailed(let code): "Couldn't resize the terminal (\(reason(code)))."
    case .reapFailed: "Couldn't confirm how the program exited."
    case .identityMismatch: "The session's process changed unexpectedly, so it was left alone."
    case .writeFailed(let code): "Couldn't send input to the program (\(reason(code)))."
    case .writeTimedOut: "The program stopped reading its input, so Corc stopped sending it."
    }
  }

  /// The system's text for an errno, lowercased to sit inside a sentence ("permission denied").
  private static func reason(_ code: Int32) -> String {
    String(cString: strerror(code)).lowercased()
  }

  static func notInstalled(_ provider: Provider) -> String {
    "\(displayName(provider)) isn't installed on this Mac."
  }

  static func displayName(_ provider: Provider) -> String {
    provider.rawValue.capitalized
  }
}

extension AgentToolchain {
  /// The account a launch picker should show for `provider`: `current` while it is still available,
  /// otherwise the first available account, or `nil` when there is none — never an account this Mac
  /// does not have.
  public func workspaceSelection(for provider: Provider, keeping current: Workspace?) -> Workspace? {
    let available = workspaces(for: provider)
    if let current, available.contains(current) { return current }
    return available.first
  }

  /// Why `provider` cannot launch on this Mac (shown beside a disabled Launch button), or `nil` when
  /// it can.
  public func launchBlockedReason(for provider: Provider) -> String? {
    let executable = provider == .claude ? claudeExecutablePath : codexExecutablePath
    if executable.isEmpty { return AgentLaunchMessage.notInstalled(provider) }
    if workspaces(for: provider).isEmpty {
      return "No \(AgentLaunchMessage.displayName(provider)) account is set up on this Mac."
    }
    return nil
  }
}
