import CommandOSShell
import Foundation

/// Panes to focus when their project's Sessions view next shows (R15's "Go to “A”"): a project's grid is
/// built when the project opens, so a request made before the switch waits here for it. One per project;
/// a newer request replaces an older one.
@MainActor
final class PaneFocusRequests {
  private var requests: [ProjectContext.ID: UUID] = [:]

  func request(_ paneID: UUID, in projectID: ProjectContext.ID) {
    requests[projectID] = paneID
  }

  /// The pane to focus in `projectID`, once: taking it removes it.
  func take(for projectID: ProjectContext.ID) -> UUID? {
    requests.removeValue(forKey: projectID)
  }
}
