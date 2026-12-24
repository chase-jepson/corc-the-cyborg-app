import AppKit
import FileWorkspaceCore

/// The standard "save your changes?" alert, shown before the app quits — about every project's unsaved
/// tabs — or a project leaves Recents. What each answer does is `UnsavedChangesResolution`, and the
/// buttons with their keys and order are `UnsavedChangesChoice.promptButtons` (both tested in
/// FileWorkspaceCore); this only asks, saves through the workspaces, and reports.
@MainActor
enum UnsavedChangesAlert {
  /// True when the quit or removal may go ahead: nothing is unsaved, the user chose Don't Save, or Save
  /// All saved every file. Cancel — or any file Save All could not save — returns false.
  static func confirm(_ workspaces: [FileWorkspaceViewModel], action: UnsavedChangesAction) -> Bool {
    workspaces.forEach { $0.suspendAutoSave() }
    let files = workspaces.flatMap(\.unsavedFiles)
    guard !files.isEmpty else { return true }
    let resolution = UnsavedChangesResolution.resolve(ask(about: files, action: action)) {
      // Each failure names the project whose tab it was: a file open in two nested projects was named
      // after the closer one (QA pass 5 B4).
      workspaces.flatMap { workspace in workspace.saveAllDirty().map { $0.inProject(workspace.project.url) } }
    }
    switch resolution {
    case .proceed:
      return true
    case .stayOpen(let failures):
      if !failures.isEmpty {
        report(failures, action: action, projectRoots: workspaces.map(\.project.url))
      }
      workspaces.forEach { $0.resumeAutoSave() }
      return false
    }
  }

  private static func ask(about files: [UnsavedFile], action: UnsavedChangesAction) -> UnsavedChangesChoice {
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = UnsavedChangesText.question(for: files, action: action)
    alert.informativeText = UnsavedChangesText.details(for: files)
    for button in UnsavedChangesChoice.promptButtons {
      PromptButtonKey.bind(button.key, to: alert.addButton(withTitle: button.title))
    }
    let response = alert.runModal()
    return UnsavedChangesChoice.forButton(
      at: response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue)
  }

  private static func report(
    _ failures: [UnsavedSaveFailure], action: UnsavedChangesAction, projectRoots: [URL]
  ) {
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = UnsavedChangesText.failureTitle(for: action)
    alert.informativeText = UnsavedChangesText.failureDetails(failures, projectRoots: projectRoots)
    alert.addButton(withTitle: "OK")
    alert.runModal()
  }
}

/// Puts a prompt button's key on an alert button: Return, ⌘D or Esc.
@MainActor
enum PromptButtonKey {
  static func bind(_ key: TabClosePromptButton.Key, to button: NSButton) {
    switch key {
    case .returnKey:
      button.keyEquivalent = "\r"
    case .commandD:
      button.keyEquivalent = "d"
      button.keyEquivalentModifierMask = .command
    case .escape:
      button.keyEquivalent = "\u{1b}"
    }
  }
}
