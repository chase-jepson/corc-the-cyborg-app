import Darwin
import Foundation

/// The file a save writes, as it is on disk just before the save: what decides whether the save asks
/// first (`verdict`). Read through links, as the save writes the file a link points to.
public enum SaveTargetState: Sendable, Equatable {
  case present(Access)
  /// Nothing is at the path, or a link points at nothing. `isFolderThere`: the folder it was in (for a
  /// link, the folder of the file the link points to) is still there.
  case missing(isFolderThere: Bool)
  /// The state could not be read (a folder on the way that can't be searched, a loop of links). The
  /// save goes on and reports its own error.
  case unclear

  /// What the user may do with a file that is there.
  public struct Access: Sendable, Equatable {
    /// Finder's Locked, or another flag that forbids any change: immutable or append-only, the user's
    /// or the system's. Even the rename a save ends with is refused.
    public var isLocked: Bool
    public var isWritable: Bool
    public var isReadable: Bool
    /// The file's folder lets the user add and remove files, as the save's rename needs.
    public var isFolderWritable: Bool

    public init(isLocked: Bool, isWritable: Bool, isReadable: Bool, isFolderWritable: Bool) {
      self.isLocked = isLocked
      self.isWritable = isWritable
      self.isReadable = isReadable
      self.isFolderWritable = isFolderWritable
    }
  }

  /// What a save does about this state. A locked file is refused. A read-only file is asked about —
  /// unless `overwritingReadOnly` (the user chose Overwrite), or the save could not go through anyway
  /// (a folder that refuses the rename, a file that can't be read): asking would only lead to an error,
  /// so the save goes on and reports it. A missing file is asked about.
  public func verdict(for url: URL, overwritingReadOnly: Bool) -> SaveVerdict {
    switch self {
    case .present(let access):
      if access.isLocked { return .refuse(.locked(url)) }
      let isWriteBlocked = !access.isWritable && access.isReadable && access.isFolderWritable
      return isWriteBlocked && !overwritingReadOnly ? .ask(.readOnly) : .write
    case .missing(let isFolderThere):
      return .ask(.missing(isFolderThere: isFolderThere))
    case .unclear:
      return .write
    }
  }

  /// The no-change flags `Access.isLocked` reads.
  private static let lockFlags = UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND)

  /// Reads the state of the file at `url`, following links.
  public static func read(_ url: URL) -> SaveTargetState {
    var info = stat()
    guard stat(url.path, &info) == 0 else {
      let code = errno
      guard code == ENOENT || code == ENOTDIR, let end = LinkChain.end(of: url) else { return .unclear }
      return .missing(isFolderThere: isFolder(end.deletingLastPathComponent()))
    }
    let folder = url.resolvingSymlinksInPath().deletingLastPathComponent()
    return .present(
      Access(
        isLocked: info.st_flags & lockFlags != 0,
        isWritable: isPermitted(url, W_OK),
        isReadable: isPermitted(url, R_OK),
        isFolderWritable: isPermitted(folder, W_OK)))
  }

  /// Only a refusal on permissions counts: another error (a read-only volume) is the save's to report.
  private static func isPermitted(_ url: URL, _ mode: Int32) -> Bool {
    access(url.path, mode) == 0 || errno != EACCES
  }

  private static func isFolder(_ url: URL) -> Bool {
    var info = stat()
    return stat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
  }
}

/// What a save does about its file's state (`SaveTargetState.verdict`).
public enum SaveVerdict: Sendable, Equatable {
  case write
  case ask(SaveQuestion)
  case refuse(SaveRefusal)
}

/// Where a chain of links ends, and whether a path stays inside a folder.
enum LinkChain {
  /// The most links a path may go through, as the kernel allows (`MAXSYMLINKS`).
  private static let maxLinks = 32

  /// The path `url`'s links lead to, link by link, even when the last one points at nothing: where Save
  /// Here Again puts back a file a link pointed to. `url` itself when it is not a link; nil for a loop.
  static func end(of url: URL) -> URL? {
    var current = url
    for _ in 0..<maxLinks {
      guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: current.path) else {
        return current
      }
      current =
        destination.hasPrefix("/")
        ? URL(fileURLWithPath: destination)
        : current.deletingLastPathComponent().appendingPathComponent(destination)
    }
    return nil
  }

  /// Whether `url` itself is a link (`lstat`): a link counts as itself, never as what it points to.
  static func isLink(_ url: URL) -> Bool {
    var info = stat()
    return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFLNK
  }

  /// Whether a file at `url` lands inside `root`: its folder, with every link on the way followed, is
  /// `root` or under it (also followed). False when either folder can't be resolved, or the name is
  /// "." or "..". A link that points out of the project — an agent can make one — must never lead a
  /// write there (QA pass 5 B1, review-saveux MED-1).
  static func isInside(_ url: URL, root: URL) -> Bool {
    guard ![".", ".."].contains(url.lastPathComponent),
      let folder = realPath(url.deletingLastPathComponent()), let root = realPath(root)
    else { return false }
    return (folder + "/").hasPrefix(root == "/" ? "/" : root + "/")
  }

  /// `url` with every link followed (`realpath`), or nil when some part is not there. On macOS each name
  /// comes back as it is spelled on disk, so two spellings of one name give one path.
  static func realPath(_ url: URL) -> String? {
    guard let resolved = realpath(url.path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
  }
}

/// A file's identity on its volume (`st_dev`, `st_ino`), through links: two paths name one file when
/// these match — another spelling on a case-insensitive volume, or a link.
struct FileIdentity: Equatable {
  let device: dev_t
  let inode: ino_t

  /// The file at `url`, links followed; nil when nothing is there.
  init?(_ url: URL) {
    var info = stat()
    guard stat(url.path, &info) == 0 else { return nil }
    device = info.st_dev
    inode = info.st_ino
  }
}

/// A file's permission mode (`st_mode & 0o7777`), links followed; nil when nothing is there.
enum FileMode {
  static func of(_ url: URL) -> mode_t? {
    var info = stat()
    return stat(url.path, &info) == 0 ? info.st_mode & 0o7777 : nil
  }
}
