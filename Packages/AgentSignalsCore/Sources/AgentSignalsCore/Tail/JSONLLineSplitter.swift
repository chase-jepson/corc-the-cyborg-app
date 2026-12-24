import Foundation

/// One piece of a JSONL stream: a complete line (without its newline), or a gap where an oversized
/// line was skipped.
public enum JSONLChunk: Sendable, Equatable {
  case line(Data)
  /// A line longer than the cap was dropped whole; `skippedBytes` counts it (newline excluded).
  case gap(skippedBytes: Int)
}

/// Splits appended bytes into complete lines. A partial last line is held until its newline comes.
/// A line longer than `maxLineBytes` is dropped whole and reported once as a gap, so one huge record
/// (a pasted file in a transcript) cannot grow memory without bound. Empty lines are skipped; a
/// trailing CR is removed.
public struct JSONLLineSplitter: Sendable, Equatable {
  public static let defaultMaxLineBytes = 4 * 1024 * 1024

  public let maxLineBytes: Int
  /// The bytes of the line still waiting for its newline.
  public private(set) var partial: Data
  private var skippedBytes: Int?

  public init(maxLineBytes: Int = defaultMaxLineBytes) {
    self.maxLineBytes = maxLineBytes
    self.partial = Data()
    self.skippedBytes = nil
  }

  public var isSkippingOversizedLine: Bool { skippedBytes != nil }

  /// Bytes held for a line that has no newline yet (or of an oversized line being skipped).
  public var pendingByteCount: Int { partial.count + (skippedBytes ?? 0) }

  public func feeding(_ bytes: Data) -> (splitter: JSONLLineSplitter, chunks: [JSONLChunk]) {
    let result = feedingLocated(bytes)
    return (result.splitter, result.chunks.map(\.chunk))
  }

  /// The byte just after each emitted line or gap's newline, relative to this feed. A
  /// partial line may have begun in an earlier feed; its end still belongs here.
  func feedingLocated(_ bytes: Data) -> (splitter: JSONLLineSplitter, chunks: [(chunk: JSONLChunk, end: Int)]) {
    var next = self
    var chunks: [(chunk: JSONLChunk, end: Int)] = []
    var rest = bytes[...]
    while let newline = rest.firstIndex(of: UInt8(ascii: "\n")) {
      let piece = rest[rest.startIndex..<newline]
      rest = rest[rest.index(after: newline)...]
      if let skipped = next.skippedBytes {
        chunks.append((.gap(skippedBytes: skipped + piece.count), newline - bytes.startIndex + 1))
        next.skippedBytes = nil
        continue
      }
      var line = next.partial + piece
      next.partial = Data()
      if line.last == UInt8(ascii: "\r") { line.removeLast() }
      if line.count > next.maxLineBytes {
        chunks.append((.gap(skippedBytes: line.count), newline - bytes.startIndex + 1))
      } else if !line.isEmpty {
        chunks.append((.line(line), newline - bytes.startIndex + 1))
      }
    }
    next.absorbTail(Data(rest))
    return (next, chunks)
  }

  private mutating func absorbTail(_ tail: Data) {
    guard !tail.isEmpty else { return }
    if let skipped = skippedBytes {
      skippedBytes = skipped + tail.count
    } else if partial.count + tail.count > maxLineBytes {
      skippedBytes = partial.count + tail.count
      partial = Data()
    } else {
      partial.append(tail)
    }
  }
}
