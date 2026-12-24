import Darwin
import Foundation

/// A failed file-system call and its `errno`.
public struct DataFolderIOError: Error, Equatable, Sendable {
  public let code: Int32

  public init(code: Int32) {
    self.code = code
  }
}

/// The non-blocking try of a lock file.
public enum DataFolderLockAttempt: Sendable {
  /// Taken: hold it until the move is done, then release it.
  case taken(DataFolderLockHold)
  /// No lock file (or no `run` folder): no app holds one.
  case noLockFile
  /// Another process holds it.
  case held
  case failed(code: Int32)
}

/// A taken lock. `release` gives it up; only the first call counts. A hold that is dropped unreleased
/// releases itself, so a lost hold can never keep the bridge from its lock.
public final class DataFolderLockHold: Sendable {
  private let releaseOnce: SendableOnce

  public init(release: @escaping @Sendable () -> Void) {
    releaseOnce = SendableOnce(release)
  }

  deinit { release() }

  public func release() {
    releaseOnce.run()
  }
}

/// Every effect of the data-folder move, so a test can put its own faults in (plan R1 #4). None of these
/// waits: the move runs on the main thread at launch (LOW-10).
public protocol DataFolderFileSystem: Sendable {
  /// What is at `path`, by `lstat`: never follows a link.
  func entry(at path: String) -> DataFolderEntry
  /// A try of `lockFile`'s `flock`, never waiting. A lock file that is a link is never followed.
  func tryLock(_ lockFile: String) -> DataFolderLockAttempt
  /// `renamex_np(from, to, RENAME_EXCL)`: fails if anything is at `to`, an empty folder too.
  func renameExclusive(from: String, to: String) throws(DataFolderIOError)
  /// Flushes `folder` to the disk, so a rename or a new name in it survives a power loss.
  func flushFolder(_ folder: String) throws(DataFolderIOError)
  /// A symbolic link at `path` holding `target` as given; fails if anything is at `path`.
  func makeLink(at path: String, target: String) throws(DataFolderIOError)
  /// Writes `data` to `folder/name` whole or not at all (a flushed temporary file, then a rename), mode 0600.
  /// Makes `folder` (0700) when it is missing; one that is a link or a file is refused.
  func writeFile(_ data: Data, named name: String, inFolder folder: String) throws(DataFolderIOError)
  /// The file at `path`, never through a link; nil when there is none.
  func readFile(at path: String) throws(DataFolderIOError) -> Data?
  /// Removes the file (or link) at `path`; never a folder.
  func removeFile(at path: String) throws(DataFolderIOError)
  /// Removes the EMPTY folder at `path`; a folder with anything in it stays.
  func removeEmptyFolder(at path: String) throws(DataFolderIOError)
}

/// The real file system.
public struct LiveDataFolderFileSystem: DataFolderFileSystem {
  static let folderMode: mode_t = 0o700
  static let fileMode: mode_t = 0o600
  /// A record is a few hundred bytes; anything this large is not one.
  static let largestReadBytes = 1 << 20

  public init() {}

  public func entry(at path: String) -> DataFolderEntry {
    var info = stat()
    guard lstat(path, &info) == 0 else {
      let code = errno
      return code == ENOENT ? .absent : .unreadable(code: code)
    }
    switch info.st_mode & S_IFMT {
    case S_IFDIR: return .folder
    case S_IFLNK: return Self.linkEntry(path)
    default: return .other
    }
  }

  public func tryLock(_ lockFile: String) -> DataFolderLockAttempt {
    // O_NONBLOCK: an open of a pipe would wait for a writer. O_NOFOLLOW: a link is refused (ELOOP).
    let descriptor = open(lockFile, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else {
      let code = errno
      return code == ENOENT ? .noLockFile : .failed(code: code)
    }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
      close(descriptor)
      return .failed(code: EFTYPE)
    }
    while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
      let code = errno
      if code == EINTR { continue }
      close(descriptor)
      return code == EWOULDBLOCK ? .held : .failed(code: code)
    }
    return .taken(
      DataFolderLockHold {
        flock(descriptor, LOCK_UN)
        close(descriptor)
      })
  }

  public func renameExclusive(from: String, to: String) throws(DataFolderIOError) {
    guard renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 else { throw DataFolderIOError(code: errno) }
  }

  public func flushFolder(_ folder: String) throws(DataFolderIOError) {
    let descriptor = open(folder, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard descriptor >= 0 else { throw DataFolderIOError(code: errno) }
    defer { close(descriptor) }
    guard Self.flushToDisk(descriptor) else { throw DataFolderIOError(code: errno) }
  }

  public func makeLink(at path: String, target: String) throws(DataFolderIOError) {
    guard symlink(target, path) == 0 else { throw DataFolderIOError(code: errno) }
  }

  public func writeFile(_ data: Data, named name: String, inFolder folder: String) throws(DataFolderIOError) {
    let madeFolder = try Self.makeOwnFolder(folder)
    let temporary = folder + "/.tmp-" + UUID().uuidString.prefix(8)
    let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, Self.fileMode)
    guard descriptor >= 0 else { throw DataFolderIOError(code: errno) }
    var isPlaced = false
    defer {
      if !isPlaced { unlink(temporary) }
    }
    do {
      defer { close(descriptor) }
      // The umask can only narrow the mode; set it outright.
      guard fchmod(descriptor, Self.fileMode) == 0 else { throw DataFolderIOError(code: errno) }
      try Self.writeAll(data, to: descriptor)
      guard Self.flushToDisk(descriptor) else { throw DataFolderIOError(code: errno) }
    }
    guard rename(temporary, folder + "/" + name) == 0 else { throw DataFolderIOError(code: errno) }
    isPlaced = true
    try flushFolder(folder)
    if madeFolder { try flushFolder((folder as NSString).deletingLastPathComponent) }
  }

  public func readFile(at path: String) throws(DataFolderIOError) -> Data? {
    let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else {
      let code = errno
      if code == ENOENT { return nil }
      throw DataFolderIOError(code: code)
    }
    defer { close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0 else { throw DataFolderIOError(code: errno) }
    guard info.st_mode & S_IFMT == S_IFREG else { throw DataFolderIOError(code: EFTYPE) }
    guard info.st_size <= Self.largestReadBytes else { throw DataFolderIOError(code: EFBIG) }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4_096)
    while true {
      let count = read(descriptor, &buffer, buffer.count)
      if count < 0, errno == EINTR { continue }
      guard count >= 0 else { throw DataFolderIOError(code: errno) }
      if count == 0 { return data }
      data.append(contentsOf: buffer[0..<count])
      guard data.count <= Self.largestReadBytes else { throw DataFolderIOError(code: EFBIG) }
    }
  }

  public func removeFile(at path: String) throws(DataFolderIOError) {
    guard unlink(path) == 0 else { throw DataFolderIOError(code: errno) }
  }

  public func removeEmptyFolder(at path: String) throws(DataFolderIOError) {
    guard rmdir(path) == 0 else { throw DataFolderIOError(code: errno) }
  }

  private static func linkEntry(_ path: String) -> DataFolderEntry {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
    let count = readlink(path, &buffer, buffer.count - 1)
    guard count >= 0 else { return .unreadable(code: errno) }
    let bytes = buffer[0..<count].map { UInt8(bitPattern: $0) }
    return .link(target: String(decoding: bytes, as: UTF8.self))
  }

  /// Makes `folder` (its parent exists) 0700; an existing one must be a real folder. True when made here.
  private static func makeOwnFolder(_ folder: String) throws(DataFolderIOError) -> Bool {
    if mkdir(folder, folderMode) == 0 {
      guard chmod(folder, folderMode) == 0 else { throw DataFolderIOError(code: errno) }
      return true
    }
    let made = errno
    guard made == EEXIST else { throw DataFolderIOError(code: made) }
    var info = stat()
    guard lstat(folder, &info) == 0 else { throw DataFolderIOError(code: errno) }
    guard info.st_mode & S_IFMT == S_IFDIR else { throw DataFolderIOError(code: ENOTDIR) }
    return false
  }

  /// Writes all of `data` (retried on EINTR and short writes).
  private static func writeAll(_ data: Data, to descriptor: Int32) throws(DataFolderIOError) {
    let failure: Int32? = data.withUnsafeBytes { buffer in
      var done = 0
      while done < buffer.count {
        let written = write(descriptor, buffer.baseAddress! + done, buffer.count - done)
        if written < 0, errno == EINTR { continue }
        guard written > 0 else { return written < 0 ? errno : EIO }
        done += written
      }
      return nil
    }
    if let failure { throw DataFolderIOError(code: failure) }
  }

  /// `F_FULLFSYNC` asks the drive itself to flush (on macOS a plain `fsync` stops at the drive's cache).
  /// Only a volume that can't do it gets `fsync`. False when the data may not be on disk; `errno` says why.
  private static func flushToDisk(_ descriptor: Int32) -> Bool {
    if fcntl(descriptor, F_FULLFSYNC) == 0 { return true }
    guard [ENOTSUP, EOPNOTSUPP, EINVAL, ENOTTY].contains(errno) else { return false }
    return fsync(descriptor) == 0
  }
}

/// Runs a closure at most once, from any thread.
private final class SendableOnce: @unchecked Sendable {
  private let lock = NSLock()
  private var action: (@Sendable () -> Void)?

  init(_ action: @escaping @Sendable () -> Void) {
    self.action = action
  }

  func run() {
    let pending = lock.withLock { () -> (@Sendable () -> Void)? in
      defer { action = nil }
      return action
    }
    pending?()
  }
}
