import SwiftUI

/// Exposes the currently-focused project's file workspace to the app's menu bar. The app is a single
/// window with one project visible at a time (`AppModel.selection` picks it), so `FileWorkspaceScope`
/// publishes its `FileWorkspaceViewModel` via `.focusedSceneValue` whenever it exists — the value tracks
/// project switches automatically since a fresh view model is built per `project.id` and republished.
struct FileWorkspaceFocusedValueKey: FocusedValueKey {
  typealias Value = FileWorkspaceViewModel
}

extension FocusedValues {
  var fileWorkspace: FileWorkspaceViewModel? {
    get { self[FileWorkspaceFocusedValueKey.self] }
    set { self[FileWorkspaceFocusedValueKey.self] = newValue }
  }
}

/// The menu-bar commands for WS-C (files/editor): New File/Folder, Save, Save As…, Find, Find in
/// Project, Quick Open, and Close Tab. Each routes to the focused project's `FileWorkspaceViewModel` via `@FocusedValue`
/// rather than a per-view hidden `.keyboardShortcut` button, so the shortcut fires no matter which pane
/// in the window currently has keyboard focus — the bug two prior lanes flagged. Every item is disabled
/// when no workspace is focused (no project open). Save As… is also off while the workspace window has
/// a sheet up (`MainWindowSheets`): its panel would queue behind the sheet.
struct FileWorkspaceCommands: Commands {
  let sheets: MainWindowSheets
  @FocusedValue(\.fileWorkspace) private var workspace

  var body: some Commands {
    CommandGroup(after: .newItem) {
      Divider()
      Button("New File…") { workspace?.beginNewFileAtRoot() }
        .disabled(workspace == nil)
      Button("New Folder…") { workspace?.beginNewFolderAtRoot() }
        .disabled(workspace == nil)
    }

    // File ▸ Save and Save As… go after the system's Close and Close All. Never `replacing: .saveItem`:
    // that deletes them, and ⌘W with no tab open then no longer closes a window (`FileMenuSourceTests`).
    CommandGroup(after: .saveItem) {
      CatalogMenuButton(.save) { workspace?.save() }
        .disabled(workspace?.canSave != true)
      CatalogMenuButton(.saveAs) { workspace?.saveActiveTabAs() }
        .disabled(workspace?.canSaveAs != true || sheets.isSheetUp)
    }

    // Titles and keys come from `ShortcutCatalog`, which Help ▸ Keyboard Shortcuts prints.
    CommandMenu("Find") {
      CatalogMenuButton(.find) { workspace?.showFind() }
        .disabled(workspace?.activeBuffer == nil)
      CatalogMenuButton(.findNext) { workspace?.findNext() }
        .disabled(workspace?.activeBuffer == nil)
      CatalogMenuButton(.findPrevious) { workspace?.findPrevious() }
        .disabled(workspace?.activeBuffer == nil)
      Divider()
      CatalogMenuButton(.findInProject) { workspace?.showProjectSearch() }
        .disabled(workspace == nil)
    }

    CommandMenu("Go") {
      CatalogMenuButton(.quickOpen) { workspace?.presentQuickOpen() }
        .disabled(workspace == nil)
      CatalogMenuButton(.goToLine) { workspace?.presentGoToLine() }
        .disabled(workspace?.activeBuffer == nil)
    }

    // ⌘W is already the system-provided File ▸ Close. It sits in the `.saveItem` group, which must stay
    // (see File ▸ Save above), so binding ⌘W on this item too would race the standard Close for the
    // same key equivalent. The existing per-view hidden button in `EditorPaneView` already closes the
    // active tab correctly whenever the editor has focus, so it stays as the ⌘W path (see its doc
    // comment). This item exists for menu-bar discoverability and mouse/click access from anywhere,
    // deliberately unbound.
    CommandGroup(after: .windowArrangement) {
      Button("Close Tab") { workspace?.closeActiveTab() }
        .disabled(workspace?.canCloseTab != true)
    }
  }
}
