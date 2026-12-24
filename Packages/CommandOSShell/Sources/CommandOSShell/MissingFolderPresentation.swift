import Foundation

/// How the selected project shows when its folder may be missing. A workspace with unsaved tabs stays
/// mounted — those edits may be the only copy — with a "Folder not found" banner above it; only a
/// workspace with nothing unsaved gives way to the plain Folder Not Found view.
public enum MissingFolderPresentation: Equatable, Sendable {
  case workspace
  case workspaceWithMissingBanner
  case missingFolderView

  public static func decide(isMissing: Bool, hasUnsavedEdits: Bool) -> MissingFolderPresentation {
    guard isMissing else { return .workspace }
    return hasUnsavedEdits ? .workspaceWithMissingBanner : .missingFolderView
  }

  /// Whether the window offers New Shell, New Agent and New Session: only while the folder is there
  /// (QA pass 5 B6). A missing folder's workspace stays up only for its unsaved tabs; a session started
  /// there would have no folder to run in.
  public var offersNewSessions: Bool { self == .workspace }
}
