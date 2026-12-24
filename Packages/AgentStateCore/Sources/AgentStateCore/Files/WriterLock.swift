import Darwin
import Foundation

/// One writer across processes (plan §3.7, R14, Review Focus 5): an exclusive `flock` on a lock file —
/// `agents/<id>/agent.lock`, `messages/<key>/ledger.lock`, `run/agent.lock`. The installed app and a
/// Debug build can share the data folder; only the holder writes. A second Corc gets nil and
/// stays read-only.
///
/// The lock lasts until `release()` or the process ends: the kernel drops a dead holder's lock, so a
/// crash never leaves it stuck. One holder within a process too — a second `tryAcquire` on the same
/// file opens its own descriptor, and `flock` refuses it like another process.
///
/// A `flock` belongs to the file, not its name. If the lock file is removed or replaced while held,
/// the next opener locks the new file and believes it is alone, so a holder checks `isStillAtPath`
/// before each write.
public final class WriterLock: @unchecked Sendable {
  /// How often `tryAcquire` opens the path again when the file changes between its open and its lock.
  static let maximumAttempts = 3

  public let lockFile: URL
  private let descriptor: Int32
  private let state = NSLock()
  private var isReleased = false

  private init(lockFile: URL, descriptor: Int32) {
    self.lockFile = lockFile
    self.descriptor = descriptor
  }

  deinit { release() }

  /// Takes the lock without waiting; nil when another holder has it. The lock file's folder must exist.
  /// The file is made 0600 and never followed if it is a link.
  public static func tryAcquire(_ lockFile: URL) throws -> WriterLock? {
    let path = lockFile.path
    for _ in 0..<maximumAttempts {
      let descriptor = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, PrivateFiles.fileMode)
      guard descriptor >= 0 else { throw AgentDataError.writeFailed(path, errno) }
      while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
        let failure = errno
        if failure == EINTR { continue }
        close(descriptor)
        if failure == EWOULDBLOCK { return nil }
        throw AgentDataError.writeFailed(path, failure)
      }
      // The file was removed or replaced between the open and the lock: this lock guards nothing that
      // another opener checks. Open the path again.
      guard isFile(descriptor, at: path) else {
        close(descriptor)
        continue
      }
      var info = stat()
      if fstat(descriptor, &info) == 0, info.st_mode & 0o777 != PrivateFiles.fileMode {
        _ = fchmod(descriptor, PrivateFiles.fileMode)
      }
      return WriterLock(lockFile: lockFile, descriptor: descriptor)
    }
    throw AgentDataError.writeFailed(path, EAGAIN)
  }

  public var isHeld: Bool { state.withLock { !isReleased } }

  /// Held, and the lock file at the path is still the one this lock is on.
  public var isStillAtPath: Bool {
    state.withLock { !isReleased && Self.isFile(descriptor, at: lockFile.path) }
  }

  /// Gives the lock up. Nothing may be written under it afterwards.
  public func release() {
    state.withLock {
      guard !isReleased else { return }
      isReleased = true
      flock(descriptor, LOCK_UN)
      close(descriptor)
    }
  }

  /// `path` names the file `descriptor` is open on (same device and inode, the path not a link).
  private static func isFile(_ descriptor: Int32, at path: String) -> Bool {
    var held = stat()
    var named = stat()
    guard fstat(descriptor, &held) == 0, lstat(path, &named) == 0 else { return false }
    return held.st_dev == named.st_dev && held.st_ino == named.st_ino
  }
}
