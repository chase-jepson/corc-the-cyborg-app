import Darwin
import Foundation

/// The data folder holds handoffs, messages and keys (plan §3.7, R15): every folder Corc makes
/// there is mode 0700, every file 0600, and a link is never followed.
enum PrivateFiles {
  static let folderMode: mode_t = 0o700
  static let fileMode: mode_t = 0o600
  static let temporaryPrefix = ".tmp-"

  /// Makes `folder` and every folder between `base` and it, each mode 0700. `base` (the data folder) is
  /// made too if it is missing, but an existing one is left as it is: it may be a link, and it holds
  /// more than these folders. Below `base`, an existing folder must be a real folder, not a link, and is
  /// set back to 0700 if an older build left it wider.
  static func makeFolders(upTo folder: URL, under base: URL) throws {
    // Plain paths, never `standardizedFileURL`: it drops `/private` only from paths that exist.
    let basePath = base.path
    let target = folder.path
    guard target == basePath || target.hasPrefix(basePath + "/") else { throw AgentDataError.unsafePath(target) }
    let below = target.dropFirst(basePath.count).split(separator: "/")
    guard !below.contains("."), !below.contains("..") else { throw AgentDataError.unsafePath(target) }
    try makeBase(basePath)
    var path = basePath
    for component in below {
      path += "/" + component
      try makeOwnFolder(path)
    }
  }

  /// One folder of ours (its parent exists): made 0700, or checked and set back to 0700.
  static func makeOwnFolder(_ path: String) throws {
    if mkdir(path, folderMode) == 0 { return try setPrivate(path) }
    let made = errno
    guard made == EEXIST else { throw AgentDataError.writeFailed(path, made) }
    var info = stat()
    guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw AgentDataError.notAFolder(path) }
    if info.st_mode & 0o777 != folderMode, chmod(path, folderMode) != 0 {
      throw AgentDataError.writeFailed(path, errno)
    }
  }

  private static func makeBase(_ path: String) throws {
    if mkdir(path, folderMode) == 0 { return try setPrivate(path) }
    let made = errno
    if made == ENOENT {
      try FileManager.default.createDirectory(
        atPath: path, withIntermediateDirectories: true, attributes: [.posixPermissions: folderMode])
      return
    }
    guard made == EEXIST else { throw AgentDataError.writeFailed(path, made) }
    var info = stat()
    guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw AgentDataError.notAFolder(path) }
  }

  /// `mkdir` applies the umask; an unusual one (0277) would leave a new folder without owner write.
  private static func setPrivate(_ path: String) throws {
    guard chmod(path, folderMode) == 0 else { throw AgentDataError.writeFailed(path, errno) }
  }

  /// Writes `data` whole, once — to a new 0600 temporary file in `folder`, flushed to disk — then moves it
  /// to the first of `names` that is free, never replacing a file (`renamex_np` with `RENAME_EXCL`), and
  /// flushes the folder. A reader — another Corc, or this one after a crash — sees the whole file or
  /// none. Throws `writeFailed(_, EEXIST)` when every name is taken.
  static func writeNew(_ data: Data, in folder: URL, toFirstFreeOf names: some Sequence<String>) throws -> URL {
    let temporary = folder.path + "/" + temporaryPrefix + UUID().uuidString.prefix(8)
    let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, fileMode)
    guard descriptor >= 0 else { throw AgentDataError.writeFailed(temporary, errno) }
    var isPlaced = false
    defer {
      if !isPlaced { unlink(temporary) }
    }
    do {
      defer { close(descriptor) }
      // The process umask can only narrow the mode; set it outright so the file is never wider or
      // narrower than 0600.
      guard fchmod(descriptor, fileMode) == 0 else { throw AgentDataError.writeFailed(temporary, errno) }
      do {
        try writeAll(data, to: descriptor, at: 0, path: temporary)
      } catch JournalError.ioFailed(_, let code) {
        throw AgentDataError.writeFailed(temporary, code)
      }
      guard flushToDisk(descriptor) else { throw AgentDataError.writeFailed(temporary, errno) }
    }
    var lastTaken = folder.path
    for name in names {
      let url = folder.appendingPathComponent(name, isDirectory: false)
      if renamex_np(temporary, url.path, UInt32(RENAME_EXCL)) == 0 {
        isPlaced = true
        flushFolder(of: url)
        return url
      }
      guard errno == EEXIST else { throw AgentDataError.writeFailed(url.path, errno) }
      lastTaken = url.path
    }
    throw AgentDataError.writeFailed(lastTaken, EEXIST)
  }

  /// `F_FULLFSYNC` asks the drive itself to flush (on macOS a plain `fsync` stops at the drive's cache).
  /// Only a volume that can't do it gets `fsync`: after an I/O error, a later `fsync` that succeeds
  /// proves nothing. False when the data may not be on disk; `errno` says why.
  static func flushToDisk(_ descriptor: Int32) -> Bool {
    if fcntl(descriptor, F_FULLFSYNC) == 0 { return true }
    guard [ENOTSUP, EOPNOTSUPP, EINVAL, ENOTTY].contains(errno) else { return false }
    return fsync(descriptor) == 0
  }

  /// Flushes the folder that holds `url`, so a new name or a rename there survives a power loss.
  static func flushFolder(of url: URL) {
    let descriptor = open(url.deletingLastPathComponent().path, O_RDONLY | O_CLOEXEC)
    guard descriptor >= 0 else { return }
    _ = fsync(descriptor)
    close(descriptor)
  }

  /// Writes all of `data` at `offset` (`pwrite`, retried on EINTR and short writes).
  static func writeAll(_ data: Data, to descriptor: Int32, at offset: UInt64, path: String) throws {
    try data.withUnsafeBytes { buffer in
      var done = 0
      while done < buffer.count {
        let written = pwrite(descriptor, buffer.baseAddress! + done, buffer.count - done, off_t(offset) + off_t(done))
        if written < 0, errno == EINTR { continue }
        guard written > 0 else { throw JournalError.ioFailed(path: path, code: written < 0 ? errno : EIO) }
        done += written
      }
    }
  }

  /// `count` bytes from `offset` (`pread`, retried on EINTR); fewer only at the end of the file.
  static func readBytes(_ descriptor: Int32, from offset: UInt64, count: Int, path: String) throws -> Data {
    var data = Data(count: count)
    let got = try data.withUnsafeMutableBytes { buffer -> Int in
      var done = 0
      while done < count {
        let read = pread(descriptor, buffer.baseAddress! + done, count - done, off_t(offset) + off_t(done))
        if read < 0, errno == EINTR { continue }
        guard read >= 0 else { throw JournalError.ioFailed(path: path, code: errno) }
        if read == 0 { break }
        done += read
      }
      return done
    }
    return data.prefix(got)
  }
}
