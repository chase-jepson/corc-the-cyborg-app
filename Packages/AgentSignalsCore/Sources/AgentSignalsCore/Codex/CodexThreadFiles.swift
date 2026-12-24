import Foundation

/// A file read in pieces, so a test can stand in for the disk (a slow one, a read that fails).
public protocol CodexFileReading: Sendable {
  func size() throws -> UInt64
  func read(at offset: UInt64, count: Int) throws -> Data
}

/// How opening a file went.
public enum CodexFileOpening: Sendable {
  case missing
  case failed
  case opened(any CodexFileReading)
}

/// What a scan of a rollout's earlier records found (M3, #89): what its sub-agent records say, and the newest one's stamp. A record with no
/// stamp, and a history Corc couldn't read to its end, count as the newest there is: they may be this launch's (fail closed).
public struct CodexSubAgentHistory: Sendable, Equatable {
  public let ledger: CodexSubAgentLedger
  public let newestAt: Date?

  public init(ledger: CodexSubAgentLedger, newestAt: Date?) {
    self.ledger = ledger
    self.newestAt = newestAt
  }

  static let empty = CodexSubAgentHistory(ledger: CodexSubAgentLedger(), newestAt: nil)
  static let unreadable = CodexSubAgentHistory(ledger: .unreadable, newestAt: .distantFuture)
}

/// The reads behind a Codex pane's `CodexThreadWatch` (review-cx9 MUST-B): the followed rollout's earlier
/// records, scanned once for a spawned sub-agent, and the thread's name from Codex's session index. They run
/// on this pane's own serial queue, never under the monitor's lock — the main thread takes that lock on every
/// key and every verdict — and report back when done; until then the watch fails closed.
public final class CodexThreadFiles: @unchecked Sendable {
  public typealias Opener = @Sendable (String) -> CodexFileOpening

  /// The largest rollout scanned for earlier spawns; a larger one counts as having one.
  static let maximumHistoryBytes: UInt64 = 512 * 1024 * 1024
  /// One read of the scan.
  static let chunkBytes = 4 * 1024 * 1024
  /// The longest line decoded around a marker hit; a hit in a longer line counts as a sub-agent.
  static let maximumLineBytes = 1024 * 1024
  /// The most session-index bytes read in one look; more new bytes leave the name unknown.
  static let maximumIndexReadBytes: UInt64 = 64 * 1024 * 1024
  /// Bytes every `subAgentThread` record holds (`CodexRolloutRecordParser`); a line with none is never decoded.
  static let markerNeedles = ["\"spawn_agent\"", "\"send_message\"", "\"SubAgentActivity\"", "\"CollabAgentToolCall\"", "\"sub_agent_activity\""]
    .map { Data($0.utf8) }

  public typealias Lister = @Sendable (String) -> [String]?

  private let open: Opener
  private let list: Lister
  private let queue: DispatchQueue
  private let lock = NSLock()
  private var isNameRefreshQueued = false
  private var isSubAgentLookQueued = false
  /// The sub-agents' own rollouts; touched on `queue` only.
  private var subAgentFiles = CodexSubAgentFilesTail()
  /// The session-index reading of the rollout followed last; touched on `queue` only.
  private var names: NameState?

  public init(
    open: @escaping Opener = CodexThreadFiles.openOnDisk, list: @escaping Lister = CodexThreadFiles.listOnDisk,
    label: String = "CommandOS.codex-thread-files"
  ) {
    self.open = open
    self.list = list
    queue = DispatchQueue(label: label, qos: .utility)
  }

  /// Scans `path`'s records for a spawned sub-agent on this worker's queue, then reports.
  public func scanHistory(of path: String, then report: @escaping @Sendable (CodexSubAgentHistory) -> Void) {
    let open = self.open
    queue.async { report(Self.history(open(path))) }
  }

  /// Reads what Codex's session index gained for `path`'s thread on this worker's queue, then reports the
  /// newest name (nil when there is none or it can't be read). One refresh is queued at a time.
  public func refreshName(ofRolloutAt path: String, then report: @escaping @Sendable (String?) -> Void) {
    let shouldQueue = lock.withLock { () -> Bool in
      guard !isNameRefreshQueued else { return false }
      isNameRefreshQueued = true
      return true
    }
    guard shouldQueue else { return }
    queue.async { [self] in
      lock.withLock { isNameRefreshQueued = false }
      report(readName(ofRolloutAt: path))
    }
  }

  /// Reads on in each sub-agent's own rollout on this worker's queue, then reports. One look is queued at a time.
  public func lookAtSubAgents(_ refs: [CodexSubAgentRef], rollout: String, then report: @escaping @Sendable (CodexSubAgentFilesReport) -> Void) {
    let shouldQueue = lock.withLock { () -> Bool in
      guard !isSubAgentLookQueued else { return false }
      isSubAgentLookQueued = true
      return true
    }
    guard shouldQueue else { return }
    queue.async { [self] in
      lock.withLock { isSubAgentLookQueued = false }
      report(subAgentFiles.look(at: refs, rollout: rollout, open: open, list: list))
    }
  }

  /// The same for a write about to start: its own look, always queued, done when this returns.
  public func lookAtSubAgentsNow(_ refs: [CodexSubAgentRef], rollout: String) async -> CodexSubAgentFilesReport {
    await withCheckedContinuation { continuation in
      queue.async { [self] in
        continuation.resume(returning: subAgentFiles.look(at: refs, rollout: rollout, open: open, list: list))
      }
    }
  }

  /// The same as `refreshName` for a write about to start, waited for up to `seconds` (round D): the name the session index gives `path`'s thread now. Nil when there
  /// is none, it can't be read, or the read took longer: then it counts as unread. A read that runs late still finishes on the queue, and its answer goes nowhere.
  func readNameNow(ofRolloutAt path: String, within seconds: TimeInterval) async -> String? {
    await withCheckedContinuation { continuation in
      let answer = OneAnswer(continuation)
      queue.async { [self] in answer.give(readName(ofRolloutAt: path)) }
      DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds) { answer.give(nil) }
    }
  }

  /// The folder the rollout at `path` names in its first line, its own `session_meta` (`cwd`), read on this worker's queue, then reported (round D): a resumed
  /// conversation's first line is older than the pane, so the tail never reads it. Nil when the file has no whole first line yet, or it names none. In memory only.
  func readFolder(ofRolloutAt path: String, then report: @escaping @Sendable (String?) -> Void) {
    let open = self.open
    queue.async { report(Self.folder(open(path))) }
  }

  /// The first line's `cwd`, from at most `maximumLineBytes`.
  static func folder(_ opening: CodexFileOpening) -> String? {
    guard case .opened(let reader) = opening, let size = try? reader.size(), size > 0,
      let data = try? reader.read(at: 0, count: Int(min(size, UInt64(maximumLineBytes)))), let end = data.firstIndex(of: UInt8(ascii: "\n")),
      case .sessionMeta(_, _, _, let cwd) = CodexRolloutRecordParser.parse(line: Data(data[data.startIndex..<end])).record
    else { return nil }
    return cwd
  }

  /// Waits for every read queued so far (tests).
  func waitUntilIdle() {
    queue.sync {}
  }

  // MARK: The disk

  /// A regular file opened for reading; nothing there is `missing`; anything else `failed`.
  public static func openOnDisk(_ path: String) -> CodexFileOpening {
    var info = stat()
    guard stat(path, &info) == 0 else { return errno == ENOENT || errno == ENOTDIR ? .missing : .failed }
    guard info.st_mode & S_IFMT == S_IFREG, let handle = FileHandle(forReadingAtPath: path) else { return .failed }
    return .opened(DiskFile(handle: handle))
  }

  /// The names in a folder; nil when it can't be listed.
  public static func listOnDisk(_ folder: String) -> [String]? {
    try? FileManager.default.contentsOfDirectory(atPath: folder)
  }

  private final class DiskFile: CodexFileReading, @unchecked Sendable {
    private let handle: FileHandle

    init(handle: FileHandle) {
      self.handle = handle
    }

    deinit { try? handle.close() }

    func size() throws -> UInt64 { try handle.seekToEnd() }

    func read(at offset: UInt64, count: Int) throws -> Data {
      try handle.seek(toOffset: offset)
      return try handle.read(upToCount: count) ?? Data()
    }
  }

  // MARK: The history scan

  /// Whether the opened rollout holds a `subAgentThread` record, in time linear in its size: each read is
  /// searched once for the marker bytes, with an overlap of the longest marker less one byte, and only the
  /// line around a hit is decoded — at most once per line. A file that isn't there has none (its records
  /// will all be tailed). One that can't be opened, sized or read to its end (a short read included), one larger than
  /// `maximumHistoryBytes`, and a hit in a line longer than `maximumLineBytes` count as having one (fail
  /// closed). `searched` gets the size of each span searched (tests).
  static func historyHasSubAgent(
    _ opening: CodexFileOpening, chunkBytes: Int = chunkBytes, maximumLineBytes: Int = maximumLineBytes,
    searched: (Int) -> Void = { _ in }
  ) -> Bool {
    historySubAgents(opening, chunkBytes: chunkBytes, maximumLineBytes: maximumLineBytes, searched: searched).hasAny
  }

  /// The same scan, to the file's end, with what its `subAgentThread` records say of each sub-agent's life (M3).
  static func historySubAgents(
    _ opening: CodexFileOpening, chunkBytes: Int = chunkBytes, maximumLineBytes: Int = maximumLineBytes,
    searched: (Int) -> Void = { _ in }
  ) -> CodexSubAgentLedger {
    history(opening, chunkBytes: chunkBytes, maximumLineBytes: maximumLineBytes, searched: searched).ledger
  }

  /// The same, with the newest of those records' stamps: whether a sub-agent is this launch's (#89).
  static func history(
    _ opening: CodexFileOpening, chunkBytes: Int = chunkBytes, maximumLineBytes: Int = maximumLineBytes,
    searched: (Int) -> Void = { _ in }
  ) -> CodexSubAgentHistory {
    let reader: any CodexFileReading
    switch opening {
    case .missing: return .empty
    case .failed: return .unreadable
    case .opened(let opened): reader = opened
    }
    var found = CodexSubAgentLedger()
    var newest: Date?
    do {
      let size = try reader.size()
      guard size <= maximumHistoryBytes else { return .unreadable }
      let overlap = (markerNeedles.map(\.count).max() ?? 1) - 1
      var offset: UInt64 = 0
      var tail = Data()
      var openLineStart: UInt64 = 0
      var decidedThrough: UInt64 = 0
      while offset < size {
        let chunk = try read(reader, at: offset, count: Int(min(UInt64(chunkBytes), size - offset)))
        let window = Window(bytes: tail + chunk, start: offset - UInt64(tail.count), lineStart: openLineStart)
        searched(window.bytes.count)
        for hit in hits(in: window.bytes) where window.start + UInt64(hit) >= decidedThrough {
          guard let line = try lineAround(hit, in: window, reader: reader, size: size, maximumBytes: maximumLineBytes)
          else { return .unreadable }
          let parsed = CodexRolloutRecordParser.parse(line: line.bytes)
          if parsed.record == .subAgentThread {
            found = found.noting(parsed.subAgentLife, at: parsed.at)
            newest = max(newest ?? .distantPast, parsed.at ?? .distantFuture)
          }
          decidedThrough = line.end
        }
        tail = window.bytes.suffix(overlap)
        if let newline = window.bytes.dropLast(tail.count).lastIndex(of: Self.newline) {
          openLineStart = window.start + UInt64(newline - window.bytes.startIndex) + 1
        }
        offset += UInt64(chunk.count)
      }
      return CodexSubAgentHistory(ledger: found, newestAt: newest)
    } catch {
      return .unreadable
    }
  }

  private static let newline = UInt8(ascii: "\n")

  /// `count` bytes at `offset`, or an error: a shorter read means the file changed under the scan.
  private static func read(_ reader: any CodexFileReading, at offset: UInt64, count: Int) throws -> Data {
    let bytes = try reader.read(at: offset, count: count)
    guard bytes.count == count else { throw CocoaError(.fileReadCorruptFile) }
    return bytes
  }
  /// The first forward read past a window, doubled until it meets the line's newline.
  private static let firstLineStep = 4096

  /// File bytes from offset `start`, as one search sees them, and where the line open at `start` began.
  private struct Window {
    let bytes: Data
    let start: UInt64
    let lineStart: UInt64
    var end: UInt64 { start + UInt64(bytes.count) }
  }

  /// The offsets in `window` where a marker starts, in order.
  private static func hits(in window: Data) -> [Int] {
    var found: [Int] = []
    for needle in markerNeedles {
      var start = window.startIndex
      while let range = window.range(of: needle, in: start..<window.endIndex) {
        found.append(range.lowerBound - window.startIndex)
        start = range.upperBound
      }
    }
    return found.sorted()
  }

  /// The line that holds the window's offset `hit`: its bytes, and the file offset just past its newline. The
  /// window gives its ends when it holds them. A line begun before the window is read back from its known
  /// start; one that runs past the window is read on in doubling steps — so each byte is read a bounded number
  /// of times. Nil when the line is longer than `maximumBytes`.
  private static func lineAround(
    _ hit: Int, in window: Window, reader: any CodexFileReading, size: UInt64, maximumBytes: Int
  ) throws -> (bytes: Data, end: UInt64)? {
    let bytes = window.bytes
    let at = bytes.startIndex + hit
    var line: Data
    if let found = bytes[..<at].lastIndex(of: newline) {
      line = bytes[(found + 1)..<at]
    } else {
      let before = window.start - window.lineStart
      guard before + UInt64(hit) <= UInt64(maximumBytes) else { return nil }
      line = try read(reader, at: window.lineStart, count: Int(before)) + bytes[..<at]
    }
    if let found = bytes[at...].firstIndex(of: newline) {
      line += bytes[at..<found]
      return line.count <= maximumBytes ? (line, window.start + UInt64(found - bytes.startIndex) + 1) : nil
    }
    line += bytes[at...]
    var next = window.end
    var step = firstLineStep
    while next < size {
      let room = maximumBytes - line.count
      guard room > 0 else { return nil }
      let more = try read(reader, at: next, count: Int(min(UInt64(min(step, room)), size - next)))
      if let found = more.firstIndex(of: newline) {
        line += more[..<found]
        return (line, next + UInt64(found - more.startIndex) + 1)
      }
      line += more
      next += UInt64(more.count)
      step *= 2
    }
    return line.count <= maximumBytes ? (line, size) : nil
  }

  // MARK: The thread's name

  private struct NameState {
    let rollout: String
    let index: NameIndex?
    var offset: UInt64 = 0
    var name: String?
  }

  /// `<CODEX_HOME>/session_index.jsonl` and the thread id of a rollout at
  /// `<CODEX_HOME>/sessions/YYYY/MM/DD/rollout-<time>-<id>.jsonl`.
  struct NameIndex: Sendable, Equatable {
    let path: String
    let threadID: String
  }

  /// The newest name the session index gives `path`'s thread: what the index gained since the last look
  /// is read (all of it when the rollout changed, or the index got shorter: rewritten). Nil when there is
  /// none, or the index can't be read. On `queue`.
  private func readName(ofRolloutAt path: String) -> String? {
    var state = names.flatMap { $0.rollout == path ? $0 : nil } ?? NameState(rollout: path, index: Self.nameIndex(forRolloutAt: path))
    defer { names = state }
    guard let index = state.index else { return nil }
    guard case .opened(let reader) = open(index.path), let size = try? reader.size() else {
      state.offset = 0
      state.name = nil
      return nil
    }
    if size < state.offset {
      state.offset = 0
      state.name = nil
    }
    guard size > state.offset else { return state.name }
    guard size - state.offset <= Self.maximumIndexReadBytes else {
      state.offset = size
      state.name = nil
      return nil
    }
    guard let data = try? reader.read(at: state.offset, count: Int(size - state.offset)),
      let end = data.lastIndex(of: UInt8(ascii: "\n"))
    else { return state.name }
    let needle = Data(index.threadID.utf8)
    for line in data[data.startIndex...end].split(separator: UInt8(ascii: "\n")) where line.range(of: needle) != nil {
      guard let entry = try? JSONDecoder().decode(IndexEntry.self, from: Data(line)), entry.id == index.threadID else { continue }
      state.name = entry.threadName
    }
    state.offset += UInt64(end - data.startIndex + 1)
    return state.name
  }

  private struct IndexEntry: Decodable {
    let id: String
    let threadName: String

    enum CodingKeys: String, CodingKey {
      case id
      case threadName = "thread_name"
    }
  }

  static func nameIndex(forRolloutAt path: String) -> NameIndex? {
    let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    guard parts.count >= 6 else { return nil }
    let file = parts[parts.count - 1]
    let (day, month, year, sessions) = (parts[parts.count - 2], parts[parts.count - 3], parts[parts.count - 4], parts[parts.count - 5])
    let isDigits = { (text: String, count: Int) in text.count == count && text.allSatisfy { $0.isASCII && $0.isNumber } }
    guard sessions == "sessions", isDigits(year, 4), isDigits(month, 2), isDigits(day, 2), file.hasPrefix("rollout-"),
      file.hasSuffix(".jsonl")
    else { return nil }
    let stem = file.dropLast(".jsonl".count)
    let id = String(stem.suffix(36))
    guard stem.count > "rollout-".count + 36, stem.dropLast(36).hasSuffix("-"), UUID(uuidString: id) != nil else { return nil }
    let home = parts[0..<(parts.count - 5)].joined(separator: "/")
    guard !home.isEmpty else { return nil }
    return NameIndex(path: home + "/session_index.jsonl", threadID: id.lowercased())
  }
}

/// A continuation resumed by whichever answer comes first, once (`readNameNow`'s read or its deadline).
private final class OneAnswer: @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: CheckedContinuation<String?, Never>?

  init(_ continuation: CheckedContinuation<String?, Never>) {
    self.continuation = continuation
  }

  func give(_ name: String?) {
    let waiting = lock.withLock { () -> CheckedContinuation<String?, Never>? in
      defer { continuation = nil }
      return continuation
    }
    waiting?.resume(returning: name)
  }
}
