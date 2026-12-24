import Foundation

/// Relaunches started away from the grid — the Agents sheet's "Previous sessions" — whose old pane is
/// still a cell (it exited this app run). The new pane takes that cell, as a Relaunch from the cell
/// does. The launcher records each one; the project's grid takes them on its next refresh, moves the
/// new pane into the old cell and closes the old pane.
public final class PaneReplacements: @unchecked Sendable {
  public struct Replacement: Sendable, Equatable {
    public let old: UUID
    public let new: UUID
    public let projectID: String

    public init(old: UUID, new: UUID, projectID: String) {
      self.old = old
      self.new = new
      self.projectID = projectID
    }
  }

  private let lock = NSLock()
  private var pending: [Replacement] = []

  public init() {}

  public func record(old: UUID, new: UUID, projectID: String) {
    lock.lock()
    defer { lock.unlock() }
    pending.append(Replacement(old: old, new: new, projectID: projectID))
  }

  /// The replacements to carry out, in order: one whose new pane is gone is skipped — the old cell
  /// stays, as it does for a cell's own Relaunch — unless a later one that is carried out continues
  /// from that pane (a relaunch of the relaunch, which closed it). Judged newest first, so a chain
  /// whose every new pane is gone applies nothing (review 2026-09-30).
  public static func applicable(_ replacements: [Replacement], isLive: (UUID) -> Bool) -> [Replacement] {
    var continued: Set<UUID> = []
    var kept: [Replacement] = []
    for replacement in replacements.reversed() where isLive(replacement.new) || continued.contains(replacement.new) {
      continued.insert(replacement.old)
      kept.append(replacement)
    }
    return kept.reversed()
  }

  /// Takes project `projectID`'s replacements, oldest first; each is handed out once.
  public func take(projectID: String) -> [Replacement] {
    lock.lock()
    defer { lock.unlock() }
    let taken = pending.filter { $0.projectID == projectID }
    pending.removeAll { $0.projectID == projectID }
    return taken
  }
}

extension SessionGridLayout {
  /// Moves each replacement's new pane into its old pane's cell, in order (see `replace`).
  public mutating func apply(_ replacements: [PaneReplacements.Replacement]) {
    for replacement in replacements {
      replace(replacement.old, with: replacement.new)
    }
  }
}
