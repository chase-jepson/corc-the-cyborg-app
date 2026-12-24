import SwiftUI

/// The Corc dev cockpit. A native macOS app for directing Claude/Codex agents on Chase's
/// projects — this is the WS-A shell: window, navigation, project open/switch, and the seam slots the
/// feature lanes fill. Launched by `CommandOSMain`.
struct CommandOSApp: App {
  /// Quit hooks: the unsaved-tabs alert, and ending every session's processes (`AppDelegate`).
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  @State private var model: AppModel

  static let workspaceWindowID = "workspace"

  init() {
    let model = AppModel()
    _model = State(initialValue: model)
    AppDelegate.appModel = model  // quit stops its usage monitor
  }

  var body: some Scene {
    // One workspace window, never a second: a second window would re-parent the app-wide terminal
    // views and blank the first window's cells. As a `Window` it has no File ▸ New Window, and
    // Window ▸ Corc the Cyborg reopens it after ⌘W while sessions keep running.
    Window("Corc the Cyborg", id: Self.workspaceWindowID) {
      ThemedWindowRoot(theme: model.theme) {
        ContentView()
          .environment(model)
          .frame(minWidth: ContentView.minimumWidth, minHeight: 600)
      }
    }
    .defaultSize(width: 1280, height: 820)
    // The project dropdown sits inline with the toolbar (macOS window checklist).
    .windowToolbarStyle(.unified)
    .commands {
      // View ▸ Show/Hide Sidebar, as the toolbar's sidebar button.
      SidebarCommands()
      CommandGroup(after: .newItem) {
        CatalogMenuButton(.openProject) { model.openProjectViaPanel() }
          // Opening a project switches to it, which would drop a sheet that is up.
          .disabled(model.mainWindowSheets.isSheetUp)
      }
      ProjectCommands(model: model)
      FileWorkspaceCommands(sheets: model.mainWindowSheets)
      SessionGridCommands(sheets: model.mainWindowSheets)
      CommandGroup(replacing: .help) { HelpCommands() }
      // No menu item: holds the menu bar's openWindow, so a playbook notification click opens the
      // Playbooks window even with every window closed.
      PlaybookRevealCommands()
      // No menu item: holds the menu bar's openWindow, so Corc can reopen a closed workspace window.
      CorcPanelCommands(model: model)
      #if DEBUG
        // Debug ▸ Simulate Usage Limit, Simulate Full Context… (core-three §10, V1); a Release build has
        // no such menu.
        DebugSimulationCommands(model: model)
      #endif
    }

    // The menu bar icon (#85); Settings ▸ General's switch inserts and removes it.
    CorcMenuBarExtra(model: model)

    Settings {
      ThemedWindowRoot(theme: model.theme) {
        SettingsView()
          .environment(model)
      }
    }

    Window("Corc the Cyborg Help", id: HelpView.windowID) {
      ThemedWindowRoot(theme: model.theme) {
        HelpView()
          .environment(model)
      }
    }
    .defaultSize(width: HelpView.windowDefaultWidth, height: HelpView.windowDefaultHeight)
    .windowResizability(.contentMinSize)

    // Saved, scheduled audits of every recent project (unpublished plan "playbooks" §3.11):
    // Window ▸ Playbooks and the workspace toolbar's Playbooks button open it.
    Window("Playbooks", id: PlaybooksView.windowID) {
      ThemedWindowRoot(theme: model.theme) {
        PlaybooksView()
          .environment(model)
      }
    }
  }
}
