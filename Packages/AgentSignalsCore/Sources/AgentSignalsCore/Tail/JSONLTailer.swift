import Darwin
import Foundation

/// What one poll of a JSONL file found, in file order.
public enum JSONLTailEvent: Sendable, Equatable {
  case line(Data)
  /// A line over the splitter's cap was skipped whole (S1 #1).
  case gap(skippedBytes: Int)
  /// The tailer started over at offset 0. Anything derived from earlier lines may be stale.
  case reset(JSONLTailReset)
  /// A file the tailer had open is gone (or unreadable). Reported once per loss; a reading built on it
  /// is stale. A file that never existed yet is not "missing": the tailer waits for it.
  case fileMissing
}

public enum JSONLTailReset: Sendable, Equatable {
  /// The file got shorter than what was already read.
  case truncated
  /// The path now names a different file (new inode or device).
  case replaced
  /// The same inode and length changed after its bytes were consumed.
  case rewritten
}

/// The result of one poll: the tailer to keep, the events, and whether more bytes wait.
public struct JSONLTailPoll: Sendable, Equatable {
  public let tailer: JSONLTailer
  public let events: [JSONLTailEvent]
  /// More bytes than `maxReadBytes` were waiting; poll again soon.
  public let hasMore: Bool
  /// Aligned with `events`; present for a whole line read from the file named by
  /// this tailer. Its bound is the end of that line, not the end of the poll.
  public let sources: [JSONLSourceBoundary?]

  init(tailer: JSONLTailer, events: [JSONLTailEvent], hasMore: Bool,
    sources: [JSONLSourceBoundary?] = []) {
    self.tailer = tailer
    self.events = events
    self.hasMore = hasMore
    self.sources = sources.isEmpty ? Array(repeating: nil, count: events.count) : sources
  }
}

/// The originating file and last byte of one complete JSONL record. The Codex
/// fold adds only allowlisted diagnostics before a save can be queued.
public struct JSONLSourceBoundary: Sendable, Equatable {
  public let path: String
  public let device: UInt64
  public let inode: UInt64
  public let endOffset: UInt64
  /// Only the bounded, allowlisted limit diagnostics already consumed from this
  /// file. Nil until the Codex fold supplies them; no raw rollout text is retained.
  public let limitLines: [CodexLimitDiagnostic]?

  public init(path: String, device: UInt64, inode: UInt64, endOffset: UInt64, limitLines: [CodexLimitDiagnostic]? = nil) {
    self.path = path
    self.device = device
    self.inode = inode
    self.endOffset = endOffset
    self.limitLines = limitLines
  }

  public func withLimitLines(_ lines: [CodexLimitDiagnostic]) -> Self {
    Self(path: path, device: device, inode: inode, endOffset: endOffset, limitLines: lines)
  }
}

/// Reads new lines only from a JSONL file that a CLI appends to (§3.3: the Claude transcript, the
/// Codex rollout, the `signals.jsonl` spool). It remembers the file's identity (device + inode) and
/// the byte offset, holds a partial last line until its newline, and starts over on truncation or a
/// replaced file. A value type: `poll()` returns the next tailer instead of changing this one.
///
/// `.end` skips what the file already holds when the tailer first finds it — and starts after the
/// last newline, so a line being written is read whole. A file that appears after the first poll
/// (Claude's transcript appears at the first prompt, a Codex rollout at the first turn — up to 611 s
/// after launch in C0) is read from its start. Until then, and while a new file is still empty, the
/// tailer simply waits (`isWaitingForFile`); neither is an error. `.recordsFrom` skips, when the file
/// is first found, every whole line stamped before its time — and again when it starts over, on a
/// replaced or shorter file (review-cx4 LOW-1).
public struct JSONLTailer: Sendable, Equatable {
  public enum Start: Sendable, Equatable {
    case beginning
    case end
    /// After the last whole line whose top-level `timestamp` is before this time, found when the file
    /// is first found or the tailer starts over — a file another process wrote first, such as a resumed
    /// Codex rollout, is read from what this process wrote (C0b3 delta 2). A file with no such line is
    /// read from its start. While a read for it fails, the file counts as not found yet.
    case recordsFrom(Date)
  }

  public static let defaultMaxReadBytes = 1024 * 1024

  public let path: String
  public private(set) var start: Start
  public let maxReadBytes: Int
  public private(set) var offset: UInt64
  public private(set) var isFileLost: Bool
  /// An open or positioning/read attempt failed on the last poll. A quiet offset alone is not EOF.
  public private(set) var lastPollReadFailed = false
  /// Bytes without a newline cannot establish whether a turn ended.
  public var hasPartialLine: Bool { splitter.pendingByteCount > 0 }
  /// Where reading began when the file was found, or found again after a reset; nil while waiting.
  /// 0: the first line read is the file's first.
  public private(set) var readStart: UInt64?
  private var identity: FileIdentity?
  private var revision: FileRevision?
  /// At confirmed exit, fix the file size and revision after verifying the live read prefix.
  /// Each remaining chunk must belong to that same file snapshot.
  private var verifiedExitSize: UInt64?
  /// Fingerprint of exactly the bytes read since `readStart`. Rechecked only
  /// for the optional unresolved-turn diagnostic at a confirmed child exit.
  private var readHash: UInt64 = Self.hashBasis
  private static let hashBasis: UInt64 = 14_695_981_039_346_656_037
  private static let hashPrime: UInt64 = 1_099_511_628_211

  /// No file has been found at the path yet.
  public var isWaitingForFile: Bool { identity == nil }
  private var splitter: JSONLLineSplitter
  private var hasPolled: Bool

  public init(
    path: String, start: Start, maxLineBytes: Int = JSONLLineSplitter.defaultMaxLineBytes,
    maxReadBytes: Int = defaultMaxReadBytes
  ) {
    self.path = path
    self.start = start
    self.maxReadBytes = maxReadBytes
    self.offset = 0
    self.isFileLost = false
    self.readStart = nil
    self.identity = nil
    self.revision = nil
    self.splitter = JSONLLineSplitter(maxLineBytes: maxLineBytes)
    self.hasPolled = false
  }

  /// After a child exits, read only the file this tailer already opened, with its consumed prefix
  /// intact. A new file at the same path (or rewritten consumed bytes) cannot supply its final turn.
  public func poll(preservingOriginalFile: Bool = false) -> JSONLTailPoll {
    var next = self
    next.hasPolled = true
    next.lastPollReadFailed = false
    guard let handle = FileHandle(forReadingAtPath: path), let stat = FileIdentity.stat(handle) else {
      next.lastPollReadFailed = true
      guard identity != nil else { return JSONLTailPoll(tailer: next, events: [], hasMore: false) }
      let events: [JSONLTailEvent] = isFileLost ? [] : [.fileMissing]
      next.isFileLost = true
      return JSONLTailPoll(tailer: next, events: events, hasMore: false)
    }
    defer { try? handle.close() }
    if preservingOriginalFile {
      let reason: JSONLTailReset = identity != stat.identity ? .replaced :
        (stat.size < offset ? .truncated : .rewritten)
      let intact: Bool
      if let verifiedExitSize {
        intact = identity == stat.identity && revision == stat.revision && verifiedExitSize == stat.size
      } else {
        intact = hasIntactReadPrefix(on: handle, stat: stat, requireEOF: false)
      }
      guard intact
      else {
        next.lastPollReadFailed = true
        next.isFileLost = true
        return JSONLTailPoll(tailer: next, events: isFileLost ? [] : [.reset(reason)], hasMore: false)
      }
      next.verifiedExitSize = stat.size
      next.revision = stat.revision
    } else {
      next.verifiedExitSize = nil
    }
    next.isFileLost = false

    var events: [JSONLTailEvent] = []
    if identity == nil {
      guard let start = startOffset(handle, size: stat.size) else {
        next.lastPollReadFailed = true
        return JSONLTailPoll(tailer: next, events: [], hasMore: false)
      }
      next.begin(identity: stat.identity, revision: stat.revision, at: start)
    } else if identity != stat.identity || stat.size < offset ||
      (!preservingOriginalFile && stat.size == offset && offset > 0 && revision != stat.revision) {
      let reason: JSONLTailReset = identity != stat.identity ? .replaced :
        (stat.size < offset ? .truncated : .rewritten)
      events.append(.reset(reason))
      // Starts over by the same rule as when it first found the file, so a `.recordsFrom` tailer never
      // reads the earlier lines of what is now there (review-cx4 LOW-1).
      next.splitter = JSONLLineSplitter(maxLineBytes: splitter.maxLineBytes)
      guard let start = startOffset(handle, size: stat.size) else {
        next.lastPollReadFailed = true
        next.identity = nil
        next.revision = nil
        next.readStart = nil
        next.offset = 0
        return JSONLTailPoll(tailer: next, events: events, hasMore: false)
      }
      next.begin(identity: stat.identity, revision: stat.revision, at: start)
    }

    let available = stat.size > next.offset ? stat.size - next.offset : 0
    let length = Int(min(available, UInt64(maxReadBytes)))
    guard length > 0 else { return JSONLTailPoll(tailer: next, events: events, hasMore: false) }
    guard let bytes = Self.read(handle, at: next.offset, length: length) else {
      next.lastPollReadFailed = true
      return JSONLTailPoll(tailer: next, events: events, hasMore: false)
    }
    if preservingOriginalFile {
      guard let after = FileIdentity.stat(handle), after.identity == stat.identity,
        after.size == stat.size, after.revision == stat.revision
      else {
        next.lastPollReadFailed = true
        return JSONLTailPoll(tailer: next, events: [], hasMore: false)
      }
    }
    let readFrom = next.offset
    next.offset += UInt64(bytes.count)
    next.readHash = Self.hash(bytes, after: next.readHash)
    next.revision = stat.revision
    let (splitter, chunks) = next.splitter.feedingLocated(bytes)
    next.splitter = splitter
    var sources = Array<JSONLSourceBoundary?>(repeating: nil, count: events.count)
    events += chunks.map { located in
      switch located.chunk {
      case .line(let line): .line(line)
      case .gap(let skipped): .gap(skippedBytes: skipped)
      }
    }
    sources += chunks.map { located in
      guard case .line = located.chunk else { return nil }
      return JSONLSourceBoundary(path: path, device: stat.identity.device,
        inode: stat.identity.inode, endOffset: readFrom + UInt64(located.end))
    }
    return JSONLTailPoll(tailer: next, events: events, hasMore: next.offset < stat.size, sources: sources)
  }

  /// The spool roll (§3.7: the app rolls `signals.jsonl` once at ~8 MB under `agent.lock`; the hook
  /// never rolls and never locks). The app renames the file this tailer follows, waits past the hook's
  /// 200 ms deadline — a hook that opened the old file before the rename has written by then — and
  /// calls this with the old file's new path. It reads the old file's remaining lines, by identity so
  /// they are the file this tailer was reading, and returns a tailer that follows the path's new file
  /// from its start. A torn last line in the old file can no longer finish: it becomes a gap. If the
  /// rolled file is not the one this tailer read, nothing is read from it and the poll says
  /// `.reset(.replaced)` (lines may have been lost).
  public func finishingRoll(rolledTo rolledPath: String) -> JSONLTailPoll {
    var next = self
    next.hasPolled = true
    next.isFileLost = false
    var events: [JSONLTailEvent] = []
    if let identity, let handle = FileHandle(forReadingAtPath: rolledPath), let stat = FileIdentity.stat(handle),
      stat.identity == identity
    {
      defer { try? handle.close() }
      var splitter = self.splitter
      var position = offset
      while position < stat.size,
        let bytes = Self.read(handle, at: position, length: Int(min(stat.size - position, UInt64(maxReadBytes)))),
        !bytes.isEmpty
      {
        position += UInt64(bytes.count)
        let step = splitter.feeding(bytes)
        splitter = step.splitter
        events += step.chunks.map { chunk in
          switch chunk {
          case .line(let line): .line(line)
          case .gap(let skipped): .gap(skippedBytes: skipped)
          }
        }
      }
      if splitter.pendingByteCount > 0 { events.append(.gap(skippedBytes: splitter.pendingByteCount)) }
    } else {
      events.append(.reset(.replaced))
    }
    next.identity = nil
    next.revision = nil
    next.verifiedExitSize = nil
    next.readStart = nil
    next.offset = 0
    next.readHash = Self.hashBasis
    next.splitter = JSONLLineSplitter(maxLineBytes: splitter.maxLineBytes)
    return JSONLTailPoll(tailer: next, events: events, hasMore: false)
  }

  /// This tailer, reading on from where it stopped — what the file got since it last polled is new —
  /// with `start` the rule if the path no longer names that file, or names it shorter (a Codex pane back
  /// on a rollout it followed before, review-cx4 S1).
  public func resuming(start: Start) -> JSONLTailer {
    var next = self
    next.start = start
    return next
  }

  /// Where reading begins when the file is first found, or found again after a reset; nil while it
  /// can't be told (`.recordsFrom`, a read failed).
  private func startOffset(_ handle: FileHandle, size: UInt64) -> UInt64? {
    switch start {
    case .beginning: 0
    case .end: hasPolled ? 0 : JSONLReverseScanner.offsetAfterLastNewline(handle, size: size)
    case .recordsFrom(let time):
      JSONLReverseScanner.offsetAfterLastLine(handle, size: size, stampedBefore: time, stamp: Self.timestamp(of:))
    }
  }

  /// A line's top-level `timestamp`. Codex writes it first (`{"timestamp":"…",…`, read without decoding
  /// the line); any other line is decoded.
  static func timestamp(of line: Data) -> Date? {
    let prefix = Data(#"{"timestamp":""#.utf8)
    if line.starts(with: prefix) {
      let rest = line.dropFirst(prefix.count)
      guard let quote = rest.firstIndex(of: UInt8(ascii: "\"")) else { return nil }
      return SignalTime.isoDate(String(decoding: rest[rest.startIndex..<quote], as: UTF8.self))
    }
    let fields = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
    return SignalTime.isoDate(fields?["timestamp"] as? String)
  }

  private mutating func begin(identity: FileIdentity, revision: FileRevision, at start: UInt64) {
    self.identity = identity
    self.revision = revision
    readStart = start
    offset = start
    readHash = Self.hashBasis
  }

  /// A same-inode rewrite plus append can conceal a turn end in bytes read
  /// earlier. At a confirmed exit, re-read only the bounded consumed range;
  /// ordinary appends leave the fingerprint unchanged.
  func hasIntactReadPrefix(maxBytes: UInt64 = 16 * 1024 * 1024) -> Bool {
    guard let handle = FileHandle(forReadingAtPath: path), let before = FileIdentity.stat(handle) else { return false }
    defer { try? handle.close() }
    if let verifiedExitSize {
      return before.identity == identity && before.revision == revision && before.size == verifiedExitSize && offset == before.size
    }
    return hasIntactReadPrefix(on: handle, stat: before, requireEOF: true, maxBytes: maxBytes)
  }

  private func hasIntactReadPrefix(
    on handle: FileHandle, stat: (identity: FileIdentity, size: UInt64, revision: FileRevision),
    requireEOF: Bool, maxBytes: UInt64 = 16 * 1024 * 1024
  ) -> Bool {
    guard let identity, let readStart, offset >= readStart,
      offset - readStart <= maxBytes, stat.identity == identity, stat.size >= offset,
      !requireEOF || stat.size == offset else { return false }
    var position = readStart
    var hash = Self.hashBasis
    while position < offset {
      let length = Int(min(offset - position, UInt64(Self.defaultMaxReadBytes)))
      guard let bytes = Self.read(handle, at: position, length: length), bytes.count == length else { return false }
      hash = Self.hash(bytes, after: hash)
      position += UInt64(bytes.count)
    }
    guard let after = FileIdentity.stat(handle), after.identity == stat.identity,
      after.size == stat.size, after.revision == stat.revision else { return false }
    return hash == readHash
  }

  private static func hash(_ bytes: Data, after prior: UInt64) -> UInt64 {
    var value = prior
    for byte in bytes { value = (value ^ UInt64(byte)) &* hashPrime }
    return value
  }

  private static func read(_ handle: FileHandle, at offset: UInt64, length: Int) -> Data? {
    do {
      try handle.seek(toOffset: offset)
      return try handle.read(upToCount: length)
    } catch {
      return nil
    }
  }
}

/// The identity of an open file: a replaced file keeps its path but not its inode.
struct FileIdentity: Sendable, Equatable {
  let device: UInt64
  let inode: UInt64

  /// The identity and size of what `handle` actually opened (fstat, so a rename between the open
  /// and the check cannot mix two files).
  static func stat(_ handle: FileHandle) -> (identity: FileIdentity, size: UInt64, revision: FileRevision)? {
    var info = Darwin.stat()
    guard fstat(handle.fileDescriptor, &info) == 0 else { return nil }
    let identity = FileIdentity(device: UInt64(bitPattern: Int64(info.st_dev)), inode: UInt64(info.st_ino))
    let revision = FileRevision(modifiedSeconds: Int64(info.st_mtimespec.tv_sec),
      modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec),
      changedSeconds: Int64(info.st_ctimespec.tv_sec),
      changedNanoseconds: Int64(info.st_ctimespec.tv_nsec))
    return (identity, UInt64(max(0, info.st_size)), revision)
  }
}

struct FileRevision: Sendable, Equatable {
  let modifiedSeconds: Int64
  let modifiedNanoseconds: Int64
  let changedSeconds: Int64
  let changedNanoseconds: Int64
}
