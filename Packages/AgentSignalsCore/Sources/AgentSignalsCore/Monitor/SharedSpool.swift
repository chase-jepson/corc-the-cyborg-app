import Foundation

/// One agent's `signals.jsonl`, shared by every monitor of that agent: a predecessor and its hidden
/// successor read the same file (review-i1b B3). Only this process rolls it (§3.7: it holds the
/// agent's journal lock; the hook never rolls and never locks): past its cap the file is renamed to
/// the rolled path, and after the hook's 200 ms deadline the roll is done. Each monitor then reads the
/// old file's last lines and follows the new file before its next spool read (`AgentPaneMonitor`), so
/// no monitor loses the old file's tail to another's roll. While a roll runs, no monitor reads the
/// spool: a read would find the new file and lose the old one's tail.
public final class SharedSpool: @unchecked Sendable {
  /// Past the hook's 200 ms deadline: a hook that opened the old file before the rename has written.
  public static let settleSeconds: TimeInterval = 0.25

  public let path: String
  public let rolledPath: String
  public let capBytes: UInt64
  /// Every spool read holds this shared; the roll's rename holds it exclusively (review-i1b round 2,
  /// N5): a read never sees the file replaced halfway, and never reads the old file's tail twice.
  private let rwlock: UnsafeMutablePointer<pthread_rwlock_t>
  /// Written only under the exclusive lock.
  private var rolling = false
  private var finished = 0

  public init(path: String, rolledPath: String, capBytes: UInt64) {
    self.path = path
    self.rolledPath = rolledPath
    self.capBytes = capBytes
    rwlock = .allocate(capacity: 1)
    pthread_rwlock_init(rwlock, nil)
  }

  deinit {
    pthread_rwlock_destroy(rwlock)
    rwlock.deallocate()
  }

  /// Runs `body` with the spool held for reading, told whether a roll runs and how many have finished.
  /// While a roll runs the spool must not be read: a read would find the new file and lose the old
  /// one's tail.
  public func reading<T>(_ body: (_ isRolling: Bool, _ finishedRolls: Int) throws -> T) rethrows -> T {
    pthread_rwlock_rdlock(rwlock)
    defer { pthread_rwlock_unlock(rwlock) }
    return try body(rolling, finished)
  }

  /// Whether a roll is running now, and how many have finished.
  public var state: (isRolling: Bool, finishedRolls: Int) {
    reading { ($0, $1) }
  }

  /// Rolls the spool when it passed its cap: renames it (while no read runs), runs `settle` (the wait
  /// past the hook's deadline), then marks the roll finished. Returns whether it rolled. Never holds the
  /// lock while it waits; a second caller during a roll returns false.
  @discardableResult
  public func rollIfNeeded(settle: () -> Void) -> Bool {
    guard let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? UInt64, size > capBytes
    else { return false }
    let renamed = exclusively { () -> Bool in
      guard !rolling else { return false }
      guard Darwin.rename(path, rolledPath) == 0 else { return false }
      rolling = true
      return true
    }
    guard renamed else { return false }
    settle()
    exclusively {
      rolling = false
      finished += 1
    }
    return true
  }

  private func exclusively<T>(_ body: () -> T) -> T {
    pthread_rwlock_wrlock(rwlock)
    defer { pthread_rwlock_unlock(rwlock) }
    return body()
  }
}
