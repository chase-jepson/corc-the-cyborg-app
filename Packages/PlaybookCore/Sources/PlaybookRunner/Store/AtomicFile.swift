import Darwin
import Foundation

/// Whole-file reads and writes for the Playbooks stores. A write goes to a new temporary file beside
/// the target (mode 0600, created exclusively), is flushed to disk, then renamed over the target: a
/// reader — another Corc, or this one after a crash — sees the old file or the new one, never a
/// part of either.
enum AtomicFile {
  static let temporaryPrefix = ".tmp-"

  /// `beforeReplacing` runs after the new bytes are on disk and before the rename (tests use it to
  /// fail at the worst moment). If it throws, the temporary file is removed and the target is as it
  /// was.
  static func write(_ data: Data, to url: URL, beforeReplacing: () throws -> Void = {}) throws {
    let folder = url.deletingLastPathComponent().path
    let temporary = folder + "/" + temporaryPrefix + url.lastPathComponent + "-" + UUID().uuidString.prefix(8)
    let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, PlaybookDataFolder.fileMode)
    guard descriptor >= 0 else { throw PlaybookStoreError.writeFailed(url.path, errno) }
    var isWritten = false
    defer {
      if !isWritten { unlink(temporary) }
    }
    do {
      defer { close(descriptor) }
      try writeAll(data, to: descriptor, path: url.path)
      try flushToDisk(descriptor, path: url.path)
    }
    try beforeReplacing()
    guard rename(temporary, url.path) == 0 else { throw PlaybookStoreError.writeFailed(url.path, errno) }
    isWritten = true
    // The rename lives in the folder: flush it too, so a power loss can't undo a written state.
    flushFolder(of: url)
  }

  /// Flushes the folder that holds `url`: a rename or removal there survives a power loss.
  static func flushFolder(of url: URL) {
    let folderDescriptor = open(url.deletingLastPathComponent().path, O_RDONLY | O_CLOEXEC)
    if folderDescriptor >= 0 {
      _ = fsync(folderDescriptor)
      close(folderDescriptor)
    }
  }

  /// `F_FULLFSYNC` asks the drive itself to flush (on macOS a plain `fsync` stops at the drive's
  /// cache); a volume that can't do it gets `fsync`.
  private static func flushToDisk(_ descriptor: Int32, path: String) throws {
    if fcntl(descriptor, F_FULLFSYNC) == 0 { return }
    guard fsync(descriptor) == 0 else { throw PlaybookStoreError.writeFailed(path, errno) }
  }

  private static func writeAll(_ data: Data, to descriptor: Int32, path: String) throws {
    try data.withUnsafeBytes { buffer in
      var offset = 0
      while offset < buffer.count {
        let written = Darwin.write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
        if written < 0, errno == EINTR { continue }
        guard written > 0 else { throw PlaybookStoreError.writeFailed(path, errno) }
        offset += written
      }
    }
  }

  enum Reading: Equatable {
    case missing
    case data(Data)
    /// There, but not a regular file (a link, a folder) or not readable; the reason says which.
    case unusable(String)
  }

  /// A regular file's bytes. A link is never followed: a store file that is a link is unusable.
  static func read(_ url: URL) -> Reading {
    var info = stat()
    guard lstat(url.path, &info) == 0 else {
      return errno == ENOENT ? .missing : .unusable(String(cString: strerror(errno)))
    }
    guard info.st_mode & S_IFMT == S_IFREG else { return .unusable("it is not a regular file") }
    guard let data = FileManager.default.contents(atPath: url.path) else { return .unusable("it could not be read") }
    return .data(data)
  }
}

/// The JSON coders every Playbooks store uses: sorted keys (stable files), exact dates.
enum PlaybookJSON {
  static func encoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return encoder
  }

  static func decoder() -> JSONDecoder { JSONDecoder() }
}
