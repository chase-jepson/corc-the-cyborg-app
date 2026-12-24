import CommandOSShell
import SwiftUI

/// WS-C — the file workspace conformer. `environment` is accepted to match the shared init shape the
/// other lanes use (WS-B's session launcher, WS-D's git panel) but isn't needed here yet: browsing,
/// editing, and saving files is pure Foundation/AppKit I/O with no child processes to launch. Kept for
/// symmetry with `AppModel.wireLaneConformers()`'s one-line-per-lane wiring.
///
/// The main window does not ask this conformer for its view: its sidebar's tree and search and its
/// editor live in two columns but share one model, so `ContentView`/`WorkspaceView` build on
/// `FileWorkspaceScope` directly. This keeps the seam's single-view form (`FileWorkspaceRootView`).
struct FileWorkspace: FileWorkspaceProviding {
  private let environment: ProcessLaunchEnvironment

  init(environment: ProcessLaunchEnvironment) {
    self.environment = environment
  }

  func fileWorkspace(for project: ProjectContext) -> AnyView {
    AnyView(FileWorkspaceRootView(project: project))
  }
}
