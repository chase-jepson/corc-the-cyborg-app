import Foundation

/// Branches a worktree still uses although `git worktree list` shows it detached: a rebase in
/// progress names the branch it will finish on in `rebase-merge/head-name` or
/// `rebase-apply/head-name`, and a bisect the branch it started from in `BISECT_START` — each in that
/// worktree's own git directory. A `git rebase --update-refs` also moves every other branch of the
/// stack it rebases, listed in `rebase-merge/update-refs` (review W2a). `git branch -d` refuses such a
/// branch ("used by worktree at …"); `update-ref -d` doesn't check, so the remover reads these files
/// itself (review 2026-10-01, W2).
///
/// Only "not there" — ENOENT, or ENOTDIR when something on the path is a file — means no operation.
/// Any other read error throws (review W2b): a file that can't be read might name the branch, and the
/// remover then keeps it.
enum WorktreeOperationBranches {
  /// Relative to a worktree's git directory; each holds one branch name.
  static let stateFiles = ["rebase-merge/head-name", "rebase-apply/head-name", "BISECT_START"]
  /// Relative to a worktree's git directory: three lines per branch the rebase will move — its full
  /// ref name, the commit it was at, and the one it will be set to (all zeros until then).
  static let updateRefsFile = "rebase-merge/update-refs"
  private static let branchRefPrefix = "refs/heads/"

  /// The canonical folders of the worktrees whose rebase or bisect names `branch`. `commonDirectory`
  /// is the repository's shared `.git`: the main worktree's git directory, which holds each linked
  /// worktree's under `worktrees/<name>` (listed even when the worktree's folder is gone, as git
  /// does). Names are compared ignoring case, like `WorktreeListing.folders(checkingOut:in:)`.
  static func folders(using branch: String, commonDirectory: String, repositoryToplevel: String) throws -> [String] {
    let linked = try linkedGitDirectories(in: commonDirectory + "/worktrees")
    let gitDirectories = [(commonDirectory, PathIdentity.canonical(repositoryToplevel))]
      + linked.map { ($0, folder(ofLinkedGitDirectory: $0)) }
    return try gitDirectories.filter { try names(branch, gitDirectory: $0.0) }.map(\.1)
  }

  static func names(_ branch: String, gitDirectory: String) throws -> Bool {
    let named = try stateFiles.contains { file in
      guard let text = try text(at: gitDirectory + "/" + file) else { return false }
      let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
      let short = name.hasPrefix(branchRefPrefix) ? String(name.dropFirst(branchRefPrefix.count)) : name
      return short.caseInsensitiveCompare(branch) == .orderedSame
    }
    return try named || movesWithUpdateRefs(branch, gitDirectory: gitDirectory)
  }

  /// Any `refs/heads/` line matches, not only every third one: a commit line can never start with
  /// it, and a changed layout still keeps the branch (fail safe).
  private static func movesWithUpdateRefs(_ branch: String, gitDirectory: String) throws -> Bool {
    guard let text = try text(at: gitDirectory + "/" + updateRefsFile) else { return false }
    return text.split(whereSeparator: \.isNewline).contains { line in
      let name = line.trimmingCharacters(in: .whitespaces)
      guard name.hasPrefix(branchRefPrefix) else { return false }
      return name.dropFirst(branchRefPrefix.count).caseInsensitiveCompare(branch) == .orderedSame
    }
  }

  /// A state file's text; nil when it isn't there. No read permission, a folder in its place, or
  /// text that isn't UTF-8 throws.
  private static func text(at path: String) throws -> String? {
    guard try status(of: path) != nil else { return nil }
    do {
      return try String(contentsOfFile: path, encoding: .utf8)
    } catch {
      throw OperationStateUnreadable(path: path, reason: reason(error))
    }
  }

  /// Every linked worktree's git directory; none when `worktrees/` isn't there (or isn't a folder,
  /// as git's own listing treats it). A folder that can't be listed throws.
  private static func linkedGitDirectories(in root: String) throws -> [String] {
    guard let info = try status(of: root), info.st_mode & S_IFMT == S_IFDIR else { return [] }
    do {
      return try FileManager.default.contentsOfDirectory(atPath: root).sorted().map { root + "/" + $0 }
    } catch {
      throw OperationStateUnreadable(path: root, reason: reason(error))
    }
  }

  /// `stat` of `path`; nil for ENOENT or ENOTDIR, and any other error throws.
  private static func status(of path: String) throws -> stat? {
    var info = stat()
    guard stat(path, &info) != 0 else { return info }
    let code = errno
    guard code != ENOENT, code != ENOTDIR else { return nil }
    throw OperationStateUnreadable(path: path, reason: String(cString: strerror(code)))
  }

  /// The system's words for a failed read ("Permission denied", "Is a directory"), or that the text
  /// isn't UTF-8.
  private static func reason(_ error: Error) -> String {
    let cocoa = error as NSError
    if let posix = cocoa.userInfo[NSUnderlyingErrorKey] as? NSError, posix.domain == NSPOSIXErrorDomain {
      return String(cString: strerror(Int32(posix.code)))
    }
    if cocoa.domain == NSCocoaErrorDomain, cocoa.code == CocoaError.fileReadInapplicableStringEncoding.rawValue {
      return "it isn't UTF-8 text"
    }
    return cocoa.localizedDescription
  }

  /// A linked worktree's folder: its git directory's `gitdir` file names the worktree's `.git` file
  /// (absolute, or relative to the git directory with `worktree.useRelativePaths`). When that can't
  /// be read, the git directory stands in for the folder, so the branch is still kept.
  private static func folder(ofLinkedGitDirectory gitDirectory: String) -> String {
    guard let text = try? String(contentsOfFile: gitDirectory + "/gitdir", encoding: .utf8) else { return gitDirectory }
    let dotGit = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !dotGit.isEmpty else { return gitDirectory }
    let absolute = dotGit.hasPrefix("/") ? dotGit : gitDirectory + "/" + dotGit
    return PathIdentity.canonical((absolute as NSString).deletingLastPathComponent)
  }
}

/// A rebase or bisect state file — or the `worktrees/` folder that holds them — that couldn't be read
/// (W2b). It might name the branch, so the branch is kept; the sheet names the file and why (L3).
struct OperationStateUnreadable: Error, Equatable {
  let path: String
  let reason: String
}
