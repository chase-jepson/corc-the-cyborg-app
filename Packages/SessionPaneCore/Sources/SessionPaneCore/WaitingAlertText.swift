import Foundation

/// The words of a "waiting on you" notification. The body names the project, and the branch when the
/// agent runs in its own copy — several copies of one project otherwise read the same.
public enum WaitingAlertText {
  public static func title(for metadata: SessionPaneMetadata) -> String {
    "\(metadata.label) is waiting on you"
  }

  /// Settings ▸ Notifications & Usage, under "Notify when an agent is waiting" — in Help's words
  /// (Notifications topic): since 2026-09-30 alerts also come while Corc is in front, for agents
  /// you can't see.
  public static let settingsFooter =
    "Posts a notification when an agent goes quiet and is probably waiting on you. While Corc is the "
    + "active app, it comes only for agents you can't see: in another project, hidden behind a maximized "
    + "session or the Single layout, or in a minimized or closed window. Turning this off also removes "
    + "those already shown."

  public static func body(for metadata: SessionPaneMetadata) -> String {
    let project = URL(fileURLWithPath: metadata.projectID).lastPathComponent
    guard let branch = metadata.worktreeBranch else { return project }
    return "\(project) · \(branch)"
  }
}
