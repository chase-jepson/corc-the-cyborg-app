import AppKit
import SessionPaneCore
import SettingsCore
import SwiftUI

/// The menu bar icon (#85): Corc's head while the app runs, badged while an agent waits on you. Its rows come
/// from the pure, tested `MenuBarMenu`; this view only draws them and runs their actions. Settings ▸ General's
/// "Show Corc in the menu bar" inserts and removes it.
struct CorcMenuBarExtra: Scene {
  let model: AppModel

  var body: some Scene {
    @Bindable var settings = model.settings
    MenuBarExtra(isInserted: $settings.showsMenuBarIcon) {
      CorcMenuBarMenu(model: model)
    } label: {
      Image(MenuBarMenu.assetName(for: model.menuBarPanes.panes))
        .renderingMode(.original)
    }
    .menuBarExtraStyle(.menu)
  }
}

private struct CorcMenuBarMenu: View {
  let model: AppModel
  @Environment(\.openSettings) private var openSettings

  var body: some View {
    let items = MenuBarMenu.items(panes: model.menuBarPanes.panes, isCorcShown: model.settings.showsCorc)
    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
      row(item)
    }
  }

  @ViewBuilder
  private func row(_ item: MenuBarMenuItem) -> some View {
    switch item {
    case .separator:
      Divider()
    case .waitingPane(let id, let title):
      Button(title) { model.showWaitingPane(id) }
    case .toggleCorc(let title):
      Button(title) { model.settings.showsCorc.toggle() }
    case .openCorc:
      Button(MenuBarMenu.openCorcTitle) { model.corc?.panel.showWorkspaceWindow() }
    case .settings:
      Button(MenuBarMenu.settingsTitle) {
        NSApp.activate()
        openSettings()
      }
    case .quit:
      Button(MenuBarMenu.quitTitle) { NSApp.terminate(nil) }
    }
  }
}

extension AppModel {
  /// A waiting row: the workspace window forward, the pane's project shown, the pane focused — the path Corc's
  /// "Show" takes (`CorcAskDispatcher.showPane`).
  func showWaitingPane(_ id: UUID) {
    corc?.panel.showWorkspaceWindow()
    guard let pane = agentLauncher?.pane(id) else { return }
    let projectID = pane.metadata.projectID
    if recentProjects.contains(where: { $0.id == projectID }) {
      select(projectID)
    } else {
      open(URL(fileURLWithPath: projectID, isDirectory: true))
    }
    (sessionHost as? SessionsLane)?.requestFocus(id, in: projectID)
  }
}
