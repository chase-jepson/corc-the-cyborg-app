import AppKit
import XCTest

@testable import FileWorkspaceCore

/// Edits that arrive in one `beginEditing`/`endEditing` batch reach the ruler as a single coalesced
/// edit when the batch closes. Review 2026-09-29: a read of the ruler INSIDE an open batch saw the
/// text's new length, rebuilt the line index from the already-edited text, and the closing edit
/// was then applied on top a second time. The lengths agreed afterwards, so nothing ever repaired
/// the extra lines.
@MainActor
final class LineNumberBatchEditTests: XCTestCase {
  private var harness: GutterHarness!

  override func tearDown() async throws {
    harness = nil
  }

  private var storage: NSTextStorage { harness.textView.textStorage! }

  /// Compares the ruler's index to a fresh build WITHOUT reading through the ruler first, so the
  /// ruler's own length check cannot quietly repair a stale index before it is looked at.
  private func assertIndexMatchesText(
    _ context: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    let fresh = LineStartIndex(storage.string as NSString)
    XCTAssertEqual(harness.ruler.lineIndex.starts, fresh.starts, context, file: file, line: line)
  }

  func testAReadInsideABatchDoesNotApplyTheEditTwice() {
    harness = GutterHarness(text: GutterHarness.numberedLines(50))
    storage.beginEditing()
    storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "new\n")
    harness.ruler.updateCurrentLine(from: harness.textView)
    storage.endEditing()

    assertIndexMatchesText("after a read inside the batch")
    XCTAssertEqual(harness.ruler.lineIndex.lineCount, 52)
    harness.textView.setSelectedRange(NSRange(location: 0, length: 0))
    harness.ruler.updateCurrentLine(from: harness.textView)
    XCTAssertEqual(harness.ruler.currentLine, 1)
  }

  /// Random batches of edits over a terminator-dense alphabet, driven through a real text storage
  /// and the ruler's own edit notifications, with ruler reads at random points inside the batch.
  func testRandomBatchesWithReadsInsideMatchAFreshBuild() {
    harness = GutterHarness(text: "a\nb\r\nc")
    let pieces = ["a", "bc", "\n", "\r", "\r\n", "\u{85}", "\u{2028}", "\u{2029}", "é", "😀"]
    var random = SplitMix64(seed: 0xBA7C_2026_0929)

    for batch in 0..<400 {
      storage.beginEditing()
      for _ in 0..<(1 + Int(random.next() % 4)) {
        let length = storage.length
        let start = Int(random.next() % UInt64(length + 1))
        let removed = Int(random.next() % UInt64(min(length - start, 6) + 1))
        let insertion = (0..<Int(random.next() % 5)).map { _ in
          pieces[Int(random.next() % UInt64(pieces.count))]
        }.joined()
        storage.replaceCharacters(in: NSRange(location: start, length: removed), with: insertion)
        if random.next() % 2 == 0 { harness.ruler.updateCurrentLine(from: harness.textView) }
      }
      storage.endEditing()

      let fresh = LineStartIndex(storage.string as NSString)
      XCTAssertEqual(
        harness.ruler.lineIndex.starts, fresh.starts,
        "batch \(batch): \((storage.string as NSString).debugDescription)")
      guard harness.ruler.lineIndex.starts == fresh.starts else { return }
    }
  }
}
