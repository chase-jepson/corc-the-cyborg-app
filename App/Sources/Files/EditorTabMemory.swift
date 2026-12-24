import FileWorkspaceCore
import Foundation

/// Each recent project's tab list — paths and the active tab, never text — kept across relaunches
/// (`RememberedTabs`), in the app's defaults. Unsaved edits are never written anywhere but by Save.
@MainActor
final class EditorTabMemory {
  static let shared = EditorTabMemory(store: AppDefaults.store)

  private static let key = "commandos.editor.rememberedTabs"
  private let store: UserDefaults
  private var lists: [String: RememberedTabs]

  init(store: UserDefaults) {
    self.store = store
    lists = RememberedTabs.decode(store.data(forKey: Self.key))
  }

  func remembered(for projectID: String) -> RememberedTabs? {
    lists[projectID]
  }

  func remember(_ list: RememberedTabs, for projectID: String) {
    let stored = list.isEmpty ? nil : list
    guard lists[projectID] != stored else { return }
    lists[projectID] = stored
    save()
  }

  func forget(_ projectID: String) {
    guard lists.removeValue(forKey: projectID) != nil else { return }
    save()
  }

  /// Forgets every project not in `projectIDs` (the recents).
  func keepOnly(_ projectIDs: Set<String>) {
    let kept = lists.filter { projectIDs.contains($0.key) }
    guard kept.count != lists.count else { return }
    lists = kept
    save()
  }

  private func save() {
    store.set(RememberedTabs.encode(lists), forKey: Self.key)
  }
}
