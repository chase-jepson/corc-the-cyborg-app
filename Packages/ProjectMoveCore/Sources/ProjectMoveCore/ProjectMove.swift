import Darwin
import Foundation
import WorktreeCore

/// The code folder's move (plan §4.12): the repository's main worktree from `oldRoot` to `newRoot`, and with
/// it the folder of its own copies, `<repo>.worktrees` (WorktreeCore's `WorktreeLocation`). A stored path
/// inside either old folder is re-keyed to the same place inside the new one.
///
/// Paths match by whole path components, never by string prefix: `/x/command-os-lanes` is not inside
/// `/x/command-os`. On a volume that ignores case (the Mac's), components match ignoring case too: stored
/// strings hold both spellings of one folder (the Mac moved from a lowercase `~/projects` on 2026-09-23).
///
/// The match itself never reads the two folders: only the folder above, which does not move, is read (its
/// real spelling, and whether its volume ignores case), so `rewrite` answers the same in the dry run, while
/// the old folder is there, and in `--go`, after the script moved it. The message keys are the one part of
/// the plan that reads the disk (`ProjectKey` resolves a path through its real folders): the dry run makes
/// them while the old folder is there and the plan carries them (`ProjectMoveMessageKey`), so `--go` never
/// makes an old key from a path that is gone.
public struct ProjectMove: Codable, Equatable, Sendable {
  /// The old folder: the real spelling of the folder above, plus the name as given.
  public let oldRoot: String
  public let newRoot: String
  /// The volume tells two spellings of one name apart.
  public let isCaseSensitive: Bool

  public init(oldRoot: String, newRoot: String) throws(ProjectMoveError) {
    let old = try Self.checked(oldRoot)
    let new = try Self.checked(newRoot)
    let oldParent = try Self.realFolder(above: old, given: oldRoot)
    let newParent = try Self.realFolder(above: new, given: newRoot)
    guard oldParent.device == newParent.device else { throw .twoVolumes }
    let sensitivity = pathconf(oldParent.path, _PC_CASE_SENSITIVE)
    guard sensitivity >= 0 else { throw .volumeUnknown(oldRoot) }
    self.oldRoot = PathComponents.join(PathComponents.of(oldParent.path)! + [old.last!])
    self.newRoot = PathComponents.join(PathComponents.of(newParent.path)! + [new.last!])
    isCaseSensitive = sensitivity == 1
    let roots = [self.oldRoot, self.newRoot, oldWorktreesRoot, newWorktreesRoot]
    for (index, root) in roots.enumerated() {
      for other in roots[(index + 1)...] where PathComponents.isNested(root, other, ignoringCase: !isCaseSensitive) {
        throw .sameOrNested
      }
    }
  }

  /// `<old root>.worktrees`: where the app made the repository's own copies.
  public var oldWorktreesRoot: String { oldRoot + WorktreeLocation.rootSuffix }
  public var newWorktreesRoot: String { newRoot + WorktreeLocation.rootSuffix }

  /// `<old root>-lanes`: the lanes' folder. The script moves it too, without a re-key (plan §4.12: lane
  /// sessions are throwaway); the plan lists what is stored in it (`ProjectMovePlan.leftBehind`).
  public var oldLanesRoot: String { oldRoot + Self.lanesSuffix }
  static let lanesSuffix = "-lanes"

  /// Each moved folder, old → new.
  public var rootPairs: [(old: String, new: String)] {
    [(oldRoot, newRoot), (oldWorktreesRoot, newWorktreesRoot)]
  }

  /// The new spelling of `path`, when it is one of the old folders or inside one; nil otherwise (a relative
  /// path included). What follows the old folder keeps its stored spelling.
  public func rewrite(_ path: String) -> String? {
    for (old, new) in rootPairs {
      if let tail = PathComponents.tail(of: path, under: old, ignoringCase: !isCaseSensitive) {
        return PathComponents.join(PathComponents.of(new)! + tail)
      }
    }
    return nil
  }

  public func isMoved(_ path: String) -> Bool { rewrite(path) != nil }

  // MARK: Checks

  private static func checked(_ path: String) throws(ProjectMoveError) -> [String] {
    guard path.hasPrefix("/") else { throw .notAFullPath(path) }
    let parts = path.split(separator: "/").map(String.init)
    guard !parts.contains("."), !parts.contains("..") else { throw .dotInPath(path) }
    guard parts.count >= 2 else { throw .notAFullPath(path) }
    return parts
  }

  private static func realFolder(above parts: [String], given: String) throws(ProjectMoveError)
    -> (path: String, device: dev_t)
  {
    let parent = PathComponents.join(Array(parts.dropLast()))
    guard let pointer = realpath(parent, nil) else { throw .folderAboveMissing(given) }
    defer { free(pointer) }
    let real = String(cString: pointer)
    var info = stat()
    guard stat(real, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw .folderAboveMissing(given) }
    return (real, info.st_dev)
  }
}

/// Where a path resolves now, as `ProjectKey` resolves it (AgentStateCore's `CanonicalPath`): the real
/// spelling of its longest part that is there (links, case, `/tmp`), then the rest as written. Used only to
/// foresee a moved project's new message key; `--go` checks that key with the owner's `ProjectKey` once the
/// new folder is there, so a wrong guess refuses and never moves a folder to the wrong key.
enum ResolvedPath {
  static func of(_ path: String) -> String {
    if let real = resolved(path) { return real }
    var head = path.split(separator: "/").map(String.init)
    var tail: [String] = []
    while let last = head.popLast() {
      tail.insert(last, at: 0)
      if let real = resolved("/" + head.joined(separator: "/")) {
        return PathComponents.join(PathComponents.of(real + "/" + tail.joined(separator: "/")) ?? [])
      }
    }
    return PathComponents.of(path).map(PathComponents.join) ?? path
  }

  private static func resolved(_ path: String) -> String? {
    guard let pointer = realpath(path, nil) else { return nil }
    defer { free(pointer) }
    return String(cString: pointer)
  }
}

/// Whole-component path matching. Lexical only: nothing here reads the disk.
enum PathComponents {
  /// The macOS data volume's firmlink spelling: `/System/Volumes/Data` in front of a home-folder path names the same place as that path alone.
  static let dataVolumeParts = ["System", "Volumes", "Data"]

  /// `path`'s components with `.` and `..` taken out; nil for a relative path.
  static func of(_ path: String) -> [String]? {
    guard path.hasPrefix("/") else { return nil }
    var parts: [String] = []
    for part in path.split(separator: "/") {
      switch part {
      case ".": continue
      case "..": _ = parts.popLast()
      default: parts.append(String(part))
      }
    }
    return parts
  }

  static func join(_ parts: [String]) -> String { "/" + parts.joined(separator: "/") }

  static func same(_ lhs: String, _ rhs: String, ignoringCase: Bool) -> Bool {
    ignoringCase ? lhs.caseInsensitiveCompare(rhs) == .orderedSame : lhs == rhs
  }

  /// The components of `path` after `root`, or nil when `path` is neither `root` nor inside it. A path
  /// spelled through the data-volume firmlink matches a root spelled without it.
  static func tail(of path: String, under root: String, ignoringCase: Bool) -> [String]? {
    guard var parts = of(path), let rootParts = of(root) else { return nil }
    if parts.starts(with: dataVolumeParts), !rootParts.starts(with: dataVolumeParts) {
      parts.removeFirst(dataVolumeParts.count)
    }
    guard parts.count >= rootParts.count else { return nil }
    for (part, rootPart) in zip(parts, rootParts) where !same(part, rootPart, ignoringCase: ignoringCase) {
      return nil
    }
    return Array(parts.dropFirst(rootParts.count))
  }

  /// One of the two is the other or inside it.
  static func isNested(_ lhs: String, _ rhs: String, ignoringCase: Bool) -> Bool {
    tail(of: lhs, under: rhs, ignoringCase: ignoringCase) != nil
      || tail(of: rhs, under: lhs, ignoringCase: ignoringCase) != nil
  }
}
