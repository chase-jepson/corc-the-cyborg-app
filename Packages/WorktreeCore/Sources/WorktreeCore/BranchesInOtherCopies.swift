import Foundation
import GitPanelCore

/// Branches the Git panel's branch menu can't switch to: git refuses to check out a branch that
/// another worktree of the repository has checked out ("already used by worktree at …"). Prunable
/// worktrees count — their folder is gone but they still hold their branch.
public enum BranchesInOtherCopies {
  /// Branch name → the folder of the other worktree that has it checked out. The worktree holding
  /// `directory` (the deepest one containing it) is "this" copy and is left out.
  public static func find(listed: [GitWorktree], directory: String) -> [String: String] {
    let current = listed
      .filter { PathIdentity.contains($0.path, directory) }
      .max { PathIdentity.canonical($0.path).count < PathIdentity.canonical($1.path).count }
    var result: [String: String] = [:]
    for worktree in listed where worktree.path != current?.path {
      guard let branch = worktree.branch, result[branch] == nil else { continue }
      result[branch] = worktree.path
    }
    return result
  }

  /// A plain message for a switch git refused because another worktree has the branch; nil for any
  /// other failure. Matches both wordings (git ≥ 2.42: "is already used by worktree at";
  /// older: "is already checked out at"). Names that worktree's folder, and points at the
  /// "Showing:" picker only when the folder is one of `locations` — a worktree made outside
  /// Corc never appears there.
  public static func switchRefusedMessage(
    standardError: String, branch: String, locations: [GitPanelLocation]
  ) -> String? {
    let markers = ["already used by worktree at '", "already checked out at '"]
    guard let marker = markers.first(where: standardError.contains) else { return nil }
    let tail = standardError.components(separatedBy: marker).dropFirst().joined(separator: marker)
    let path = tail.firstIndex(of: "'").map { String(tail[..<$0]) } ?? ""
    guard !path.isEmpty else { return "\(branch) is checked out in another folder." }
    let isShowable = locations.contains { PathIdentity.contains(path, $0.directory) }
    let hint = isShowable ? " Pick it under Showing: to see its changes." : ""
    return "\(branch) is checked out in another folder: \(path).\(hint)"
  }
}
