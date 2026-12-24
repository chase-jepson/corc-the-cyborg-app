import AppKit
import SessionAllocation
import SnapshotCore
import SwiftUI

/// The real views each surface's window shows, built the way its scene builds them
/// (`CommandOSApp.body`), in the window the scene would give them.
@MainActor
enum SnapshotSurfaces {
  /// Help's ideal size (`HelpView`).
  static let helpSize = NSSize(width: 920, height: 680)

  static func window(
    for shot: SnapshotShot, model: AppModel, scale: CGFloat, appearance: NSAppearance?
  ) -> SnapshotWindow {
    switch shot.surface {
    case .workspace:
      let size = shot.size.map { NSSize(width: $0.width, height: $0.height) }
      let workspace = ContentView().frame(minWidth: ContentView.minimumWidth, minHeight: 600)
      return SnapshotWindow.hosting(root(workspace, model: model), contentSize: size, scale: scale, appearance: appearance)
    case .settingsGeneral: return settings(.general, model: model, scale: scale, appearance: appearance)
    case .settingsAgents: return settings(.agents, model: model, scale: scale, appearance: appearance)
    case .settingsAutomation: return settings(.automation, model: model, scale: scale, appearance: appearance)
    case .settingsTerminal: return settings(.terminal, model: model, scale: scale, appearance: appearance)
    case .settingsEditor: return settings(.editor, model: model, scale: scale, appearance: appearance)
    case .settingsNotifications: return settings(.notifications, model: model, scale: scale, appearance: appearance)
    case .settingsCorc: return settings(.corc, model: model, scale: scale, appearance: appearance)
    case .help:
      let window = SnapshotWindow.hosting(
        root(HelpView(), model: model), contentSize: helpSize, scale: scale, appearance: appearance)
      window.title = "Corc the Cyborg Help"
      return window
    case .playbooks:
      // At each spec size (720 × 480 is its minimum); the spec's `commandos.snapshot.playbooks` default
      // picks `FakePlaybooks`' data.
      let size = shot.size.map { NSSize(width: $0.width, height: $0.height) }
      let window = SnapshotWindow.hosting(
        root(PlaybooksView(), model: model), contentSize: size, scale: scale, appearance: appearance)
      window.title = "Playbooks"
      return window
    case .launchAsk:
      return SnapshotWindow.hosting(
        root(launchAsks, model: model), contentSize: nil, scale: scale, appearance: appearance)
    }
  }

  /// The New Session form with the ask (R11–R14), three states side by side: Claude signed out with
  /// "Use Codex" and its checkbox; Claude signed out after a "Use Codex" click found Codex signed out
  /// (R13); Codex not installed, with Claude not ready either, so no second button. Launch is off in
  /// each: an ask shows (review-ask MED b).
  private static var launchAsks: some View {
    HStack(alignment: .top, spacing: 16) {
      launchAsk(.claude, .signedOut, switchTo: .codex, notes: [])
      launchAsk(
        .claude, .signedOut, switchTo: .codex,
        notes: [.init(text: "Codex is signed out. This session stays on Claude.", isWarning: true)])
      launchAsk(.codex, .notInstalled, switchTo: nil, notes: [])
    }
    .padding()
    .background(.background)
  }

  private static func launchAsk(
    _ provider: Provider, _ readiness: AccountReadiness, switchTo: Provider?, notes: [NewSessionForm.Note]
  ) -> some View {
    NewSessionForm(
      kind: .constant(.agent), commandName: .constant("zsh"), provider: .constant(provider),
      accounts: [.personal], account: .constant(.personal), accountTitle: { $0.displayName },
      model: .constant(provider == .claude ? "opus" : "gpt-6-sol"), location: .constant(.yourFolder),
      isFolderOccupied: false, copyName: .constant(""),
      providerStart: LaunchProviderAsk(provider: provider, readiness: readiness, switchTo: switchTo).map { .ask($0) }
        ?? .quiet,
      defaultProvider: .claude, canSignIn: true, onFix: {}, onStartOnOther: { _ in }, notes: notes,
      canLaunch: false, onLaunch: {})
  }

  /// The `Settings` scene shows a `TabView` as a preferences window: one toolbar button per tab, the
  /// selected tab's title in the title bar. Hosted in a plain window, the same `TabView` only shows an
  /// overflow button, so the snapshot builds that window from AppKit's toolbar tab controller, with
  /// each tab's real content (`SettingsView.content(for:)`).
  private static func settings(
    _ selected: SettingsView.Tab, model: AppModel, scale: CGFloat, appearance: NSAppearance?
  ) -> SnapshotWindow {
    let tabs = NSTabViewController()
    tabs.tabStyle = .toolbar
    // The tabs the real window shows; a tab it does not show appears only in its own shot.
    let shown = SettingsView.shownTabs + (SettingsView.shownTabs.contains(selected) ? [] : [selected])
    for tab in shown {
      let content = SettingsView.content(for: tab).frame(width: SettingsView.width, height: settingsHeight)
      let controller = NSHostingController(rootView: root(content, model: model))
      controller.sizingOptions = [.preferredContentSize]
      controller.title = tab.title
      let item = NSTabViewItem(viewController: controller)
      item.label = tab.title
      item.image = NSImage(systemSymbolName: tab.systemImage, accessibilityDescription: tab.title)
      tabs.addTabViewItem(item)
    }
    tabs.selectedTabViewItemIndex = shown.firstIndex(of: selected) ?? 0
    return SnapshotWindow.showing(tabs, contentSize: nil, scale: scale, appearance: appearance, toolbarStyle: .preference)
  }

  /// The spec's `defaults` key for a taller Settings window, in points.
  static let settingsHeightKey = "commandos.snapshot.settingsHeight"

  /// The Settings window's height, or a taller one from the spec's `commandos.snapshot.settingsHeight`
  /// default, so one shot shows a long tab (Automation) whole. The real window scrolls such a tab.
  private static var settingsHeight: CGFloat {
    let height = AppDefaults.store.integer(forKey: settingsHeightKey)
    return height > Int(SettingsView.height) ? CGFloat(height) : SettingsView.height
  }

  /// The same themed root the scenes use (themes plan A7a), so a shot shows the theme.
  private static func root(_ view: some View, model: AppModel) -> AnyView {
    AnyView(ThemedWindowRoot(theme: model.theme) { view.environment(model).defaultAppStorage(AppDefaults.store) })
  }
}
