import AppKit
import SwiftUI
import ThemeCoreSwiftUI

/// The Playbooks window (Window ▸ Playbooks, the toolbar's Playbooks button): every playbook of every
/// recent project, its controls, runs and findings (plan §3.11; lane PB4 owns this body).
struct PlaybooksView: View {
  static let windowID = "playbooks"
  /// Plan §3.11: 720 × 480 pt at least.
  static let minimumSize = CGSize(width: 720, height: 480)

  @Environment(AppModel.self) private var model

  var body: some View {
    // `model.playbooks` is set once, when the model is built, so this never flips at runtime.
    Group {
      if let playbooks = model.playbooks {
        PlaybooksWindow(playbooks: playbooks)
      } else {
        ContentUnavailableView("Playbooks are not available", systemImage: "checklist")
          .cockpitContentForeground()
      }
    }
    .frame(
      minWidth: Self.minimumSize.width, idealWidth: 920, minHeight: Self.minimumSize.height, idealHeight: 680)
    // Never restored at launch, so a relaunch cannot bring it back without the workspace window.
    .background(HostWindowReader { $0.isRestorable = false })
  }
}
