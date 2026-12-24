import Foundation

/// What `ProjectWorkspaces` reads from one project's file workspace: whose it is, and its open tabs.
@MainActor
public protocol ProjectTabsHolding: AnyObject {
  var projectID: String { get }
  /// The project's folder, so each unsaved file is named by its path inside the project.
  var projectRoot: URL { get }
  var tabs: EditorTabs { get }
}

extension ProjectTabsHolding {
  /// The open files with unsaved edits, in tab order, named for the unsaved-changes alert.
  public var unsavedFiles: [UnsavedFile] {
    tabs.dirtyURLs.map { UnsavedFile(url: $0, projectRoot: projectRoot) }
  }
}

/// One file workspace per project, kept while the app runs. Editor tabs are remembered per project
/// (owner ruling 2026-10-01): switching projects closes nothing and asks nothing, and each project
/// comes back with its tabs, its active tab and its unsaved edits. So quitting must ask about EVERY
/// project's unsaved tabs, not just the open one's: `all` is what it asks about.
///
/// A workspace leaves in two ways only. `discard`, after the user answered for its unsaved tabs (Remove
/// from Recents: Save All or Don't Save). `keepOnly`, for projects that left the list without being
/// asked about (the recents cap): it never drops a workspace with unsaved edits, so no path loses typed
/// text without a question.
@MainActor
public final class ProjectWorkspaces<Workspace: ProjectTabsHolding> {
  private var workspaces: [Workspace] = []

  public init() {}

  /// Every project's workspace, in the order each was first opened.
  public var all: [Workspace] { workspaces }

  /// `projectID`'s workspace as it was left — tabs, active tab and unsaved edits — or, the first time,
  /// a new one from `make`.
  public func workspace(for projectID: String, make: () -> Workspace) -> Workspace {
    if let existing = existing(projectID) { return existing }
    let made = make()
    workspaces.append(made)
    return made
  }

  /// `projectID`'s workspace, if it has one.
  public func existing(_ projectID: String) -> Workspace? {
    workspaces.first { $0.projectID == projectID }
  }

  /// Drops `projectID`'s workspace, unsaved edits and all. Only after the user answered for them.
  public func discard(_ projectID: String) {
    workspaces.removeAll { $0.projectID == projectID }
  }

  /// Drops the workspace of every project not in `projectIDs`, except one with unsaved edits: only
  /// `discard`, after the user answered, drops those.
  public func keepOnly(_ projectIDs: Set<String>) {
    workspaces.removeAll { !projectIDs.contains($0.projectID) && !$0.tabs.hasDirtyTabs }
  }

  /// Whether `projectID`'s workspace has unsaved edits.
  public func hasUnsavedEdits(in projectID: String) -> Bool {
    existing(projectID)?.tabs.hasDirtyTabs ?? false
  }
}
