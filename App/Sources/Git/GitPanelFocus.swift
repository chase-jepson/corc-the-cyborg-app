import Foundation
import Observation
import WorktreeCore

/// Which folder each project's Git panel is showing: your folder (no entry) or one agent's copy.
/// App-wide and put in the SwiftUI environment by `WorkspaceView`, so both the panel's "Showing:"
/// picker and a tile's "Show changes" can set it. The panel checks every choice against its live
/// `GitPanelLocations` list, so a stale or removed copy falls back to your folder.
@MainActor
@Observable
final class GitPanelFocus {
  private var chosen: [String: String] = [:]
  /// Commit messages being typed, per project and folder — the panel's view model is rebuilt on
  /// every folder switch, so a draft kept only there would be lost.
  @ObservationIgnored private var drafts = CommitDrafts()
  /// Changes / History, per project — survives the panel's rebuild on a folder switch.
  private var modes: [String: GitPanelMode] = [:]

  /// The folder picked for `projectID`; nil means your folder.
  func directory(for projectID: String) -> String? {
    chosen[projectID]
  }

  func show(_ directory: String?, for projectID: String) {
    chosen[projectID] = directory
  }

  /// Counts a tile's "Show Changes", so the workspace can bring the Git panel forward each time —
  /// also when the same copy is chosen again, and never merely because another project was opened.
  private(set) var revealRequests = 0

  func requestReveal() {
    revealRequests &+= 1
  }

  func draft(for key: CommitDrafts.Key) -> String {
    drafts.draft(for: key)
  }

  func setDraft(_ message: String, for key: CommitDrafts.Key) {
    drafts.setDraft(message, for: key)
  }

  func mode(for projectID: String) -> GitPanelMode {
    modes[projectID] ?? .changes
  }

  func setMode(_ mode: GitPanelMode, for projectID: String) {
    modes[projectID] = mode
  }
}
