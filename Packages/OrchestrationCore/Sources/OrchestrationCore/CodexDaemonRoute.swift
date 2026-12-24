import Foundation

/// A Codex launch runs in the pane's own process (`--no-daemon`) or through Codex's background server.
/// Under `--no-daemon` the pane's process writes the rollout Corc reads and the `commandos` MCP
/// server is its own child, so the bridge's peer check proves each caller (C0b-1, C0b-3, A12). Through
/// the server none of that holds (not probed): such a launch is reads only — no writes, so nothing is
/// typed into it, no kickoff and no `commandos` server (C0b delta 11; corc1's ruling on review-cxw S5,
/// replacing "receive-only": until probed). Pure.
public enum CodexDaemonRoute {
  public static let readsOnlyReason =
    "Codex runs this session through its background server, so Corc only reads it: it types nothing into it and gives it no message tools."

  /// A Codex launch's parts: unchanged with `--no-daemon`; else reads only, with the reason to keep and
  /// log.
  public static func parts(
    _ parts: AutomationLaunchArguments.Parts, withoutDaemon: Bool
  ) -> (parts: AutomationLaunchArguments.Parts, readsOnlyReason: String?) {
    guard !withoutDaemon else { return (parts, nil) }
    var readsOnly = parts
    readsOnly.writes = false
    readsOnly.messages = false
    return (readsOnly, readsOnlyReason)
  }
}
