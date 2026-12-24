import Foundation

/// One stash entry, as reported by `GitCommand.stashList()`.
public struct GitStashEntry: Equatable, Sendable, Identifiable {
  /// The reflog selector, e.g. `"stash@{0}"` — pass this straight back into `GitCommand.stashPop`
  /// / `stashApply` to target a specific (non-most-recent) entry.
  public let reference: String
  public let subject: String
  public var id: String { reference }

  public init(reference: String, subject: String) {
    self.reference = reference
    self.subject = subject
  }
}
