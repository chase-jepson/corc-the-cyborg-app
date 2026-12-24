import Darwin
import Foundation

/// One spelling per folder, so one project gets one key and a containment check can't be fooled by a
/// link, a `..` or `/tmp` for `/private/tmp`.
enum CanonicalPath {
  /// The real path, as the system resolves it (links, `..` after a link, `/tmp` → `/private/tmp`). A
  /// path that does not exist yet resolves through its longest existing part, and the rest is spelled
  /// plainly: a data folder not made yet still reads as inside the project it would land in.
  static func of(_ url: URL) -> String {
    let path = url.path
    if let real = resolved(path) { return real }
    var head = path.split(separator: "/").map(String.init)
    var tail: [String] = []
    while let last = head.popLast() {
      tail.insert(last, at: 0)
      if let real = resolved("/" + head.joined(separator: "/")) {
        return lexical(real + "/" + tail.joined(separator: "/"))
      }
    }
    return lexical(path)
  }

  /// `path` with `.`, `..`, repeated and trailing slashes taken out. A `..` above `/` stays at `/`.
  static func lexical(_ path: String) -> String {
    var components: [Substring] = []
    for component in path.split(separator: "/") {
      switch component {
      case ".": continue
      case "..": _ = components.popLast()
      default: components.append(component)
      }
    }
    return "/" + components.joined(separator: "/")
  }

  /// `path` is `folder` or lies inside it (whole components: `/a/b2` is not inside `/a/b`).
  static func isPath(_ path: String, inside folder: String) -> Bool {
    folder == "/" || path == folder || path.hasPrefix(folder + "/")
  }

  /// The macOS data volume's firmlink prefix: `/System/Volumes/Data/private/tmp/p` is `/private/tmp/p`,
  /// one folder, but `realpath` keeps the prefix.
  static let dataVolumePrefix = "/System/Volumes/Data"

  /// `path` without the data-volume prefix, when the shorter path is the same folder (same device and
  /// inode); otherwise `path` unchanged.
  static func withoutDataVolumePrefix(_ path: String) -> String {
    guard path.hasPrefix(dataVolumePrefix + "/") else { return path }
    let stripped = String(path.dropFirst(dataVolumePrefix.count))
    guard let short = fileID(stripped), short == fileID(path) else { return path }
    return stripped
  }

  /// The device and inode `path` names, following links; nil when it does not exist.
  static func fileID(_ path: String) -> FileID? {
    var info = stat()
    guard stat(path, &info) == 0 else { return nil }
    return FileID(device: info.st_dev, inode: info.st_ino)
  }

  /// The device and inode of `path` and of each of its folders that exists, up to `/`: the folders
  /// `path` is inside, however they are spelled (links, firmlinks, case).
  static func existingFolderIDs(enclosing path: String) -> Set<FileID> {
    var ids: Set<FileID> = []
    var current = lexical(path)
    while true {
      if let id = fileID(current) { ids.insert(id) }
      guard current != "/" else { return ids }
      current = (current as NSString).deletingLastPathComponent
    }
  }

  private static func resolved(_ path: String) -> String? {
    guard let pointer = realpath(path, nil) else { return nil }
    defer { free(pointer) }
    return String(cString: pointer)
  }
}
