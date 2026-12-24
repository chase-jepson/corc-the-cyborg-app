import AppKit
import Foundation
import SessionPaneCore
import TerminalCore

/// ⌘-click on a file path in a pane (#72 slice 2, CT-261): inside the pane's project → Corc's editor,
/// at the line the text names; outside it → Finder. The decision is `TerminalPathPolicy`; this is glue.
/// Nothing here logs a path.
@MainActor
enum TerminalPathOpener {
  /// Does what ⌘-click on `text` in `pane` should do; nothing when no file or folder is there.
  static func open(_ text: String, in pane: SessionPane) {
    let workspace = FileWorkspaceViewModel.existing(pane.metadata.projectID)
    let context = TerminalPathContext(
      paneFolder: URL(fileURLWithPath: pane.request.projectDirectory),
      projectRoot: workspace?.project.url,
      home: URL(fileURLWithPath: NSHomeDirectory()))
    guard let action = TerminalPathPolicy.action(for: text, in: context) else { return }
    switch action {
    case .revealInFinder(let url):
      NSWorkspace.shared.activateFileViewerSelecting([url])
    case .openInEditor(let url, let line, _):
      // No editor for this project yet: Finder shows the file instead.
      guard let workspace else {
        NSWorkspace.shared.activateFileViewerSelecting([url])
        return
      }
      workspace.open(url)
      guard let line, workspace.activeBuffer?.url == url else { return }
      workspace.goToLineInput = String(line)
      workspace.commitGoToLine()
    }
  }
}
