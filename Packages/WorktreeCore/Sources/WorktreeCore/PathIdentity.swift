import Foundation

/// One definition of "is this the same folder?" for every worktree path comparison (list parsing,
/// ownership, overlap, Codex cwd match). Built on `realpath(3)`, which returns the real on-disk
/// path: /tmp → /private/tmp, /var/folders/… → /private/var/folders/…. Deliberately NOT
/// `URL.resolvingSymlinksInPath` (it strips a leading /private, so /private/tmp/x comes back as
/// /tmp/x) and NOT `standardizedFileURL` (purely lexical, never follows a symlink).
public enum PathIdentity {
  /// The real on-disk path. For a path that does not exist yet, the nearest existing ancestor is
  /// resolved and the missing remainder is appended (with `.` / `..` resolved lexically), so a
  /// planned worktree folder has the same identity before and after it is created.
  public static func canonical(_ path: String) -> String {
    let absolute = path.hasPrefix("/") ? path : FileManager.default.currentDirectoryPath + "/" + path
    let components = absolute.split(separator: "/").map(String.init)
    for existingCount in stride(from: components.count, through: 0, by: -1) {
      let candidate = "/" + components[..<existingCount].joined(separator: "/")
      guard let resolved = realPath(candidate) else { continue }
      return appendingLexically(Array(components[existingCount...]), to: resolved)
    }
    return absolute
  }

  /// Same folder on disk. Case is ignored only when the volume holding the path ignores it.
  public static func same(_ lhs: String, _ rhs: String) -> Bool {
    let (left, right) = comparable(lhs, rhs)
    return left == right
  }

  /// `path` is `ancestor` itself or lies anywhere beneath it.
  public static func contains(_ ancestor: String, _ path: String) -> Bool {
    let (parent, child) = comparable(ancestor, path)
    if child == parent { return true }
    return child.hasPrefix(parent == "/" ? "/" : parent + "/")
  }

  /// `path` as a name in its folder: the folder `canonical`, the last name kept as written. A symlink
  /// stays the link, never its target — removing a folder deletes the links inside it, wherever they
  /// point. A last name of "." or ".." is resolved like `canonical`.
  public static func canonicalEntry(_ path: String) -> String {
    let absolute = path.hasPrefix("/") ? path : FileManager.default.currentDirectoryPath + "/" + path
    var trimmed = absolute
    while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed.removeLast() }
    let name = (trimmed as NSString).lastPathComponent
    guard trimmed != "/", name != ".", name != ".." else { return canonical(absolute) }
    let folder = canonical((trimmed as NSString).deletingLastPathComponent)
    return folder == "/" ? "/" + name : folder + "/" + name
  }

  /// Whether removing the folder `ancestor` would break `path`: the file it reaches lies in `ancestor`
  /// (`canonical`, every symlink followed — a link outside pointing in would dangle), or `path` itself
  /// or any folder on the way to it is an entry in `ancestor` (`canonicalEntry`, a symlink as itself —
  /// a link inside pointing out, file or folder, is deleted with it). "." and ".." in `path` resolve
  /// lexically first, like `URL.standardized`. Case is ignored only when the volume holding `ancestor`
  /// ignores it. Errs toward true: it guards removals.
  public static func removal(of ancestor: String, reaches path: String) -> Bool {
    let parent = canonical(ancestor)
    let ignoresCase = isCaseInsensitiveVolume(at: parent)
    let comparableParent = ignoresCase ? parent.lowercased() : parent
    func isInside(_ candidate: String) -> Bool {
      let child = ignoresCase ? candidate.lowercased() : candidate
      return child == comparableParent || child.hasPrefix(comparableParent == "/" ? "/" : comparableParent + "/")
    }
    let absolute = path.hasPrefix("/") ? path : FileManager.default.currentDirectoryPath + "/" + path
    var written = URL(fileURLWithPath: absolute).standardizedFileURL.path
    if isInside(canonical(written)) { return true }
    while written != "/", !written.isEmpty {
      if isInside(canonicalEntry(written)) { return true }
      written = (written as NSString).deletingLastPathComponent
    }
    return false
  }

  /// Whether the volume holding `path` (or its nearest existing ancestor) treats "A" and "a" as the
  /// same name. Unknown → true: the macOS default, and the conservative answer for clash checks.
  public static func isCaseInsensitiveVolume(at path: String) -> Bool {
    let existing = nearestExistingAncestor(of: canonical(path))
    let values = try? URL(fileURLWithPath: existing).resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
    guard let isCaseSensitive = values?.volumeSupportsCaseSensitiveNames else { return true }
    return !isCaseSensitive
  }

  private static func comparable(_ lhs: String, _ rhs: String) -> (String, String) {
    let left = canonical(lhs)
    let right = canonical(rhs)
    guard isCaseInsensitiveVolume(at: left) else { return (left, right) }
    return (left.lowercased(), right.lowercased())
  }

  private static func realPath(_ path: String) -> String? {
    guard let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
  }

  private static func appendingLexically(_ remainder: [String], to base: String) -> String {
    var result = base
    for component in remainder {
      switch component {
      case ".":
        continue
      case "..":
        result = (result as NSString).deletingLastPathComponent
      default:
        result = result == "/" ? "/" + component : result + "/" + component
      }
    }
    return result
  }

  private static func nearestExistingAncestor(of path: String) -> String {
    var current = path
    while !FileManager.default.fileExists(atPath: current), current != "/" {
      current = (current as NSString).deletingLastPathComponent
    }
    return current
  }
}
