import Foundation

/// Files with unsaved editor edits that lie inside a copy about to be removed. Every project keeps its
/// editor tabs while Corc runs, so removing the copy would leave those edits with nowhere to be
/// saved: the Worktrees sheet refuses instead. `PathIdentity` decides "inside": git names a copy by its
/// real path (/private/tmp/…) while a tab may hold /tmp/…, and on a case-insensitive volume a tab
/// opened through ~/projects is inside a copy git lists under ~/Projects (review-tabs L2). Symlinks
/// count both ways (`PathIdentity.removal(of:reaches:)`): a link inside the copy — to a file or a
/// folder, pointing anywhere — is deleted with it, and a link outside pointing in would dangle.
public enum CopyUnsavedEdits {
  /// How a file the removal would break reaches the copy: what the refusal says about it.
  public enum Reach: Equatable, Sendable {
    /// Its path goes through the copy's own folder.
    case inside
    /// Only through a symlink outside the copy, to a file or a folder in it or to the copy itself.
    case pointsIn
  }

  /// The paths among `filePaths` that are inside `copyPath`, in their order.
  public static func inside(_ copyPath: String, _ filePaths: [String]) -> [String] {
    filePaths.filter { PathIdentity.removal(of: copyPath, reaches: $0) }
  }

  /// How `filePath` reaches `copyPath`; nil when removing the copy leaves it alone.
  public static func reach(of filePath: String, into copyPath: String) -> Reach? {
    guard PathIdentity.removal(of: copyPath, reaches: filePath) else { return nil }
    return passesThrough(copyPath, filePath) ? .inside : .pointsIn
  }

  /// Whether `path`, as written, names the folder `copyPath` on its way: the path itself or one of its
  /// folders is that folder, each part taken as an entry (`canonicalEntry`), so the folders above may
  /// be spelled any way (a /tmp link, another case) but a link elsewhere that points in does not count.
  private static func passesThrough(_ copyPath: String, _ path: String) -> Bool {
    let copy = PathIdentity.canonical(copyPath)
    let ignoresCase = PathIdentity.isCaseInsensitiveVolume(at: copy)
    func key(_ path: String) -> String { ignoresCase ? path.lowercased() : path }
    let absolute = path.hasPrefix("/") ? path : FileManager.default.currentDirectoryPath + "/" + path
    var written = URL(fileURLWithPath: absolute).standardizedFileURL.path
    while written != "/", !written.isEmpty {
      if key(PathIdentity.canonicalEntry(written)) == key(copy) { return true }
      written = (written as NSString).deletingLastPathComponent
    }
    return false
  }
}
