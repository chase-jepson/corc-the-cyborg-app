import XCTest

@testable import FileWorkspaceCore

final class EditorScreenTrackerTests: XCTestCase {
  private let readme = URL(fileURLWithPath: "/private/tmp/proj/README.md")
  private let other = URL(fileURLWithPath: "/private/tmp/proj/other.md")

  /// The screen reports its text before the buffer takes it, so a keystroke is never "replaced from
  /// outside" — adopting would reset the caret and wipe undo on every key.
  func testAKeystrokeNeverMovesTheGeneration() {
    var tracker = EditorScreenTracker()
    tracker.sync(activeURL: readme, activeText: "# proj\n")

    tracker.screenReported("L# proj\n", for: readme)
    tracker.sync(activeURL: readme, activeText: "L# proj\n")
    tracker.screenReported("LO# proj\n", for: readme)
    tracker.sync(activeURL: readme, activeText: "LO# proj\n")

    XCTAssertEqual(tracker.generation, 0)
  }

  /// Reload From Disk, Merge, or a clean tab following the disk: the buffer changed and the screen
  /// never said so.
  func testTextReplacedFromOutsideMovesTheGeneration() {
    var tracker = EditorScreenTracker()
    tracker.sync(activeURL: readme, activeText: "# proj\n")
    tracker.screenReported("LOCAL # proj\n", for: readme)
    tracker.sync(activeURL: readme, activeText: "LOCAL # proj\n")

    tracker.sync(activeURL: readme, activeText: "# proj\nEXTERNAL change by an agent\n")

    XCTAssertEqual(tracker.generation, 1)
  }

  func testTheScreenHoldsTheAdoptedTextAfterwards() {
    var tracker = EditorScreenTracker()
    tracker.sync(activeURL: readme, activeText: "LOCAL")
    tracker.sync(activeURL: readme, activeText: "EXTERNAL")

    tracker.screenReported("XEXTERNAL", for: readme)
    tracker.sync(activeURL: readme, activeText: "XEXTERNAL")

    XCTAssertEqual(tracker.generation, 1, "typing after the reload builds on the adopted text")
  }

  /// A save leaves the text as it was; so do find, go-to-line and every other non-text change.
  func testAnUnchangedBufferNeverMovesTheGeneration() {
    var tracker = EditorScreenTracker()
    tracker.sync(activeURL: readme, activeText: "text")
    tracker.sync(activeURL: readme, activeText: "text")

    XCTAssertEqual(tracker.generation, 0)
  }

  /// Another file gets its own fresh text view, built from its buffer; a renamed file too.
  func testSwitchingOrRenamingTheActiveFileNeverMovesTheGeneration() {
    var tracker = EditorScreenTracker()
    tracker.sync(activeURL: readme, activeText: "readme")
    tracker.sync(activeURL: other, activeText: "other")
    tracker.sync(activeURL: readme, activeText: "readme")
    tracker.sync(activeURL: nil, activeText: nil)
    tracker.sync(activeURL: other, activeText: "other")

    XCTAssertEqual(tracker.generation, 0)
  }

  /// A report from a stale view of another file says nothing about the active one.
  func testAReportForAnotherFileIsNotTheActiveScreen() {
    var tracker = EditorScreenTracker()
    tracker.sync(activeURL: readme, activeText: "readme")

    tracker.screenReported("stale", for: other)
    tracker.sync(activeURL: readme, activeText: "readme")

    XCTAssertEqual(tracker.generation, 0)
  }

  /// String equality calls "é" and "e + combining accent" equal. An outside tool that only
  /// renormalized the file still changed its bytes, so the screen must adopt them.
  func testAChangeThatOnlyRenormalizesTheTextMovesTheGeneration() {
    var tracker = EditorScreenTracker()
    tracker.sync(activeURL: readme, activeText: "caf\u{E9}\n")

    tracker.sync(activeURL: readme, activeText: "cafe\u{301}\n")

    XCTAssertEqual(tracker.generation, 1)
  }
}
