import Foundation
import Markdown

/// Task 7b — the node map: stable node identifiers to UTF-8 byte spans over the exact source
/// revision, plus the task-list checkbox marker span for task items. It is built by parsing the
/// source with `swift-markdown` and converting each node's (line, column) position — where column is
/// the UTF-8 byte count from the start of the line — into an absolute UTF-8 byte offset.
///
/// Positions align with the source bytes for LF documents (the editing surface). Byte-losslessness
/// for CRLF / lone-CR documents is proven in 7a; external CRLF writes are handled in 7c.
public struct DocumentNode: Sendable, Equatable {
  public let nodeID: String
  public let kind: String
  /// UTF-8 byte offsets into the source revision (half-open).
  public let range: Range<Int>
  /// For a task-list item: the UTF-8 byte span of the `[ ]` / `[x]` marker. `nil` otherwise.
  public let checkboxRange: Range<Int>?
  public let isChecked: Bool?
}

public struct DocumentNodeMap: Sendable {
  public let source: [UInt8]
  public let flavor: DocumentFlavor
  public let nodes: [DocumentNode]
  private let lineStartByteOffsets: [Int]

  public init(snapshot: DocumentSnapshot) {
    self.init(source: snapshot.source, flavor: snapshot.flavor)
  }

  public init(source: [UInt8], flavor: DocumentFlavor) {
    self.source = source
    self.flavor = flavor
    self.lineStartByteOffsets = Self.lineStarts(source)
    let text = String(decoding: source, as: UTF8.self)
    let document = Document(parsing: text, options: parseOptions(for: flavor))
    self.nodes = Self.walk(document, source: source, lineStarts: lineStartByteOffsets)
  }

  public func node(_ id: String) -> DocumentNode? {
    nodes.first { $0.nodeID == id }
  }

  public func nodes(ofKind kind: String) -> [DocumentNode] {
    nodes.filter { $0.kind == kind }
  }

  // MARK: byte-offset conversion

  /// Byte offset of the start of each 1-based line (LF-delimited, matching cmark's line counting).
  private static func lineStarts(_ source: [UInt8]) -> [Int] {
    var starts = [0]
    for (i, b) in source.enumerated() where b == 0x0A {
      starts.append(i + 1)
    }
    return starts
  }

  private static func byteOffset(
    line: Int, column: Int, lineStarts: [Int], count: Int
  ) -> Int {
    guard line >= 1, line <= lineStarts.count else { return min(max(0, count), count) }
    let base = lineStarts[line - 1] + (column - 1)
    return min(max(0, base), count)
  }

  // MARK: node walking

  private static func walk(_ document: Document, source: [UInt8], lineStarts: [Int])
    -> [DocumentNode]
  {
    var out: [DocumentNode] = []
    for (blockIndex, child) in document.children.enumerated() {
      let nodeID = "b\(blockIndex)"
      guard let sourceRange = child.range else { continue }
      let range = byteRange(sourceRange, lineStarts: lineStarts, count: source.count)
      out.append(
        DocumentNode(
          nodeID: nodeID, kind: String(describing: type(of: child)), range: range,
          checkboxRange: nil, isChecked: nil))

      if let list = child as? UnorderedList {
        out.append(
          contentsOf: listItems(list.listItems, parentID: nodeID, source: source, lineStarts: lineStarts))
      } else if let list = child as? OrderedList {
        out.append(
          contentsOf: listItems(list.listItems, parentID: nodeID, source: source, lineStarts: lineStarts))
      }
    }
    return out
  }

  private static func listItems(
    _ items: some Sequence<ListItem>, parentID: String, source: [UInt8], lineStarts: [Int]
  ) -> [DocumentNode] {
    var out: [DocumentNode] = []
    for (itemIndex, item) in items.enumerated() {
      guard let sourceRange = item.range else { continue }
      let range = byteRange(sourceRange, lineStarts: lineStarts, count: source.count)
      var checkboxRange: Range<Int>? = nil
      var isChecked: Bool? = nil
      if let checkbox = item.checkbox {
        isChecked = (checkbox == .checked)
        checkboxRange = checkboxMarkerRange(in: source, within: range)
      }
      out.append(
        DocumentNode(
          nodeID: "\(parentID).i\(itemIndex)", kind: "ListItem", range: range,
          checkboxRange: checkboxRange, isChecked: isChecked))
    }
    return out
  }

  /// Locate the `[ ]` / `[x]` / `[X]` marker inside a task-list item's byte range.
  private static func checkboxMarkerRange(in source: [UInt8], within range: Range<Int>)
    -> Range<Int>?
  {
    let open = UInt8(ascii: "[")
    let close = UInt8(ascii: "]")
    let space = UInt8(ascii: " ")
    let lowerX = UInt8(ascii: "x")
    let upperX = UInt8(ascii: "X")
    var i = range.lowerBound
    let end = min(range.upperBound, source.count)
    while i + 2 < end {
      if source[i] == open, source[i + 2] == close,
        source[i + 1] == space || source[i + 1] == lowerX || source[i + 1] == upperX
      {
        return i..<(i + 3)
      }
      // stop at the first line break — the marker is on the item's first line
      if source[i] == 0x0A { break }
      i += 1
    }
    return nil
  }

  private static func byteRange(_ range: SourceRangeMarkdown, lineStarts: [Int], count: Int)
    -> Range<Int>
  {
    let lo = byteOffset(
      line: range.lowerBound.line, column: range.lowerBound.column, lineStarts: lineStarts,
      count: count)
    let hi = byteOffset(
      line: range.upperBound.line, column: range.upperBound.column, lineStarts: lineStarts,
      count: count)
    return min(lo, hi)..<max(lo, hi)
  }
}

/// Alias so the file reads clearly against `SourceRange` (the spec contract type) vs. the
/// `swift-markdown` position range.
typealias SourceRangeMarkdown = Range<SourceLocation>
