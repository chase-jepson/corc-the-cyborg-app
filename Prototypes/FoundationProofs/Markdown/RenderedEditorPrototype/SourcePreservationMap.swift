import Foundation
import Markdown

/// Task 7a — the source-preservation map.
///
/// It locates the OD-1 PROTECTED constructs (raw HTML, HTML comments, footnotes, front matter,
/// reference definitions, unknown directives) as byte spans into the exact source revision, and it
/// returns their bytes straight from `source` — never parsed-and-reserialized (P-3). It also carries
/// the flavor-aware classification that disambiguates a construct the two forges treat differently
/// (OD-2), and a flavor-aware structural parse for the render-equivalence leg (P-1's weaker,
/// separate assertion). All offsets are UTF-8 byte offsets into `source`.
///
/// Behavioral guards carry `// MUTATION POINT n:` labels, each proven by one named test in
/// `RoundTripTests`.
public enum ProtectedKind: String, Sendable, Equatable {
  case frontMatter
  case htmlComment
  case htmlElement
  case referenceDefinition
  case footnoteReference
  case footnoteDefinition
  case unknownDirective
}

public struct ProtectedSpan: Sendable, Equatable {
  public let kind: ProtectedKind
  /// UTF-8 byte offsets into the source revision (half-open).
  public let range: Range<Int>

  public init(kind: ProtectedKind, range: Range<Int>) {
    self.kind = kind
    self.range = range
  }
}

/// How a leading YAML front-matter block is presented, per the document's flavor. The SOURCE bytes
/// are identical in every case; only the presentation classification changes (OD-2).
public enum FrontMatterClassification: String, Sendable, Equatable {
  /// strictlyGitLab / both: hidden document metadata.
  case metadata
  /// strictlyGitHub: the leading `---` is a thematic break followed by ordinary content.
  case thematicBreakThenContent
  /// No front matter present.
  case none
}

public struct SourcePreservationMap: Sendable {
  public let source: [UInt8]
  public let flavor: DocumentFlavor
  public let protectedSpans: [ProtectedSpan]
  private let text: String

  public init(snapshot: DocumentSnapshot) {
    self.init(source: snapshot.source, flavor: snapshot.flavor)
  }

  public init(source: [UInt8], flavor: DocumentFlavor) {
    self.source = source
    self.flavor = flavor
    self.text = String(decoding: source, as: UTF8.self)
    self.protectedSpans = ProtectedSpanScanner.scan(source)
  }

  /// The exact source bytes for a byte range — always a straight slice of `source`.
  public func sourceBytes(in range: Range<Int>) -> [UInt8] {
    Array(source[range])
  }

  public func spans(of kind: ProtectedKind) -> [ProtectedSpan] {
    protectedSpans.filter { $0.kind == kind }
  }

  /// The preserved bytes of a protected construct — the exact source slice, never reserialized.
  ///
  /// MUTATION POINT 2 (protected-span reserialization): replacing `return Array(source[span.range])`
  /// with `return reserialized(span)` normalizes quoting and whitespace and loses byte-identity —
  /// `testEveryProtectedConstructSurvivesOpenSaveByteForByte` goes RED.
  public func preservedBytes(of span: ProtectedSpan) -> [UInt8] {
    return Array(source[span.range])
  }

  /// A deliberately LOSSY normalization of a protected span (collapses runs of spaces, rewrites
  /// double quotes). It exists ONLY to make MUTATION POINT 2 a real, executable swap; production
  /// code never calls it on the preserve path.
  func reserialized(_ span: ProtectedSpan) -> [UInt8] {
    let slice = String(decoding: source[span.range], as: UTF8.self)
    let normalized =
      slice
      .replacingOccurrences(of: "  ", with: " ")
      .replacingOccurrences(of: "\"", with: "'")
    return Array(normalized.utf8)
  }

  /// Classify a leading front-matter block for this document's flavor.
  ///
  /// MUTATION POINT 3 (flavor-blind classification): returning `.metadata` for `.strictlyGitHub`
  /// ignores the flavor and applies the wrong forge's rule —
  /// `testFrontMatterClassificationHonorsFlavorWithoutTouchingSource` goes RED on the GitHub case.
  public func frontMatterClassification() -> FrontMatterClassification {
    guard protectedSpans.contains(where: { $0.kind == .frontMatter }) else {
      return .none
    }
    switch flavor {
    case .strictlyGitLab, .both:
      return .metadata
    case .strictlyGitHub:
      return .thematicBreakThenContent
    }
  }

  /// The flavor-aware block structure signature (render-equivalence leg). The document is parsed
  /// with the forge-appropriate options; this reports the ordered top-level node types. It is a
  /// STRUCTURAL parse-equivalence check, NOT a pixel render — an honest, offline-verifiable stand-in
  /// for forge HTML rendering (the report states what is not covered).
  public func blockStructureSignature() -> [String] {
    let document = Document(parsing: text, options: parseOptions(for: flavor))
    return document.children.map { String(describing: type(of: $0)) }
  }
}

/// A deterministic, line-ending-agnostic byte scanner for the OD-1 protected constructs. It never
/// mutates or reserializes; it only reports byte spans into the source revision. Working on raw
/// bytes keeps offsets exact across LF, CRLF, and lone-CR line endings (cmark position tables
/// normalize line endings and cannot be trusted for byte-exact CRLF offsets).
enum ProtectedSpanScanner {
  private struct PhysicalLine {
    let fullRange: Range<Int>  // includes the line terminator
    let contentEnd: Int  // byte offset of the end of content (before the terminator)
    let content: String  // decoded content without the terminator
  }

  static func scan(_ source: [UInt8]) -> [ProtectedSpan] {
    let lines = physicalLines(source)
    var spans: [ProtectedSpan] = []
    spans.append(contentsOf: frontMatter(lines))
    spans.append(contentsOf: htmlComments(source))
    spans.append(contentsOf: htmlElements(source, excluding: spans))
    spans.append(contentsOf: lineDirectives(lines))
    let footnoteDefs = footnoteDefinitions(lines)
    spans.append(contentsOf: footnoteDefs)
    spans.append(contentsOf: referenceDefinitions(lines))
    spans.append(contentsOf: footnoteReferences(source, excluding: footnoteDefs))
    return spans.sorted { $0.range.lowerBound < $1.range.lowerBound }
  }

  // MARK: line splitting (terminator-accurate)

  private static func physicalLines(_ source: [UInt8]) -> [PhysicalLine] {
    var lines: [PhysicalLine] = []
    var i = 0
    var start = 0
    func emit(contentEnd: Int, fullEnd: Int) {
      let content = String(decoding: source[start..<contentEnd], as: UTF8.self)
      lines.append(
        PhysicalLine(fullRange: start..<fullEnd, contentEnd: contentEnd, content: content))
    }
    while i < source.count {
      let b = source[i]
      if b == 0x0A {  // \n
        emit(contentEnd: i, fullEnd: i + 1)
        i += 1
        start = i
      } else if b == 0x0D {  // \r
        if i + 1 < source.count && source[i + 1] == 0x0A {
          emit(contentEnd: i, fullEnd: i + 2)
          i += 2
        } else {
          emit(contentEnd: i, fullEnd: i + 1)
          i += 1
        }
        start = i
      } else {
        i += 1
      }
    }
    if start < source.count {
      emit(contentEnd: source.count, fullEnd: source.count)
    }
    return lines
  }

  private static func trimmed(_ s: String) -> String {
    s.trimmingCharacters(in: .whitespaces)
  }

  // MARK: detectors

  private static func frontMatter(_ lines: [PhysicalLine]) -> [ProtectedSpan] {
    guard let first = lines.first, trimmed(first.content) == "---" else { return [] }
    for line in lines.dropFirst() where trimmed(line.content) == "---" {
      return [ProtectedSpan(kind: .frontMatter, range: first.fullRange.lowerBound..<line.fullRange.upperBound)]
    }
    return []
  }

  private static func lineDirectives(_ lines: [PhysicalLine]) -> [ProtectedSpan] {
    var spans: [ProtectedSpan] = []
    var index = 0
    while index < lines.count {
      let content = trimmed(lines[index].content)
      if content == "[[_TOC_]]" {
        spans.append(ProtectedSpan(kind: .unknownDirective, range: contentRange(lines[index])))
        index += 1
      } else if content.hasPrefix(":::") {
        let open = lines[index]
        var close = open
        var j = index + 1
        while j < lines.count {
          if trimmed(lines[j].content) == ":::" {
            close = lines[j]
            break
          }
          j += 1
        }
        spans.append(
          ProtectedSpan(
            kind: .unknownDirective,
            range: open.fullRange.lowerBound..<close.fullRange.upperBound))
        index = j + 1
      } else if content == "```math" {
        let open = lines[index]
        var close = open
        var j = index + 1
        while j < lines.count {
          if trimmed(lines[j].content) == "```" {
            close = lines[j]
            break
          }
          j += 1
        }
        spans.append(
          ProtectedSpan(
            kind: .unknownDirective,
            range: open.fullRange.lowerBound..<close.fullRange.upperBound))
        index = j + 1
      } else {
        index += 1
      }
    }
    return spans
  }

  private static func footnoteDefinitions(_ lines: [PhysicalLine]) -> [ProtectedSpan] {
    lines.compactMap { line in
      let content = line.content
      guard content.hasPrefix("[^"),
        let colon = content.firstIndex(of: ":"),
        content[content.startIndex..<colon].contains("]")
      else {
        return nil
      }
      return ProtectedSpan(kind: .footnoteDefinition, range: contentRange(line))
    }
  }

  private static func referenceDefinitions(_ lines: [PhysicalLine]) -> [ProtectedSpan] {
    lines.compactMap { line in
      let content = line.content
      guard content.hasPrefix("["), !content.hasPrefix("[^"),
        let close = content.firstIndex(of: "]")
      else {
        return nil
      }
      let afterClose = content.index(after: close)
      guard afterClose < content.endIndex, content[afterClose] == ":" else { return nil }
      return ProtectedSpan(kind: .referenceDefinition, range: contentRange(line))
    }
  }

  private static func contentRange(_ line: PhysicalLine) -> Range<Int> {
    line.fullRange.lowerBound..<line.contentEnd
  }

  // MARK: substring detectors (byte-exact)

  private static func htmlComments(_ source: [UInt8]) -> [ProtectedSpan] {
    findDelimited(source, open: Array("<!--".utf8), close: Array("-->".utf8), kind: .htmlComment)
  }

  private static func findDelimited(
    _ source: [UInt8], open: [UInt8], close: [UInt8], kind: ProtectedKind
  ) -> [ProtectedSpan] {
    var spans: [ProtectedSpan] = []
    var i = 0
    while i <= source.count - open.count {
      if matches(source, at: i, pattern: open) {
        var j = i + open.count
        while j <= source.count - close.count {
          if matches(source, at: j, pattern: close) {
            spans.append(ProtectedSpan(kind: kind, range: i..<(j + close.count)))
            i = j + close.count
            break
          }
          j += 1
        }
        if j > source.count - close.count { break }
      } else {
        i += 1
      }
    }
    return spans
  }

  /// Locate `<tag ...>...</tag>` HTML elements (block or inline) as byte spans. Skips any opener
  /// that begins inside an already-detected span (e.g. an HTML comment).
  private static func htmlElements(_ source: [UInt8], excluding existing: [ProtectedSpan])
    -> [ProtectedSpan]
  {
    var spans: [ProtectedSpan] = []
    var i = 0
    while i < source.count {
      if source[i] == UInt8(ascii: "<"), i + 1 < source.count, isASCIILetter(source[i + 1]),
        !isInside(i, existing)
      {
        // read tag name
        var k = i + 1
        var name: [UInt8] = []
        while k < source.count, isASCIILetterOrDigit(source[k]) {
          name.append(source[k])
          k += 1
        }
        let close = Array("</".utf8) + name + Array(">".utf8)
        if let end = firstMatch(source, of: close, from: k) {
          spans.append(ProtectedSpan(kind: .htmlElement, range: i..<(end + close.count)))
          i = end + close.count
          continue
        }
      }
      i += 1
    }
    return spans
  }

  private static func footnoteReferences(_ source: [UInt8], excluding defs: [ProtectedSpan])
    -> [ProtectedSpan]
  {
    var spans: [ProtectedSpan] = []
    let openBracket = UInt8(ascii: "[")
    let caret = UInt8(ascii: "^")
    let closeBracket = UInt8(ascii: "]")
    var i = 0
    while i < source.count - 2 {
      if source[i] == openBracket, source[i + 1] == caret, !isInside(i, defs) {
        var k = i + 2
        while k < source.count, source[k] != closeBracket, source[k] != 0x0A, source[k] != 0x0D {
          k += 1
        }
        if k < source.count, source[k] == closeBracket {
          let end = k + 1
          // a definition is `[^id]:` at line context; references are not followed by ':'
          if end >= source.count || source[end] != UInt8(ascii: ":") {
            spans.append(ProtectedSpan(kind: .footnoteReference, range: i..<end))
          }
          i = end
          continue
        }
      }
      i += 1
    }
    return spans
  }

  // MARK: byte helpers

  private static func matches(_ source: [UInt8], at index: Int, pattern: [UInt8]) -> Bool {
    guard index + pattern.count <= source.count else { return false }
    for offset in 0..<pattern.count where source[index + offset] != pattern[offset] {
      return false
    }
    return true
  }

  private static func firstMatch(_ source: [UInt8], of pattern: [UInt8], from start: Int) -> Int? {
    guard pattern.count <= source.count else { return nil }
    var i = start
    while i <= source.count - pattern.count {
      if matches(source, at: i, pattern: pattern) { return i }
      i += 1
    }
    return nil
  }

  private static func isInside(_ index: Int, _ spans: [ProtectedSpan]) -> Bool {
    spans.contains { $0.range.contains(index) }
  }

  private static func isASCIILetter(_ b: UInt8) -> Bool {
    (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
  }

  private static func isASCIILetterOrDigit(_ b: UInt8) -> Bool {
    isASCIILetter(b) || (b >= 0x30 && b <= 0x39)
  }
}
