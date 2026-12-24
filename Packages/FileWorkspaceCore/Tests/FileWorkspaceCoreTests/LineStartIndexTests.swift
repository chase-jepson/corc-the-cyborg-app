import Foundation
import XCTest

@testable import FileWorkspaceCore

/// The gutter's character-to-line index. Every answer must match the linear scan it replaces
/// (`reference`, that scan verbatim), for every terminator `NSString` knows, and it
/// must stay correct across edits applied incrementally. Scan counts pin that lookups and edits stay
/// off the linear path — review 2026-09-29 timed 3.6 ms per lookup near line 100k.
final class LineStartIndexTests: XCTestCase {
  /// The pre-index `lineNumber(containing:in:)`: walks every line from the start of the text.
  private func reference(_ location: Int, in content: NSString) -> Int {
    var line = 1
    var index = 0
    while index < content.length {
      var end = 0
      var contentsEnd = 0
      content.getLineStart(
        nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: index, length: 0))
      guard end > index else { break }
      guard contentsEnd < end else { break }
      guard end <= location else { break }
      index = end
      line += 1
    }
    return line
  }

  private func assertMatchesReference(
    _ index: LineStartIndex, _ content: NSString, _ context: String = "",
    file: StaticString = #filePath, line: UInt = #line
  ) {
    for location in 0...(content.length + 1) {
      let expected = reference(location, in: content)
      let actual = index.lineNumber(containing: location)
      if actual != expected {
        return XCTFail(
          "\(context) offset \(location) in \(content.debugDescription): \(actual) != \(expected)",
          file: file, line: line)
      }
    }
    XCTAssertEqual(
      index.lineCount, reference(content.length, in: content), context, file: file, line: line)
  }

  func testEveryTerminatorKindMatchesTheLinearScan() {
    let samples = [
      "", "a", "a\n", "a\nb", "a\r\nb\r\n", "a\rb\r", "a\r\r\nb", "\n\n", "\r\n\r\n",
      "a\u{85}b", "a\u{2028}b\u{2029}c\u{2029}", "x\r\n\u{2028}\r", "😀\n😀\r\n😀",
    ]
    for sample in samples {
      let content = sample as NSString
      assertMatchesReference(LineStartIndex(content), content, "built from")
    }
  }

  func testAnEditRescansOnlyTheLinesAroundIt() {
    let content = NSMutableString(string: GutterHarness.numberedLines(5_000))
    var index = LineStartIndex(content)
    let scanned = index.linesScanned
    let at = GoToLine.offset(forLine: 4_000, in: content as String) + 2
    content.insert("Z\nY", at: at)
    index.applyEdit(editedRange: NSRange(location: at, length: 3), changeInLength: 3, in: content)
    XCTAssertLessThanOrEqual(index.linesScanned - scanned, 5, "an edit must not rescan the file")
    XCTAssertEqual(index.starts, LineStartIndex(content).starts)
    XCTAssertEqual(index.lineNumber(containing: at + 1), 4_000)
    XCTAssertEqual(index.lineNumber(containing: at + 2), 4_001)
  }

  /// Random replacements over an alphabet dense in terminators — including edits that split or join
  /// a CRLF pair and edits at offset 0 and at the end — each applied incrementally, then checked
  /// against a fresh build and against the linear scan.
  func testRandomEditsMatchAFreshBuild() {
    let pieces = ["a", "bc", "\n", "\r", "\r\n", "\u{85}", "\u{2028}", "\u{2029}", "é", "😀"]
    var random = SplitMix64(seed: 0x5EED_2026_0929)
    let content = NSMutableString()
    var index = LineStartIndex(content)

    for step in 0..<2_000 {
      let length = content.length
      let start = Int(random.next() % UInt64(length + 1))
      let removed = Int(random.next() % UInt64(min(length - start, 6) + 1))
      let insertion = (0..<Int(random.next() % 5)).map { _ in
        pieces[Int(random.next() % UInt64(pieces.count))]
      }.joined()

      content.replaceCharacters(in: NSRange(location: start, length: removed), with: insertion)
      let inserted = (insertion as NSString).length
      index.applyEdit(
        editedRange: NSRange(location: start, length: inserted),
        changeInLength: inserted - removed, in: content)

      let fresh = LineStartIndex(content)
      XCTAssertEqual(index.starts, fresh.starts, "step \(step): \(content.debugDescription)")
      guard index.starts == fresh.starts else { return }
      if step % 50 == 0 { assertMatchesReference(index, content, "step \(step)") }
    }
  }
}

/// A small seeded generator so a failing edit sequence replays exactly.
struct SplitMix64: RandomNumberGenerator {
  private var state: UInt64

  init(seed: UInt64) { state = seed }

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}
