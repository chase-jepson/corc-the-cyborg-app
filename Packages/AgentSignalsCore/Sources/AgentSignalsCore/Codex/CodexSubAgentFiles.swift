import Foundation

/// A sub-agent the records name, and where in time to look for its file.
public struct CodexSubAgentRef: Sendable, Equatable {
  public let id: String
  public let firstAt: Date?
}

/// What a sub-agent's own rollout says of its turns, from the records read so far (M3). A later `task_started` reopens it. An end closes only
/// the turn it names. One with no turn id closes whatever is open, as Codex's own reader takes it (`daemon_continuation.rs`).
public struct CodexSubAgentTurns: Sendable, Equatable {
  struct OpenTurn: Sendable, Equatable {
    let id: String?
    let at: Date?
  }

  private(set) var openTurn: OpenTurn?
  private(set) var lastEndAt: Date?
  private(set) var hasTurn = false
  /// A line Corc could not read since the last turn record: it may have been one.
  private(set) var hasDoubt = false
  /// Its own `session_meta` says what makes Codex refuse it direct input: V2, and spawned by a thread (0.164 `can_accept_direct_input`).
  private(set) var isV2SubAgent = false

  func noting(_ line: CodexRolloutLine) -> CodexSubAgentTurns {
    var next = self
    switch line.record {
    case .turnStarted(let id, _, _):
      next.openTurn = OpenTurn(id: id, at: line.at)
      next.hasTurn = true
      next.hasDoubt = false
    case .turnCompleted(let completion): next.end(completion.turnID, at: line.at)
    case .turnAborted(let id): next.end(id, at: line.at)
    case .malformed: next.hasDoubt = true
    default: break
    }
    return next
  }

  /// The same, having read this thread's own `session_meta`. A fork's copy of its parent's says nothing: it names the parent.
  func notingOwnMeta(isV2SubAgent: Bool) -> CodexSubAgentTurns {
    var next = self
    next.isV2SubAgent = isV2SubAgent
    return next
  }

  func doubting() -> CodexSubAgentTurns {
    var next = self
    next.hasDoubt = true
    return next
  }

  private mutating func end(_ id: String?, at: Date?) {
    hasTurn = true
    if let open = openTurn, let id, open.id != id { return }
    openTurn = nil
    lastEndAt = at
    hasDoubt = false
  }
}

/// How far Corc has read a sub-agent's own rollout. Only `.read` can say it isn't running. `.failed` and `.reading` carry the turns read so far, so an open one still says it runs.
public enum CodexSubAgentFileRead: Sendable, Equatable {
  case unread
  case missing
  case failed(CodexSubAgentTurns)
  /// Bytes remain, or a line is still being written.
  case reading(CodexSubAgentTurns)
  case read(CodexSubAgentTurns)

  /// What was read so far; nil with nothing to go on.
  var turnsSoFar: CodexSubAgentTurns? {
    switch self {
    case .unread, .missing: nil
    case .failed(let turns), .reading(let turns), .read(let turns): turns
    }
  }
}

/// One look at the sub-agents' files.
public struct CodexSubAgentFilesReport: Sendable, Equatable {
  public let reads: [String: CodexSubAgentFileRead]
  /// What those files say of their own sub-agents.
  public let nested: CodexSubAgentLedger
  /// Since the last look a known file gained or lost bytes, or another took its place: a sub-agent did something, whatever the bytes were (`CodexSubAgentDoubt`).
  public var hasChanged = false
}

/// The sub-agents' own rollouts, read forward in bounded steps. Touched on `CodexThreadFiles`' queue only. A value.
struct CodexSubAgentFilesTail {
  /// The most bytes read per look, over all files: a huge file reads as `reading` for a while, and no look stalls.
  static let readBytesPerLook = 4 * 1024 * 1024
  /// The most files followed. One past this stays `unread`, and holds.
  static let maximumFiles = 256
  /// A longer line can't be decoded: it counts as a doubt until the next turn record.
  static let maximumLineBytes = 16 * 1024 * 1024
  /// A file is looked for again after this many looks (2 s at the 0.25 s poll), found or not: a thread reverted goes on in a second file. A folder may hold thousands.
  static let looksBetweenSearches = 8
  /// The most searches per look. One past this waits for the next look; a file not found meanwhile holds.
  static let searchesPerLook = 4
  /// Bytes a line must hold to matter here. A hit in a tool's output decodes to nothing and costs one decode.
  static let needles = [
    "\"task_started\"", "\"task_complete\"", "\"turn_aborted\"", "\"SubAgentActivity\"", "\"CollabAgentToolCall\"", "\"sub_agent_activity\"", "\"session_meta\"", "\"spawn_agent\"",
  ]
    .map { Data($0.utf8) }

  private struct File {
    var path: String?
    var looksUntilSearch = 0
    var offset: UInt64 = 0
    var carry = Data()
    var isSkippingLongLine = false
    var turns = CodexSubAgentTurns()
    var nested = CodexSubAgentLedger()
    var hadFailure = false
  }

  private var files: [String: File] = [:]

  /// One look. `rollout`: the rollout the pane follows, which says where Codex keeps its sessions.
  mutating func look(
    at refs: [CodexSubAgentRef], rollout: String, open: CodexThreadFiles.Opener, list: (String) -> [String]?, maximumFiles: Int = maximumFiles,
    readBytes: Int = readBytesPerLook, maximumLineBytes: Int = maximumLineBytes, now: Date = Date()
  ) -> CodexSubAgentFilesReport {
    var reads: [String: CodexSubAgentFileRead] = [:]
    var budget = readBytes
    var searches = Self.searchesPerLook
    var listed: [String: [String]?] = [:]
    let onceEach: (String) -> [String]? = { folder in
      if let names = listed[folder] { return names }
      let names = list(folder)
      listed[folder] = .some(names)
      return names
    }
    var nested = CodexSubAgentLedger()
    var hasChanged = false
    for ref in refs.prefix(maximumFiles) {
      var file = files[ref.id] ?? File()
      let before = (path: file.path, offset: file.offset)
      if file.looksUntilSearch > 0 {
        file.looksUntilSearch -= 1
      } else if searches > 0 {
        searches -= 1
        file.looksUntilSearch = Self.looksBetweenSearches
        if let found = Self.path(of: ref, rollout: rollout, list: onceEach, now: now), found != file.path, found > file.path ?? "" {
          file = File(path: found, looksUntilSearch: Self.looksBetweenSearches)
        }
      }
      reads[ref.id] = Self.look(at: &file, thread: ref.id, open: open, budget: &budget, maximumLineBytes: maximumLineBytes)
      nested = nested.merged(with: file.nested)
      files[ref.id] = file
      if file.path != before.path || file.offset != before.offset { hasChanged = true }
    }
    return CodexSubAgentFilesReport(reads: reads, nested: nested, hasChanged: hasChanged)
  }

  private static func look(
    at file: inout File, thread: String, open: CodexThreadFiles.Opener, budget: inout Int, maximumLineBytes: Int
  ) -> CodexSubAgentFileRead {
    guard let path = file.path else { return .missing }
    switch open(path) {
    case .missing:
      // Moved or deleted: nothing it said can stand.
      file = File()
      return .missing
    case .failed: return .failed(file.turns)
    case .opened(let reader):
      do {
        let size = try reader.size()
        if size < file.offset {
          // Rewritten: read it again from its start.
          file = File(path: path)
        }
        if size > file.offset, budget > 0 {
          let count = Int(min(UInt64(budget), size - file.offset))
          let bytes = try reader.read(at: file.offset, count: count)
          guard bytes.count == count else { return .failed(file.turns) }
          budget -= count
          file.offset += UInt64(count)
          consume(bytes, of: thread, into: &file, maximumLineBytes: maximumLineBytes)
        }
        return file.offset == size && file.carry.isEmpty && !file.isSkippingLongLine ? .read(file.turns) : .reading(file.turns)
      } catch {
        return .failed(file.turns)
      }
    }
  }

  private static func consume(_ bytes: Data, of thread: String, into file: inout File, maximumLineBytes: Int) {
    let newline = UInt8(ascii: "\n")
    var rest = bytes[...]
    if file.isSkippingLongLine {
      guard let end = rest.firstIndex(of: newline) else { return }
      rest = rest[(end + 1)...]
      file.isSkippingLongLine = false
      file.turns = file.turns.doubting()
    }
    guard let last = rest.lastIndex(of: newline) else {
      append(rest, to: &file, maximumLineBytes: maximumLineBytes)
      return
    }
    let whole = file.carry + rest[...last]
    file.carry = Data()
    append(rest[(last + 1)...], to: &file, maximumLineBytes: maximumLineBytes)
    decode(Data(whole), of: thread, into: &file, maximumLineBytes: maximumLineBytes)
  }

  private static func append(_ bytes: Data.SubSequence, to file: inout File, maximumLineBytes: Int) {
    file.carry += bytes
    if file.carry.count > maximumLineBytes {
      file.carry = Data()
      file.isSkippingLongLine = true
    }
  }

  /// Each marked line of `whole` (whole lines), in order, once.
  private static func decode(_ whole: Data, of thread: String, into file: inout File, maximumLineBytes: Int) {
    let newline = UInt8(ascii: "\n")
    var hits: [Int] = []
    for needle in needles {
      var start = whole.startIndex
      while let range = whole.range(of: needle, in: start..<whole.endIndex) {
        hits.append(range.lowerBound)
        start = range.upperBound
      }
    }
    var decidedThrough = whole.startIndex
    for hit in hits.sorted() where hit >= decidedThrough {
      let lineStart = whole[decidedThrough..<hit].lastIndex(of: newline).map { $0 + 1 } ?? decidedThrough
      let lineEnd = whole[hit...].firstIndex(of: newline) ?? whole.endIndex
      decidedThrough = min(lineEnd + 1, whole.endIndex)
      guard lineEnd - lineStart <= maximumLineBytes else {
        file.turns = file.turns.doubting()
        continue
      }
      let line = Data(whole[lineStart..<lineEnd])
      let parsed = CodexRolloutRecordParser.parse(line: line)
      file.turns = file.turns.noting(parsed)
      if case .sessionMeta(_, let id?, _, _) = parsed.record, id.lowercased() == thread.lowercased() {
        file.turns = file.turns.notingOwnMeta(isV2SubAgent: CodexRolloutRecordParser.saysV2SubAgent(metaLine: line))
      }
      if parsed.record == .subAgentThread { file.nested = file.nested.notingNested(parsed.subAgentLife, at: parsed.at) }
    }
    // A long line with no marker in it, read whole across looks, says nothing: it can't have been a turn record.
  }

  /// Where Codex keeps `ref`'s rollout now: `<CODEX_HOME>/sessions/YYYY/MM/DD/rollout-<time>-<id>.jsonl`, in the local day it was made
  /// (`RolloutRecorder`), or `rollout-<time>-<id>_<rollout id>.jsonl` for a thread reverted, which goes on in a new file (`rollout/src/recorder.rs`). That day is the first record
  /// naming it or the day either side (a record comes after the file, and a thread resumed later keeps its first file), the followed rollout's own day, or today (a second file).
  /// The newest match: names sort by their time.
  static func path(of ref: CodexSubAgentRef, rollout: String, list: (String) -> [String]?, now: Date = Date()) -> String? {
    guard let home = CodexThreadFiles.nameIndex(forRolloutAt: rollout).map({ String($0.path.dropLast(sessionIndexSuffix.count)) }) else { return nil }
    let id = ref.id.lowercased()
    let followedDay = (rollout as NSString).deletingLastPathComponent
    let days = ((ref.firstAt.map { Self.days(around: $0) } ?? []) + [Self.days(around: now)[0]]).map { "\(home)/sessions/\($0)" }
    var newest: String?
    for day in Set(days + [followedDay]) {
      for name in list(day) ?? [] where name.hasPrefix("rollout-") && name.hasSuffix(".jsonl") {
        let lowered = name.lowercased()
        guard lowered.hasSuffix("-\(id).jsonl") || lowered.contains("-\(id)_") else { continue }
        let path = "\(day)/\(name)"
        if path > newest ?? "" { newest = path }
      }
    }
    return newest
  }

  private static let sessionIndexSuffix = "/session_index.jsonl"

  /// `YYYY/MM/DD`, local, of `date` and the days either side, `date`'s first.
  static func days(around date: Date) -> [String] {
    let calendar = Calendar(identifier: .gregorian)
    return [0, -1, 1].compactMap { offset in
      guard let day = calendar.date(byAdding: .day, value: offset, to: date) else { return nil }
      let parts = calendar.dateComponents([.year, .month, .day], from: day)
      guard let year = parts.year, let month = parts.month, let dayOfMonth = parts.day else { return nil }
      return String(format: "%04d/%02d/%02d", year, month, dayOfMonth)
    }
  }
}
