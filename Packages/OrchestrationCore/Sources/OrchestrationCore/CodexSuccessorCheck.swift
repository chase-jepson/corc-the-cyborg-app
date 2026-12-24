import Foundation

/// Whether a Codex successor (Rotate Now, Rotate To, a failover) can start unseen in a hidden pane. Pure:
/// the App gathers the facts.
///
/// - Without `--no-daemon` (a CLI that doesn't offer the flag, or one Corc couldn't ask), Codex's
///   background server runs the conversation: the pane's process holds no rollout, its MCP server runs
///   outside the pane's tree (C0b delta 11), and nothing Corc reads would show the successor's first
///   turn (review-cxw S4).
/// - In a folder the account's Codex config does not trust, Codex waits at its trust dialog, where Enter
///   trusts the folder and saves it (C0b delta 9).
public enum CodexSuccessorCheck {
  public static let cannotRunHidden = "This Codex version can't run a hidden successor safely."

  /// nil when it may start. `folderRefusal`: why the folder is not trusted (`CodexProjectTrust.refusal`),
  /// nil when it is.
  public static func refusal(runsWithoutDaemon: Bool, folderRefusal: String?) -> String? {
    guard runsWithoutDaemon else { return cannotRunHidden }
    return folderRefusal
  }
}
