import Foundation

/// A capped log of a child's stdout lines (an audit's `agent.log`, plan §3.4). It keeps the first
/// lines up to `limit` bytes, then only the latest line: a CLI's final event — Claude's `result`,
/// which carries the whole report — is always kept, whatever came before it.
public struct CappedLineLog: Sendable, Equatable {
  public let limit: Int
  /// The lines that fit, each with its newline.
  public private(set) var head = Data()
  /// The latest line after the cap was reached.
  public private(set) var lastLine: Data?
  /// Lines between the head and `lastLine` that were not kept.
  public private(set) var droppedLines = 0
  public private(set) var droppedBytes = 0

  public init(limit: Int) {
    self.limit = limit
  }

  public var isCapped: Bool { lastLine != nil }

  public mutating func append(_ line: Data) {
    if !isCapped, head.count + line.count + 1 <= limit {
      head.append(line)
      head.append(0x0A)
      return
    }
    if let previous = lastLine {
      droppedLines += 1
      droppedBytes += previous.count + 1
    }
    lastLine = line
  }

  /// The head, then — when the cap was reached — one note line and the latest line.
  public var contents: Data {
    guard let lastLine else { return head }
    let note = "[Corc: log capped at \(limit) bytes; \(droppedLines) lines (\(droppedBytes) bytes) not kept]\n"
    return head + Data(note.utf8) + lastLine + Data([0x0A])
  }
}
