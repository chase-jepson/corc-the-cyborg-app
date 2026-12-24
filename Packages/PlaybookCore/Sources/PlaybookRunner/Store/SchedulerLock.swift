import Darwin
import Foundation

/// One scheduler across processes (plan §3.10, A7): an exclusive `flock` on
/// `playbooks/scheduler.lock`. A Debug build and the installed app share the data folder; only the
/// process that holds this lock takes slots, starts runs, sweeps at launch and writes the stores. A
/// second Corc gets nil and schedules nothing.
public enum SchedulerLock {
  /// Takes the lock without waiting. nil: another process holds it. The lock lasts until the handle
  /// is released (or the process ends — the kernel drops a dead holder's lock, so a crash never
  /// leaves it stuck).
  public static func tryAcquire(in folder: PlaybookDataFolder) throws -> SchedulerLockHandle? {
    try folder.makeFolders(upTo: folder.url)
    let path = folder.lockFile.path
    let descriptor = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, PlaybookDataFolder.fileMode)
    guard descriptor >= 0 else { throw PlaybookStoreError.writeFailed(path, errno) }
    while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
      let failure = errno
      if failure == EINTR { continue }
      close(descriptor)
      if failure == EWOULDBLOCK { return nil }
      throw PlaybookStoreError.writeFailed(path, failure)
    }
    return SchedulerLockHandle(folder: folder, descriptor: descriptor)
  }
}

/// Proof that this process holds the scheduler lock. Every store write takes one, so code that does
/// not hold the lock cannot write state, run records or ledgers. Writes from this process are also
/// serialized through it, one at a time.
public final class SchedulerLockHandle: @unchecked Sendable {
  public let folder: PlaybookDataFolder
  private let descriptor: Int32
  private let state = NSLock()
  private var isReleased = false
  /// A held-runs index rebuild is under way in the background (one at a time).
  private var isRebuildingIndex = false
  /// One write at a time from this process (a run, a control, the sweep).
  private let writes = NSRecursiveLock()
  /// Writes finished under `writes`.
  private var finishedWrites = 0

  init(folder: PlaybookDataFolder, descriptor: Int32) {
    self.folder = folder
    self.descriptor = descriptor
  }

  deinit { release() }

  public var isHeld: Bool { state.withLock { !isReleased } }

  /// Gives the lock up. Nothing may be written with this handle afterwards.
  public func release() {
    state.withLock {
      guard !isReleased else { return }
      isReleased = true
      flock(descriptor, LOCK_UN)
      close(descriptor)
    }
  }

  /// Runs `body` as this process's only writer, while the lock is held for `folder`.
  func write<T>(in folder: PlaybookDataFolder, _ body: () throws -> T) throws -> T {
    try writes.withLock {
      guard isHeld, folder == self.folder else { throw PlaybookStoreError.lockNotHeld }
      defer { finishedWrites += 1 }
      return try body()
    }
  }

  /// How many writes this process has finished under the lock. A walk made outside the lock compares
  /// it before and after, so a write that landed while it walked is never missed
  /// (`PlaybookRunStore.rebuildHeldRunIndex`). Waits for a write in progress.
  var writeCount: Int { writes.withLock { finishedWrites } }

  /// Claims the one background rebuild of the held-runs index; false when one is under way.
  func claimIndexRebuild() -> Bool {
    state.withLock {
      guard !isRebuildingIndex else { return false }
      isRebuildingIndex = true
      return true
    }
  }

  func endIndexRebuild() {
    state.withLock { isRebuildingIndex = false }
  }
}
