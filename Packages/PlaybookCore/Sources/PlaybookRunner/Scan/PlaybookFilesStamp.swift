import Darwin
import Foundation
import PlaybookCore

/// What the library scan reads from disk, taken cheaply: each recent's `.commandos/playbooks`
/// folder, the names in it, and each playbook folder and `PLAYBOOK.md` — by `lstat` only, with no git
/// and no parsing. Not the project folder itself: any file saved in its root (README.md, .DS_Store)
/// would change it and cost a full scan (review-pbfix LOW-1); a recent that comes or goes changes its
/// playbooks folder's entry anyway. The engine takes one before each scan and again every
/// tick and whenever the Playbooks window asks; a different one means a file changed, so it scans
/// again (QA pass 3 B2). A scan runs git for every recent, so it does not run each tick.
struct PlaybookFilesStamp: Equatable, Sendable {
  private let entries: [Entry]

  private struct Entry: Equatable, Sendable {
    let path: String
    /// nil when the path is not there or can't be read.
    let stat: FileStat?
  }

  /// The parts of `lstat` an edit changes: an in-place write moves the modification time (in
  /// nanoseconds) or the size; a save that replaces the file changes the inode.
  private struct FileStat: Equatable, Sendable {
    let device: Int32
    let inode: UInt64
    let mode: UInt16
    let size: Int64
    let modified: [Int]
    let changed: [Int]

    init(_ info: stat) {
      device = info.st_dev
      inode = info.st_ino
      mode = info.st_mode
      size = info.st_size
      modified = [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec]
      changed = [info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec]
    }
  }

  /// Blocks on the file system: call it off the main actor (a stale network mount can hang a stat).
  static func take(recents: [URL]) -> PlaybookFilesStamp {
    var entries: [Entry] = []
    for recent in recents {
      let folder = recent.appendingPathComponent(PlaybookFolderReader.playbooksPath, isDirectory: true)
      let folderEntry = entry(folder.path)
      entries.append(folderEntry)
      guard let stat = folderEntry.stat, stat.mode & S_IFMT == S_IFDIR,
        let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
      else { continue }
      for name in names.sorted() {
        let playbook = folder.appendingPathComponent(name, isDirectory: true)
        entries.append(entry(playbook.path))
        entries.append(entry(playbook.appendingPathComponent(PlaybookParser.fileName).path))
      }
    }
    return PlaybookFilesStamp(entries: entries)
  }

  private static func entry(_ path: String) -> Entry {
    var info = stat()
    return Entry(path: path, stat: lstat(path, &info) == 0 ? FileStat(info) : nil)
  }
}
