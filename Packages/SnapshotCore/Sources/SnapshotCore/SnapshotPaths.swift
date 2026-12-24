import Darwin
import Foundation

/// How the disk resolves a path, for the isolation guard (`SnapshotEnvironmentFacts`).
public enum SnapshotPaths {
  /// `path` with every symlink followed. A path that does not exist yet (the defaults suite before its
  /// first write) is resolved through its deepest existing folder.
  public static func resolved(_ path: String) -> String {
    var existing = URL(fileURLWithPath: path).standardizedFileURL
    var missing: [String] = []
    while true {
      if let resolved = realpath(existing.path, nil) {
        defer { free(resolved) }
        return ([String(cString: resolved)] + missing).joined(separator: "/")
          .replacingOccurrences(of: "//", with: "/")
      }
      guard existing.path != "/" else { return path }
      missing.insert(existing.lastPathComponent, at: 0)
      existing.deleteLastPathComponent()
    }
  }

  /// Whether `path` itself (not a folder above it) is a symlink.
  public static func isSymlink(_ path: String) -> Bool {
    var info = stat()
    return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFLNK
  }

  /// The user's home from the account database: what `HOME` or `CFFIXED_USER_HOME` cannot change.
  public static func accountHome() -> String? {
    guard let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir else { return nil }
    return String(cString: directory)
  }
}
