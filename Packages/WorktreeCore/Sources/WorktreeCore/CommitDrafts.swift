import Foundation

/// Typed-but-uncommitted commit messages, one per project and folder, kept outside the Git panel's
/// view model — which is rebuilt every time "Showing:" changes folder. The folder is keyed by its
/// real path, so /tmp/x and /private/tmp/x share one draft.
public struct CommitDrafts: Sendable {
  public struct Key: Hashable, Sendable {
    let projectID: String
    let directory: String
  }

  private var drafts: [Key: String] = [:]

  public init() {}

  /// Resolves the real path once; reuse the key for every keystroke.
  public static func key(projectID: String, directory: String) -> Key {
    Key(projectID: projectID, directory: PathIdentity.canonical(directory))
  }

  public func draft(for key: Key) -> String {
    drafts[key] ?? ""
  }

  /// An empty message (typed away, or cleared by a successful commit) forgets the draft.
  public mutating func setDraft(_ message: String, for key: Key) {
    drafts[key] = message.isEmpty ? nil : message
  }
}
