import FileWorkspaceCore

/// Removing a project from Recents (Remove from Recents, Clear Recent Projects) drops its remembered
/// tabs, and with them every unsaved edit. This asks first — the same Save All / Don't Save / Cancel as
/// quitting — and Cancel removes nothing. Switching projects never asks: it loses nothing.
@MainActor
enum ProjectRemovalGuard {
  /// True when `projectIDs` may leave Recents: nothing unsaved, Don't Save, or Save All saved it all.
  static func allowsRemoving(_ projectIDs: [String]) -> Bool {
    let leaving = projectIDs.compactMap(FileWorkspaceViewModel.existing)
    return UnsavedChangesAlert.confirm(leaving, action: .removeFromRecents)
  }
}
