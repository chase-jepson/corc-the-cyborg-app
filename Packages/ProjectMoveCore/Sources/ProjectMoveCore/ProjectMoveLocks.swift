import AgentStateCore
import Darwin
import Foundation
import PlaybookCore
import PlaybookRunner

/// The running app's claims on the data folder, tried without waiting: the bridge's `run/agent.lock`
/// (`AgentDataLayout.bridgeLockFile`), the Playbooks scheduler's `playbooks/scheduler.lock` and each moved
/// message folder's `ledger.lock`. A held app lock means the app (whichever build, by its old name or its new
/// one) runs on this folder; a held ledger lock, that the app or an agent it started still writes messages
/// there. Either refuses.
enum ProjectMoveLocks {
  /// The dry run's check: each lock file that is there is tried and let go at once. Nothing is created.
  static func checkFree(_ sources: ProjectMoveSources, messageKeys: [String] = []) throws(ProjectMoveError) {
    let layout = try layout(sources)
    for file in [layout.bridgeLockFile, sources.playbooks.lockFile] { try probe(file, sources, isLedger: false) }
    for file in ledgerLocks(layout, messageKeys) { try probe(file, sources, isLedger: true) }
  }

  /// What `--go` holds from its first check to its last write, through the owners' own lock types: the
  /// bridge lock, when its file is there (the app makes it at every launch), and the scheduler lock, when
  /// the Playbooks folder is there (with nothing in it there is nothing of it to rewrite). Taking them may
  /// make `playbooks/scheduler.lock` and set the lock files and `playbooks/` to the owners' modes (0600,
  /// 0700); nothing else is made before the first change. The ledger locks are checked like the dry run's.
  final class Hold: @unchecked Sendable {
    let bridge: WriterLock?
    let scheduler: SchedulerLockHandle?

    init(bridge: WriterLock?, scheduler: SchedulerLockHandle?) {
      self.bridge = bridge
      self.scheduler = scheduler
    }

    func release() {
      scheduler?.release()
      bridge?.release()
    }
  }

  static func take(_ sources: ProjectMoveSources) throws(ProjectMoveError) -> Hold {
    let layout = try layout(sources)
    var bridge: WriterLock?
    if ProjectMoveFiles.exists(layout.bridgeLockFile) {
      do {
        bridge = try WriterLock.tryAcquire(layout.bridgeLockFile)
      } catch {
        throw .lockFailed(sources.relative(layout.bridgeLockFile), String(describing: error))
      }
      guard bridge != nil else { throw .appRunning(sources.relative(layout.bridgeLockFile)) }
    }
    guard ProjectMoveFiles.isFolder(sources.playbooks.url) else { return Hold(bridge: bridge, scheduler: nil) }
    let scheduler: SchedulerLockHandle?
    do {
      scheduler = try SchedulerLock.tryAcquire(in: sources.playbooks)
    } catch {
      bridge?.release()
      throw .lockFailed(sources.relative(sources.playbooks.lockFile), String(describing: error))
    }
    guard let scheduler else {
      bridge?.release()
      throw .appRunning(sources.relative(sources.playbooks.lockFile))
    }
    return Hold(bridge: bridge, scheduler: scheduler)
  }

  static func checkLedgersFree(_ sources: ProjectMoveSources, messageKeys: [String]) throws(ProjectMoveError) {
    for file in ledgerLocks(try layout(sources), messageKeys) { try probe(file, sources, isLedger: true) }
  }

  private static func layout(_ sources: ProjectMoveSources) throws(ProjectMoveError) -> AgentDataLayout {
    do {
      return try AgentDataLayout(dataFolder: sources.dataFolder)
    } catch {
      throw .dataFolderUnusable(sources.dataFolder.path, String(describing: error))
    }
  }

  private static func ledgerLocks(_ layout: AgentDataLayout, _ keys: [String]) -> [URL] {
    keys.compactMap(ProjectKey.init(rawValue:)).map(layout.ledgerLockFile)
  }

  /// A lock file that is there is tried without waiting (opened read-only, never followed, never created).
  private static func probe(_ file: URL, _ sources: ProjectMoveSources, isLedger: Bool) throws(ProjectMoveError) {
    let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else {
      if errno == ENOENT { return }
      throw .lockCheckFailed(file.path, errno)
    }
    defer { close(descriptor) }
    while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
      let failure = errno
      if failure == EINTR { continue }
      if failure == EWOULDBLOCK { throw isLedger ? .ledgerInUse(sources.relative(file)) : .appRunning(sources.relative(file)) }
      throw .lockCheckFailed(file.path, failure)
    }
    flock(descriptor, LOCK_UN)
  }
}
