import Foundation

/// Parses `git worktree list --porcelain -z`. Each attribute is one NUL-terminated field
/// (`worktree <path>`, `HEAD <sha>`, `branch <ref>`, `detached`, `bare`, `locked[ <reason>]`,
/// `prunable[ <reason>]`) and an empty field ends a record. With `-z` git writes paths and lock
/// reasons raw — a newline inside a lock reason is just a byte, never a record boundary — which is
/// why the non-`-z` form (which C-quotes such values) is not used.
public enum GitWorktreeListParser {
  private static let branchRefPrefix = "refs/heads/"

  public static func parse(_ raw: Data) -> [GitWorktree] {
    let fields = String(decoding: raw, as: UTF8.self).split(separator: "\0", omittingEmptySubsequences: false)
    var worktrees: [GitWorktree] = []
    var record: [Substring] = []
    for field in fields {
      if field.isEmpty {
        if let worktree = makeWorktree(from: record) { worktrees.append(worktree) }
        record = []
      } else {
        record.append(field)
      }
    }
    if let worktree = makeWorktree(from: record) { worktrees.append(worktree) }
    return worktrees
  }

  private static func makeWorktree(from record: [Substring]) -> GitWorktree? {
    var attributes: [String: String?] = [:]
    for field in record {
      let (label, value) = split(field)
      attributes[label] = value
    }
    guard case let path?? = attributes["worktree"] else { return nil }
    let branchRef = attributes["branch"] ?? nil
    return GitWorktree(
      path: path,
      head: attributes["HEAD"] ?? nil,
      branch: branchRef.map(shortBranchName),
      isDetached: attributes.keys.contains("detached"),
      isBare: attributes.keys.contains("bare"),
      isLocked: attributes.keys.contains("locked"),
      lockReason: attributes["locked"] ?? nil,
      isPrunable: attributes.keys.contains("prunable"),
      prunableReason: attributes["prunable"] ?? nil)
  }

  /// "label value" → (label, value); a bare "label" → (label, nil).
  private static func split(_ field: Substring) -> (String, String?) {
    guard let space = field.firstIndex(of: " ") else { return (String(field), nil) }
    return (String(field[..<space]), String(field[field.index(after: space)...]))
  }

  private static func shortBranchName(_ ref: String) -> String {
    ref.hasPrefix(branchRefPrefix) ? String(ref.dropFirst(branchRefPrefix.count)) : ref
  }
}
