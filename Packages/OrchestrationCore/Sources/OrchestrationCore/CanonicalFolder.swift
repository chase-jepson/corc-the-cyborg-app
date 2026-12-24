import Darwin
import Foundation

/// One spelling per folder, so two paths to the same folder compare equal. Codex records its
/// `getcwd` — the on-disk spelling — while a project may be opened by another one: different letter
/// case on a case-insensitive volume (`~/projects` for an on-disk `Projects`), or through a symlink
/// (`/tmp` → `/private/tmp`). `realpath(3)` returns the on-disk case and resolves symlinks.
/// Deliberately not `URL.resolvingSymlinksInPath()` (turns `/private/tmp/x` into `/tmp/x`) or
/// `standardizedFileURL` (keeps case and symlinks). Internal to OrchestrationCore until a shared path
/// identity exists.
enum CanonicalFolder {
  /// `path` canonicalized by `realpath(3)`. A folder that no longer exists keeps its missing
  /// components (with `.` and `..` resolved), appended to its nearest existing ancestor's canonical
  /// path.
  static func path(_ path: String) -> String {
    var existing = path
    var missing: [String] = []
    while true {
      if let resolved = realPath(existing) {
        return appending(missing.reversed(), to: resolved)
      }
      let parent = (existing as NSString).deletingLastPathComponent
      guard !parent.isEmpty, parent != existing else { return path }
      missing.append((existing as NSString).lastPathComponent)
      existing = parent
    }
  }

  /// Joins the missing components onto `base` lexically: `.` is dropped, `..` removes the component
  /// before it (or steps `base` up).
  private static func appending(_ components: [String], to base: String) -> String {
    var kept: [String] = []
    var result = base
    for component in components where component != "." && !component.isEmpty {
      if component != ".." {
        kept.append(component)
      } else if kept.popLast() == nil {
        result = (result as NSString).deletingLastPathComponent
      }
    }
    return kept.reduce(result) { ($0 as NSString).appendingPathComponent($1) }
  }

  private static func realPath(_ path: String) -> String? {
    guard let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
  }
}
