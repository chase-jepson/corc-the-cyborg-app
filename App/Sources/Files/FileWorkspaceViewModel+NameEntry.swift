import Foundation

// Name entry for New File…, New Folder… and Rename…: the alert `FileTreeView` presents off
// `pendingNameOperation`, started from the tree's context menu or the menu bar.
extension FileWorkspaceViewModel {
  func beginNameOperation(_ operation: NameOperation) {
    nameOperationInput = operation.initialName
    pendingNameOperation = operation
  }

  func commitNameOperation() {
    guard let operation = pendingNameOperation else { return }
    let name = nameOperationInput.trimmingCharacters(in: .whitespacesAndNewlines)
    defer { pendingNameOperation = nil }
    guard !name.isEmpty else { return }
    switch operation {
    case .newFile(let directory): createFile(named: name, in: directory)
    case .newFolder(let directory): createFolder(named: name, in: directory)
    case .rename(let url): rename(url, to: name)
    }
  }

  func cancelNameOperation() {
    pendingNameOperation = nil
  }

  /// Menu-bar entry points (File > New File… / New Folder…): always target the project root, since the
  /// menu command has no notion of a selected tree row the way the tree's own context menu does.
  func beginNewFileAtRoot() { beginNameOperation(.newFile(in: project.url)) }
  func beginNewFolderAtRoot() { beginNameOperation(.newFolder(in: project.url)) }

  /// A tree operation that first collects a name from the user, via the alert `FileTreeView` presents
  /// off `pendingNameOperation`. Shared between the tree's own context-menu-triggered flow and the menu
  /// bar's "New File…" / "New Folder…" commands so both routes go through the same alert.
  enum NameOperation: Equatable {
    case newFile(in: URL)
    case newFolder(in: URL)
    case rename(URL)

    /// The name the alert's text field starts with — empty for new items, the current name for rename.
    var initialName: String {
      switch self {
      case .newFile, .newFolder: return ""
      case .rename(let url): return url.lastPathComponent
      }
    }
  }
}
