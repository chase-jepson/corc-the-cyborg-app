import AppKit
import SwiftUI

/// Bringing the workspace window back (plan §4.7; `CorcWorkspaceWindowShowing`).
extension CorcPanelService {
  /// The scene id the menu bar's `openWindow` opens.
  static let workspaceSceneID = CorcWorkspaceWatch.sceneID

  /// From `CorcPanelCommands`, whenever SwiftUI builds the commands: the menu bar's `openWindow` outlives every
  /// window, so a closed workspace window can still be reopened.
  func useWindowOpener(_ action: OpenWindowAction) {
    openWindow = action
  }

  /// Deminiaturize the workspace window, or reopen it when closed, then order it front.
  func showWorkspaceWindow() {
    workspace?.refresh()
    let window = workspace?.window ?? NSApp.windows.first(where: { $0.identifier?.rawValue.localizedCaseInsensitiveContains(Self.workspaceSceneID) == true })
    if let window, window.isMiniaturized {
      window.deminiaturize(nil)
    } else if window?.isVisible != true {
      openWindow?(id: Self.workspaceSceneID)
    }
    NSApp.activate()
    // A reopened window appears on the next turn: order whichever window is the workspace's front then.
    Task { @MainActor [weak self] in
      self?.workspace?.refresh()
      self?.workspace?.window?.makeKeyAndOrderFront(nil)
    }
  }
}
