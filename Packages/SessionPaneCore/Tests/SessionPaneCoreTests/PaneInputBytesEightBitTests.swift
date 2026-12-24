import Foundation
import XCTest

@testable import SessionPaneCore

/// After S8C1T (`ESC SP G`) a terminal answers with 8-bit C1 controls (`0x9B` for `ESC [`). Such an
/// answer is never typed, so it must not open the echo window (hyg9 note 3, review-hyg9 L4).
final class PaneInputBytesEightBitTests: XCTestCase {
  private func c1(_ lead: UInt8, _ rest: String) -> Data {
    Data([lead]) + Data(rest.utf8)
  }

  func testAnEightBitTerminalAnswerIsNeverTyped() {
    let answers = [
      c1(0x9B, "12;40R"), c1(0x9B, "?1;2c"), c1(0x9B, "?2004;1$y"), c1(0x90, "1$r0m\u{1B}\\"),
      c1(0x9D, "11;rgb:1e1e/1e1e/1e1e\u{07}"), c1(0x9B, "<0;12;5M"), c1(0x9B, "I"),
    ]
    XCTAssertEqual(answers.map { PaneInputBytes.isTyped($0) }, Array(repeating: false, count: answers.count))
  }

  /// Valid UTF-8 never starts with 0x80–0x9F, so typed text keeps reading as typed.
  func testUTF8TextIsStillTyped() {
    let samples = ["é", "€", "中", "😀", "e\u{0301}", "\u{0301}", "plain", "日本語"]
    for sample in samples {
      let bytes = Data(sample.utf8)
      XCTAssertFalse((0x80...0x9F).contains(bytes[bytes.startIndex]), "\(sample) leads with a C1 byte")
      XCTAssertTrue(PaneInputBytes.isTyped(bytes), sample)
    }
  }

  /// The pane-level effect: an 8-bit cursor-position answer opens no echo window, so sustained output
  /// after it turns a Waiting pane Working as early as it would with no input at all.
  func testAnEightBitAnswerOpensNoEchoWindow() throws {
    let baseline = try XCTUnwrap(firstWorking(afterInput: nil))
    let afterAnswer = try XCTUnwrap(firstWorking(afterInput: c1(0x9B, "12;40R")))
    XCTAssertEqual(afterAnswer, baseline)
    let afterKey = try XCTUnwrap(firstWorking(afterInput: Data("e".utf8)))
    XCTAssertGreaterThan(afterKey, baseline, "control: a typed key does open the window")
  }

  /// An 8-bit focus report gets its focus window as the 7-bit one does: the redraw it makes is not work.
  func testAnEightBitFocusReportOpensTheFocusWindowLikeTheSevenBitOne() throws {
    let sevenBit = try XCTUnwrap(firstWorking(afterInput: Data("\u{1B}[I".utf8)))
    let eightBit = try XCTUnwrap(firstWorking(afterInput: c1(0x9B, "I")))
    XCTAssertEqual(eightBit, sevenBit)
    XCTAssertGreaterThan(sevenBit, try XCTUnwrap(firstWorking(afterInput: nil)), "control: the window delays Working")
  }

  /// An 8-bit arrow key is a key, as `PaneInputClassifier` reads it: it opens the echo window.
  func testAnEightBitArrowKeyOpensTheEchoWindowLikeTheSevenBitOne() throws {
    let sevenBit = try XCTUnwrap(firstWorking(afterInput: Data("\u{1B}[A".utf8)))
    XCTAssertEqual(try XCTUnwrap(firstWorking(afterInput: c1(0x9B, "A"))), sevenBit)
    XCTAssertGreaterThan(sevenBit, try XCTUnwrap(firstWorking(afterInput: nil)))
  }

  /// When a Waiting pane first reads Working, with a redraw every 50 ms from 20 s on and `input` sent
  /// at 20 s.
  private func firstWorking(afterInput input: Data?) -> UInt64? {
    let second: UInt64 = 1_000_000_000
    let activity = PaneActivity(launchedAtNanos: 0)
    activity.recordOutput(Data(CapturedFrames.codexComposer.utf8), atNanos: 1 * second)
    if let input { activity.recordInput(input, atNanos: 20 * second) }
    for step: UInt64 in 1...200 {
      let at = 20 * second + step * 50_000_000
      activity.recordOutput(Data(CapturedFrames.claudeSpinner.utf8), atNanos: at)
      let status = PaneStatusClassifier.classify(activity.snapshot(), kind: .agent, nowNanos: at)
      if status == .working { return at }
    }
    return nil
  }
}
