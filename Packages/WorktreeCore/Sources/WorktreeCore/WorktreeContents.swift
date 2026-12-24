import Foundation

/// What `git worktree remove` would lose from a copy, or refuse over. Paths are relative to the copy's
/// root, sorted. Empty means removing the copy loses nothing that isn't on a branch, tag, or remote.
public struct WorktreeContents: Equatable, Sendable {
  /// Tracked files with staged or unstaged changes, conflicts, and any status record not understood
  /// (fail closed).
  public var changed: [String] = []
  public var untracked: [String] = []
  /// Gitignored files and folders — a plain `worktree remove` deletes these without asking (§3b B1).
  public var ignored: [String] = []
  /// Tracked files marked assume-unchanged, or skip-worktree while present on disk: `status` never
  /// shows their edits, and `worktree remove` deletes them.
  public var hidden: [String] = []
  /// What git printed on stderr while reading the copy (e.g. "could not open directory"): the lists
  /// may be incomplete, so the copy must not be treated as empty.
  public var readWarnings: [String] = []
  /// Commits only this copy's HEAD reflog reaches — e.g. made on a detached HEAD, then left. Removing
  /// the copy deletes that reflog, and with it the only way back to them. Commits the copy's branch
  /// reflog also reaches (pre-amend, pre-reset, pre-rebase tips) don't count: that reflog is shared
  /// and survives a removal that keeps the branch.
  ///
  /// With `core.logAllRefUpdates=false` there is no reflog at all: commits left behind on a
  /// detached HEAD were already unreachable before any removal, so nothing new is lost (INFO 6).
  public var onlyHereCommits: [String] = []
  /// Commits that would become unreachable if the branch were ALSO deleted (its reflog goes with it).
  /// Doesn't block removal — it only takes away the "Also delete branch" option.
  public var lostIfBranchDeleted: [String] = []
  /// Refs private to this copy (`refs/worktree/…`); removing the copy deletes them.
  public var worktreeRefs: [String] = []
  /// Submodules (gitlinks) in the copy; `worktree remove` refuses them part-way.
  public var submodules: [String] = []

  public init(changed: [String] = [], untracked: [String] = [], ignored: [String] = [], hidden: [String] = []) {
    self.changed = changed.sorted()
    self.untracked = untracked.sorted()
    self.ignored = ignored.sorted()
    self.hidden = hidden.sorted()
  }

  public static let empty = WorktreeContents()

  public var isEmpty: Bool {
    changed.isEmpty && untracked.isEmpty && ignored.isEmpty && hidden.isEmpty && readWarnings.isEmpty
      && onlyHereCommits.isEmpty && worktreeRefs.isEmpty && submodules.isEmpty
  }

  /// Reads `git status --porcelain=v2 -z --ignored=matching --untracked-files=all`. A record kind this
  /// parser doesn't know counts as a change, so nothing unrecognised can make a worktree look empty.
  public static func parse(_ raw: Data) -> WorktreeContents {
    var changed: [String] = []
    var untracked: [String] = []
    var ignored: [String] = []
    let tokens = raw.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
    var index = tokens.startIndex
    while index < tokens.endIndex {
      let token = tokens[index]
      index += 1
      switch token.first {
      case "#":
        continue
      case "?":
        untracked.append(String(token.dropFirst(2)))
      case "!":
        ignored.append(String(token.dropFirst(2)))
      case "1":
        changed.append(path(of: token, leadingFields: 8))
      case "2":
        // A rename or copy: its source path is the next token.
        changed.append(path(of: token, leadingFields: 9))
        index += 1
      case "u":
        changed.append(path(of: token, leadingFields: 10))
      default:
        changed.append(token)
      }
    }
    return WorktreeContents(changed: changed, untracked: untracked, ignored: ignored)
  }

  /// L5: with `sparse.expectFilesOutsideOfPatterns=true`, a file outside the sparse patterns can be
  /// on disk and still tagged `S`; it then counts as hidden and blocks. That fails safe.
  ///
  /// Hidden files from `git ls-files -v -z` (a one-letter tag, a space, the path). Lowercase =
  /// assume-unchanged: always hidden. `S` = skip-worktree: hidden only when the file is on disk —
  /// a sparse checkout marks every file it leaves out `S`, and those have nothing to lose (L2).
  /// `isOnDisk` takes the path relative to the copy's root.
  public static func hiddenFiles(fromTaggedFiles raw: Data, isOnDisk: (String) -> Bool) -> [String] {
    raw.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }.compactMap { token in
      guard let tag = token.first else { return nil }
      let path = String(token.dropFirst(2))
      if tag == "S" || tag == "s" { return isOnDisk(path) ? path : nil }
      return tag.isLowercase ? path : nil
    }.sorted()
  }

  /// Submodule paths from `git ls-files -s -z` (`<mode> <sha> <stage>\t<path>`): mode 160000.
  public static func submodules(fromStagedFiles raw: Data) -> [String] {
    raw.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }.compactMap { token in
      guard token.hasPrefix("160000 "), let tab = token.firstIndex(of: "\t") else { return nil }
      return String(token[token.index(after: tab)...])
    }.sorted()
  }

  /// Non-empty stderr lines.
  static func warningLines(_ standardError: String) -> [String] {
    standardError.split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
  }

  /// The path is everything after the fixed fields (it may contain spaces). A short record is kept
  /// whole rather than dropped.
  private static func path(of token: String, leadingFields: Int) -> String {
    let parts = token.split(separator: " ", maxSplits: leadingFields, omittingEmptySubsequences: false)
    return parts.count > leadingFields ? String(parts[leadingFields]) : token
  }
}
