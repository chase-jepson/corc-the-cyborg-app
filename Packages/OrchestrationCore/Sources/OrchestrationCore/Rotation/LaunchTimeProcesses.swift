import Foundation

/// The helpers a pane's CLI started at launch — its MCP and plugin servers, with what they started then
/// (lane-proc R2b): every process that was in the CLI's tree before its session's first prompt, each by pid
/// and start time. They live as long as the CLI, so no rotation waits for one to end
/// (`ProtectedOperationScan.helpersInFlight`), whatever its process group (lane-mark8 item 2 step 3: the group is
/// no evidence). Each holds nothing itself, one process only: what one starts later is walked as the agent's
/// work (lane-mark4 item 3). A slow `SessionStart` hook, or an owner's `!` command run before the first prompt, is
/// in the set too, and counts the same. The 15 s startup grace misses them when they start late: behind the
/// folder trust dialog (23 s, headed QA 2026-10-11), or a slow `npx`.
///
/// Why it holds nothing a turn started, like a Stop hook a rotation must wait for: a read of the tree is
/// noted only with what the pane's signals said on a drain made AFTER that read
/// (`hasTurnActivity`): Claude's `UserPromptSubmit` hook writes its line before the turn can start a tool, so a
/// drain that shows no prompt, turn, tool or compaction proves every process in the earlier read came before
/// all of them. The first such activity closes the set for good. A process that starts later — a server that
/// restarts, a lazy language server — is not in it: it is read by when it was born (lane-mark6 item 1,
/// `ProtectedOperationScan.directChild`). One the agent's turn started is its work, as on main; one the CLI
/// started between turns is its own, and a rotation waits a minute for it (lane-mark8 item 2 step 7).
///
/// A value type: `noting` returns the next set. One set per pane; a new CLI process in the pane starts over.
public struct LaunchTimeProcesses: Sendable, Equatable {
  /// One process for good: a pid another process reuses comes with a new start time.
  struct Key: Hashable, Sendable {
    let pid: Int32
    let startMicroseconds: UInt64

    init(_ entry: ProcessSnapshotEntry) {
      pid = entry.pid
      startMicroseconds = entry.startMicroseconds
    }
  }

  /// The CLI process the set belongs to.
  private var root: Key?
  private var known: Set<Key> = []
  /// The session has had turn activity: nothing is added any more.
  private var isClosed = false
  /// When the note that closed the set was made: the activity came before it (lane-mark11 item 1).
  private var closedAt: Date?

  public init() {}

  public var count: Int { known.count }

  /// Whether `entry` was in the tree of the CLI process `root` before its session's first prompt.
  func contains(_ entry: ProcessSnapshotEntry, of root: ProcessSnapshotEntry) -> Bool {
    self.root == Key(root) && known.contains(Key(entry))
  }

  /// When the set of the CLI process `root` closed: the note made then had turn activity before it. nil while it is open, or for another CLI process. It no longer ends the
  /// startup (lane-mark13 item 8a): a Codex session's MCP servers are born as its first turn starts, after a tick may have closed the set.
  func closedAt(of root: ProcessSnapshotEntry) -> Date? {
    self.root == Key(root) ? closedAt : nil
  }

  /// Whether a note of `snapshot` could change the set: it is of another CLI process, or the set is still
  /// open and the tree holds a process it doesn't know. The caller drains the pane's signals only then.
  public func wantsNote(of snapshot: [ProcessSnapshotEntry], root: Int32) -> Bool {
    guard let rootEntry = snapshot.first(where: { $0.pid == root }) else { return false }
    guard self.root == Key(rootEntry) else { return isNewer(rootEntry) }
    return !isClosed && snapshot.contains { $0.pid != root && !known.contains(Key($0)) }
  }

  /// Notes one read of the CLI's tree. `hasTurnActivity`: whether the session had any prompt, turn, tool or
  /// compaction, on a drain of the pane's signals made after `snapshot` was read; nil when they couldn't say
  /// (the spool was not read to its end), which adds nothing. `now`: when that drain was made; a note that
  /// closes the set keeps it (`closedAt(of:)`).
  public func noting(
    _ snapshot: [ProcessSnapshotEntry], root: Int32, hasTurnActivity: Bool?, at now: Date = Date()
  ) -> LaunchTimeProcesses {
    guard let rootEntry = snapshot.first(where: { $0.pid == root }) else { return self }
    var next = self
    if self.root != Key(rootEntry) {
      // A read of an older CLI process that comes late never takes the pane's set back.
      guard isNewer(rootEntry) else { return self }
      next = LaunchTimeProcesses()
      next.root = Key(rootEntry)
    }
    guard !next.isClosed, let hasTurnActivity else { return next }
    guard !hasTurnActivity else {
      next.isClosed = true
      next.closedAt = now
      return next
    }
    next.known.formUnion(snapshot.lazy.filter { $0.pid != root }.map(Key.init))
    return next
  }

  /// `rootEntry` is a CLI process that started after the one the set belongs to (or the set has none).
  private func isNewer(_ rootEntry: ProcessSnapshotEntry) -> Bool {
    guard let root else { return true }
    return rootEntry.startMicroseconds > root.startMicroseconds
  }
}

/// Each pane's launch-time helpers, noted by the tick for the cutover's wait, which run on other threads.
public final class PaneLaunchProcesses: @unchecked Sendable {
  private let lock = NSLock()
  private var sets: [UUID: LaunchTimeProcesses] = [:]

  public init() {}

  public func value(of pane: UUID) -> LaunchTimeProcesses {
    lock.withLock { sets[pane] ?? LaunchTimeProcesses() }
  }

  /// `LaunchTimeProcesses.noting`, applied to the pane's set as it is now.
  public func note(_ snapshot: [ProcessSnapshotEntry], root: Int32, hasTurnActivity: Bool?, pane: UUID) {
    lock.withLock {
      sets[pane] = (sets[pane] ?? LaunchTimeProcesses()).noting(snapshot, root: root, hasTurnActivity: hasTurnActivity)
    }
  }

  /// Drops the sets of panes that are gone.
  public func keep(only panes: Set<UUID>) {
    lock.withLock { sets = sets.filter { panes.contains($0.key) } }
  }
}
