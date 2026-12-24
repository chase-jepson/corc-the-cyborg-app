import Darwin
import Foundation

/// The run's file steps: a backup beside each file, whole-file atomic writes, renames that never replace.
enum ProjectMoveFiles {
  static let backupInfix = ".before-move-"
  static let fileMode: mode_t = 0o600

  /// `<file>.before-move-<stamp>`, a copy of `file` made before it changes. Never replaces a file.
  @discardableResult
  static func backUp(_ file: URL, stamp: String) throws(ProjectMoveError) -> URL {
    let backup = URL(fileURLWithPath: file.path + backupInfix + stamp)
    guard let data = try StoredProjectState.contents(of: file) else { throw .fileChanged(file.path) }
    try writeNew(data, to: backup, mode: mode(of: file) ?? fileMode)
    return backup
  }

  /// Moves `from` to `to` in one rename that refuses an existing `to` (an empty folder too), then flushes
  /// the folder that holds them.
  static func rename(_ from: URL, to: URL) throws(ProjectMoveError) {
    guard renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 else { throw .writeFailed(to.path, errno) }
    flushFolder(to.deletingLastPathComponent())
  }

  /// Writes `data` to a new temporary file beside `url`, flushes it to disk, then renames it over `url`: a
  /// reader sees the old file or the new one, never part of either. The file keeps `url`'s mode.
  static func replace(_ url: URL, with data: Data) throws(ProjectMoveError) {
    let temporary = URL(fileURLWithPath: url.deletingLastPathComponent().path + "/.move-" + url.lastPathComponent
      + "-" + UUID().uuidString.prefix(8))
    try writeNew(data, to: temporary, mode: mode(of: url) ?? fileMode)
    guard Darwin.rename(temporary.path, url.path) == 0 else {
      let failure = errno
      unlink(temporary.path)
      throw .writeFailed(url.path, failure)
    }
    flushFolder(url.deletingLastPathComponent())
  }

  /// A new file (never replacing one) with `data`, flushed to disk.
  static func writeNew(_ data: Data, to url: URL, mode: mode_t) throws(ProjectMoveError) {
    let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
    guard descriptor >= 0 else { throw .writeFailed(url.path, errno) }
    var isWritten = false
    defer {
      close(descriptor)
      if !isWritten { unlink(url.path) }
    }
    let failure: Int32? = data.withUnsafeBytes { buffer in
      var offset = 0
      while offset < buffer.count {
        let written = Darwin.write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
        if written < 0, errno == EINTR { continue }
        guard written > 0 else { return errno }
        offset += written
      }
      return nil
    }
    if let failure { throw .writeFailed(url.path, failure) }
    guard fchmod(descriptor, mode) == 0, flush(descriptor) else { throw .writeFailed(url.path, errno) }
    isWritten = true
  }

  /// Flushes a file that a store wrote (its own way) before it is renamed into place.
  static func flushFile(_ url: URL) throws(ProjectMoveError) {
    let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard descriptor >= 0 else { throw .writeFailed(url.path, errno) }
    defer { close(descriptor) }
    guard flush(descriptor) else { throw .writeFailed(url.path, errno) }
  }

  static func flushFolder(_ folder: URL) {
    let descriptor = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard descriptor >= 0 else { return }
    _ = fsync(descriptor)
    close(descriptor)
  }

  /// `F_FULLFSYNC` asks the drive itself to flush; a volume that can't do it gets `fsync`.
  private static func flush(_ descriptor: Int32) -> Bool {
    fcntl(descriptor, F_FULLFSYNC) == 0 || fsync(descriptor) == 0
  }

  static func mode(of url: URL) -> mode_t? {
    var info = stat()
    guard lstat(url.path, &info) == 0 else { return nil }
    return info.st_mode & 0o777
  }

  static func exists(_ url: URL) -> Bool {
    var info = stat()
    return lstat(url.path, &info) == 0 || errno != ENOENT
  }

  static func isFolder(_ url: URL) -> Bool {
    var info = stat()
    return stat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
  }

  /// `yyyyMMdd-HHmmss` in UTC: the run's backups and record share it.
  static func stamp(_ date: Date) -> String {
    var seconds = time_t(date.timeIntervalSince1970.rounded(.down))
    var parts = tm()
    gmtime_r(&seconds, &parts)
    return String(
      format: "%04d%02d%02d-%02d%02d%02d", parts.tm_year + 1900, parts.tm_mon + 1, parts.tm_mday, parts.tm_hour,
      parts.tm_min, parts.tm_sec)
  }
}
