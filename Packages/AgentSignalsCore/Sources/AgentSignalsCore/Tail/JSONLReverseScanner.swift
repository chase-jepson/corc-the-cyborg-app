import Foundation

/// Finds the last matching line of a JSONL file by reading backward from its end in chunks (S1 #1,
/// gate advisory 2). On resume, the last usage sample of a long transcript sits near its end; C0
/// scanned 1.3 GB of local transcripts, so reading from the start is not an option. A partial last
/// line (no newline yet) is never offered: it may still be being written.
public enum JSONLReverseScanner {
  public static let defaultChunkBytes = 64 * 1024
  public static let defaultMaxScanBytes = 64 * 1024 * 1024

  public enum Outcome<Value: Sendable>: Sendable {
    case found(Value)
    /// The whole file was read; no line matched.
    case notFound
    /// `maxScanBytes` were read from the end without a match. The answer is unknown, not "none".
    case scanLimitReached
    case unreadable
  }

  public static func lastMatch<Value: Sendable>(
    inFileAt path: String, chunkBytes: Int = defaultChunkBytes, maxScanBytes: Int = defaultMaxScanBytes,
    _ match: (Data) -> Value?
  ) -> Outcome<Value> {
    guard let handle = FileHandle(forReadingAtPath: path), let stat = FileIdentity.stat(handle) else {
      return .unreadable
    }
    defer { try? handle.close() }

    var position = stat.size
    var carry = Data()  // the start of a line whose beginning lies in an earlier chunk
    var passedLastNewline = false
    var scanned = 0
    while position > 0 {
      guard scanned < maxScanBytes else { return .scanLimitReached }
      let length = Int(min(UInt64(chunkBytes), position))
      position -= UInt64(length)
      guard let chunk = read(handle, at: position, length: length), chunk.count == length else { return .unreadable }
      scanned += length
      let buffer = chunk + carry
      var end = buffer.endIndex
      while let newline = buffer[buffer.startIndex..<end].lastIndex(of: UInt8(ascii: "\n")) {
        let segment = buffer[buffer.index(after: newline)..<end]
        if passedLastNewline {
          if let value = matchLine(segment, match) { return .found(value) }
        } else {
          passedLastNewline = true  // the bytes after the last newline are a partial line
        }
        end = newline
      }
      carry = Data(buffer[buffer.startIndex..<end])
    }
    if passedLastNewline, let value = matchLine(carry, match) { return .found(value) }
    return .notFound
  }

  /// Where a tailer that starts at the end begins: right after the last newline, so a line that is
  /// still being written is read whole later. No newline at all → 0.
  static func offsetAfterLastNewline(_ handle: FileHandle, size: UInt64, chunkBytes: Int = defaultChunkBytes) -> UInt64 {
    lastNewlineEnd(handle, size: size, chunkBytes: chunkBytes) ?? 0
  }

  /// Right after the last newline; 0 with none; nil when a read fails.
  private static func lastNewlineEnd(_ handle: FileHandle, size: UInt64, chunkBytes: Int) -> UInt64? {
    var position = size
    while position > 0 {
      let length = Int(min(UInt64(chunkBytes), position))
      position -= UInt64(length)
      guard let chunk = read(handle, at: position, length: length) else { return nil }
      if let newline = chunk.lastIndex(of: UInt8(ascii: "\n")) {
        return position + UInt64(chunk.distance(from: chunk.startIndex, to: newline)) + 1
      }
    }
    return 0
  }

  /// Where a tailer starts that skips every line stamped before `time` (`JSONLTailer.Start.recordsFrom`):
  /// right after the last whole line whose `stamp` is earlier, found reading back from the end; 0 when
  /// there is none. A line with no readable stamp never decides. A file with no earlier line in the last
  /// `maxScanBytes` starts after its last newline, as `.end` does: nothing earlier is ever read. nil when a
  /// read fails or comes up short (the file changed under it), or the last line runs beyond the scan
  /// bound: no start is a guess — not its end, which can be inside a line (review-cx4 LOW-2), nor
  /// its start — and the tailer looks again at its next poll.
  static func offsetAfterLastLine(
    _ handle: FileHandle, size: UInt64, stampedBefore time: Date, stamp: (Data) -> Date?,
    chunkBytes: Int = defaultChunkBytes, maxScanBytes: Int = defaultMaxScanBytes
  ) -> UInt64? {
    var position = size
    var carry = Data()  // the start of a line whose beginning lies in an earlier chunk
    var passedLastNewline = false
    var lastWholeLineEnd: UInt64?
    var scanned = 0
    while position > 0 {
      // The previous fallback searched arbitrarily far for a newline after this scan limit.
      // If none was seen in the bounded tail, the boundary is unknown.
      guard scanned < maxScanBytes else { return lastWholeLineEnd }
      let length = Int(min(UInt64(chunkBytes), position))
      position -= UInt64(length)
      guard let chunk = read(handle, at: position, length: length), chunk.count == length else { return nil }
      scanned += length
      let buffer = chunk + carry
      var end = buffer.endIndex
      while let newline = buffer[buffer.startIndex..<end].lastIndex(of: UInt8(ascii: "\n")) {
        if lastWholeLineEnd == nil {
          lastWholeLineEnd = position + UInt64(buffer.distance(from: buffer.startIndex, to: newline)) + 1
        }
        if passedLastNewline, isStamped(buffer[buffer.index(after: newline)..<end], before: time, stamp) {
          return position + UInt64(buffer.distance(from: buffer.startIndex, to: end)) + 1
        }
        passedLastNewline = true  // the bytes after the last newline are a partial line
        end = newline
      }
      carry = Data(buffer[buffer.startIndex..<end])
    }
    if passedLastNewline, isStamped(carry, before: time, stamp) { return UInt64(carry.count) + 1 }
    return 0
  }

  private static func isStamped(_ segment: Data, before time: Date, _ stamp: (Data) -> Date?) -> Bool {
    matchLine(segment, stamp).map { $0 < time } ?? false
  }

  private static func matchLine<Value>(_ segment: Data, _ match: (Data) -> Value?) -> Value? {
    var line = Data(segment)
    if line.last == UInt8(ascii: "\r") { line.removeLast() }
    return line.isEmpty ? nil : match(line)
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
