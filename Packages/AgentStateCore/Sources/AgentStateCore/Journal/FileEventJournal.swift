import Foundation

/// The on-disk `EventJournal` (plan §3.7): one append-only file per stream in `folder`
/// (`<stream>.log`, mode 0600), one line per append (`JournalLine`), fsynced before `append` returns.
///
/// - **CAS.** An append checks the head and writes under one lock, so two contenders at one revision
///   cannot both win; across processes only the lock holder writes at all.
/// - **One writer per folder.** `open` takes the folder's `WriterLock`. A second process — the
///   installed app beside a Debug build — gets `access == .readOnly(.anotherWriter)`: it reads, and
///   every append throws `JournalError.readOnly` (Review Focus 5). A writer whose lock file is removed
///   or replaced stops writing for good (`.lockLost`): another process may hold the new one.
/// - **Torn last line ignored.** A line with no newline is a write that never finished: readers leave
///   it out, and the writer cuts it before its next append. A tail that is a whole, valid line missing
///   only its newline is not torn — an outside edit took the newline — and is refused, never cut.
/// - **Changed outside.** A file replaced, cut short, or given lines by anything but this writer stops
///   the writer for good (`.readOnly(.changedOutside)`) until the journal is opened again.
/// - **Corrupt middle refused.** A committed line that can't be used fails the whole stream with
///   `JournalError.corrupt`. Nothing skips it, and nothing rewrites the file: a person can still look
///   at it, and the agent's automation stays off until then (A23). This includes a last line that
///   power loss left as zero bytes followed by a newline: that write was never acknowledged (its flush
///   never finished), but the stream still fails closed. There is no repair path yet; a later "set the
///   unacknowledged last line aside" action would be one.
///
/// Every call does its file work — `pwrite`, `F_FULLFSYNC` — under one lock, on the calling thread,
/// including the `async` forms: never call it from the main actor.
///
/// The writer reads each stream once and then keeps it in memory: it is the only writer. A read-only
/// journal reads the lines added since its last look on every call.
public final class FileEventJournal: EventJournal, @unchecked Sendable {
  public let folder: URL
  private let writerLock: WriterLock?
  private let mutex = NSLock()
  private var currentAccess: JournalAccess
  private var streams: [JournalStream: StreamFileState] = [:]
  /// Flushes a written line to disk before `append` returns. A seam for the order pin only.
  var diskFlush: @Sendable (Int32) -> Bool = PrivateFiles.flushToDisk

  private init(folder: URL, access: JournalAccess, writerLock: WriterLock?) {
    self.folder = folder
    self.currentAccess = access
    self.writerLock = writerLock
  }

  deinit { writerLock?.release() }

  /// Opens the journal in `folder`, taking `lockFile`'s lock without waiting. Got it: this process
  /// writes, and `folder` is made (mode 0700; its parent must exist). Another holder has it: the
  /// journal opens read-only and says so in `access`. Prefer `AgentDataLayout.openAgentJournal(_:)` and
  /// `openMessageJournal(_:)`: they pair each folder with its one lock file, and two lock files for one
  /// folder make two writers.
  public static func open(folder: URL, lockFile: URL) throws -> FileEventJournal {
    guard let lock = try WriterLock.tryAcquire(lockFile) else {
      return FileEventJournal(folder: folder, access: .readOnly(.anotherWriter), writerLock: nil)
    }
    do {
      try PrivateFiles.makeOwnFolder(folder.path)
    } catch {
      lock.release()
      throw error
    }
    return FileEventJournal(folder: folder, access: .writer, writerLock: lock)
  }

  /// Opens the journal in `folder` to read only. Takes no lock and makes nothing.
  public static func openReadOnly(folder: URL) -> FileEventJournal {
    FileEventJournal(folder: folder, access: .readOnly(.requested), writerLock: nil)
  }

  public var access: JournalAccess { mutex.withLock { currentAccess } }

  /// Gives the writer lock up — also after the writer stopped (`.changedOutside`), so the journal can be
  /// opened again in this process. The journal only reads from then on, and keeps a stop reason.
  public func close() {
    mutex.withLock {
      guard let writerLock, writerLock.isHeld else { return }
      writerLock.release()
      if currentAccess == .writer { currentAccess = .readOnly(.closed) }
    }
  }

  public func fileURL(of stream: JournalStream) -> URL {
    folder.appendingPathComponent(stream.fileName, isDirectory: false)
  }

  // MARK: EventJournal

  @discardableResult
  public func append(
    stream: JournalStream,
    expectedRevision: UInt64,
    commandID: UUID,
    events: [Data]
  ) async throws -> ClosedRange<UInt64> {
    try appendNow(stream: stream, expectedRevision: expectedRevision, commandID: commandID, events: events)
  }

  public func read(stream: JournalStream, after revision: UInt64) async throws -> [EventRecord] {
    try readNow(stream: stream, after: revision)
  }

  public func head(of stream: JournalStream) async throws -> UInt64 {
    try mutex.withLock { try loadedState(stream).head }
  }

  // MARK: Synchronous forms, for callers with no async context

  /// `append`, without `await`.
  @discardableResult
  public func appendNow(
    stream: JournalStream,
    expectedRevision: UInt64,
    commandID: UUID,
    events: [Data]
  ) throws -> ClosedRange<UInt64> {
    try mutex.withLock {
      if case .readOnly(let reason) = currentAccess { throw JournalError.readOnly(reason) }
      try checkLockStillHeld()
      try JournalLimits.check(events)
      var state = try loadedState(stream)
      // Idempotent replay: a commandID the stream already holds adds nothing and returns its range —
      // for the same events only.
      if let existing = state.commands[commandID] {
        guard state.payloads(in: existing) == events else { throw JournalError.commandReused }
        return existing
      }
      guard state.head == expectedRevision else {
        throw JournalError.revisionConflict(expected: expectedRevision, actual: state.head)
      }
      let line = JournalLine(first: state.head + 1, command: commandID, payloads: events)
      // Out of the dictionary first, so the append grows the only copy. After a failure it stays out:
      // the file may hold more or less than this state, and is read again next time.
      streams[stream] = nil
      do {
        try StreamFile.append(
          line, encoded: try line.encoded(), payloads: events, to: &state, stream: stream, url: fileURL(of: stream),
          flush: diskFlush)
      } catch JournalError.changedOutside(let path) {
        // Sticky: a writer that builds on a file it did not write forks the history (an older copy put
        // back, an edited line). Stop until the journal is opened again.
        currentAccess = .readOnly(.changedOutside)
        throw JournalError.changedOutside(path: path)
      }
      streams[stream] = state
      return line.revisions
    }
  }

  /// `read`, without `await`.
  public func readNow(stream: JournalStream, after revision: UInt64) throws -> [EventRecord] {
    try mutex.withLock {
      let state = try loadedState(stream)
      guard revision < state.head else { return [] }
      // Revisions are contiguous from 1, so revision r sits at index r - 1.
      return Array(state.records[Int(revision)...])
    }
  }

  /// The writer's kept state, read once; a reader's, brought up to date on every call. Call under
  /// `mutex`. A stream that fails to read stays dropped, so the next call reads it from the start.
  ///
  /// While this process holds the lock nobody else is writing, so a whole, valid last line with no
  /// newline is not a write in progress — an outside edit took the newline — and the load refuses it
  /// (`changedOutside`) rather than show the history without it. A reader with no lock leaves such a
  /// line out: it may be mid-write.
  private func loadedState(_ stream: JournalStream) throws -> StreamFileState {
    if currentAccess == .writer, let kept = streams[stream] { return kept }
    // Out of the dictionary first, so the refresh grows the only copy.
    var state = streams.removeValue(forKey: stream) ?? StreamFileState()
    let holdsLock = writerLock?.isHeld ?? false
    try StreamFile.refresh(&state, stream: stream, url: fileURL(of: stream), refusingWholeTail: holdsLock)
    streams[stream] = state
    return state
  }

  /// The writer stops for good when its lock file was removed or replaced: another Corc can lock
  /// the new file and write too. Call under `mutex`.
  private func checkLockStillHeld() throws {
    guard let writerLock, !writerLock.isStillAtPath else { return }
    writerLock.release()
    currentAccess = .readOnly(.lockLost)
    throw JournalError.readOnly(.lockLost)
  }
}
