import Foundation
import XCTest
@testable import AgentSignalsCore

/// review-cl1b S1 and LOW-5: the marker scan's work stays linear in the text, whatever its frame lines
/// and hex runs. The `UserPromptSubmit` and `Stop` hook helper runs it with a 200 ms deadline, then exits
/// (AgentBridgeCore `HookProcess`): a slower scan loses the spool line (a lost `Stop` holds the pane
/// working). In the App it runs under the pane monitor's lock, which every keystroke takes too.
///
/// The budget is for this DEBUG build under a full gate: each case scans in 3–20 ms here (best of two
/// runs), so 0.5 s leaves 25 times that (review-cl1b LOW-h). Each case is sized so the scan it guards
/// against still takes several times the budget: 300 frames of one nonce took 27 s before the fix (cubic:
/// every start sized the text to every later end); and 1,000 starts before one end grow with the square
/// of their count when each start sizes its own span. A scan that applies the limit only after it has
/// stored every hex run is linear too, so the hex-heavy case is also held to a linear baseline: prose of
/// the same size, which the scan reads to its end.
final class MarkerScanBoundsTests: XCTestCase {
  private let wire = "c0b2a1b2c3d4e5f6"
  private let nonce = "0000beef0000beef"
  private static let budget: TimeInterval = 0.5

  /// The best of `tries` runs of `work`: one slow run on a busy Mac is not the scan's own cost.
  private func seconds(tries: Int = 2, _ work: () -> Void) -> TimeInterval {
    (0..<tries).map { _ in
      let started = Date()
      work()
      return Date().timeIntervalSince(started)
    }.min() ?? 0
  }

  private func frames(_ count: Int, size: Int, nonce: String? = nil) -> String {
    let nonce = nonce ?? self.nonce
    return String(
      repeating: "Corc body \(nonce) starts (\(size) non-space characters)\nabc\nCorc body \(nonce) ends\n",
      count: count)
  }

  /// ⟲ S1: 300 frames of one nonce whose size is wrong — an owner's prompt or a reply full of frame-shaped
  /// lines — scan in linear time, and none of them counts.
  func testManyFramesOfOneNonceScanInLinearTime() {
    let text = frames(300, size: 9)
    var found: [String] = []
    let elapsed = seconds { found = PromptMarkers.markers(in: text, limit: SignalSpool.maxMarkers) }
    XCTAssertEqual(found, [], "a frame whose size is wrong never counts")
    XCTAssertLessThan(elapsed, Self.budget, "300 frames of one nonce took \(elapsed) s")
  }

  /// ⟲ S1: 1,000 start lines of one nonce, then its one end line far below: every start meets the same end.
  func testManyStartsBeforeOneEndScanInLinearTime() {
    let start = "Corc body \(nonce) starts (5 non-space characters)\n"
    let text = String(repeating: start + "line of text\n", count: 1_000) + String(repeating: "filler text\n", count: 2_000)
      + "\nCorc body \(nonce) ends\n"
    var found: [String] = []
    let elapsed = seconds { found = PromptMarkers.markers(in: text, limit: SignalSpool.maxMarkers) }
    XCTAssertEqual(found, [])
    XCTAssertLessThan(elapsed, Self.budget, "1,000 starts before one end took \(elapsed) s")
  }

  /// A real-shape mixed record (about 30 KB): an owner's prompt with frame-shaped lines of its own, then a
  /// whole Corc message, as a logged-in Claude stores it. Fast, and the message still counts.
  func testAMixedRealShapeRecordScansFastAndCounts() throws {
    let line = try PromptLine.messagePreface(id: wire, sender: "claude·peer").get().text
    let text = (1...300).map { String(format: "body line %03d ", $0) + String(repeating: "x", count: 60) }.joined(separator: "\n")
    let body = try PromptBody.framing(try PromptSanitizer.sanitizeBody(text).get(), nonce: nonce).get().text
    let owner = String(repeating: "see Corc body 1111111111111111 starts (3 non-space characters)\nabc\n", count: 40)
      + frames(40, size: 4, nonce: "2222222222222222")
    let record = owner + line + "\n\n<pasted_content id=\"ccc5\">\n\(body)\n</pasted_content id=\"ccc5\">\n"
    XCTAssertGreaterThan(record.utf8.count, 25_000)
    var found: [String] = []
    let elapsed = seconds { found = PromptMarkers.markers(in: record) }
    XCTAssertEqual(found, [wire, nonce], "the whole message counts; the owner's broken frames never do")
    XCTAssertLessThan(elapsed, Self.budget, "a 30 KB record took \(elapsed) s")
  }

  /// ⟲ LOW-5: a 10 MB prompt of 250,000 distinct hex runs (a pasted log of commit hashes) scans within
  /// the budget: with `limit`, the scan stops once it has that many markers.
  func testAHexHeavyMultiMegabytePromptScansWithinTheBudget() {
    let log = (0..<250_000).map { String(format: "%016x commit message number %d", $0 &* 7919, $0) }.joined(separator: "\n")
    XCTAssertGreaterThan(log.utf8.count, 10_000_000)
    var found: [String] = []
    let elapsed = seconds { found = PromptMarkers.markers(in: log, limit: SignalSpool.maxMarkers) }
    XCTAssertEqual(found.count, SignalSpool.maxMarkers)
    XCTAssertEqual(found.first, String(format: "%016x", 0))
    XCTAssertLessThan(elapsed, Self.budget, "a 10 MB hex-heavy prompt took \(elapsed) s")
    let prose = String(repeating: "the quick brown fox jumps over the lazy dog\n", count: log.utf8.count / 44)
    let baseline = seconds { _ = PromptMarkers.markers(in: prose, limit: SignalSpool.maxMarkers) }
    XCTAssertLessThan(elapsed, 2 * baseline, "hex-heavy \(elapsed) s against \(baseline) s for prose: the limit stops no work")
  }

  /// LOW-5: the bound keeps D2: a frame-shaped line far below the first `limit` markers still breaks its
  /// nonce, and a whole message far below them is still found when the limit allows it.
  func testTheBoundKeepsTheFrameCheck() throws {
    let log = (0..<50).map { String(format: "%010x commit", $0 &* 7919) }.joined(separator: "\n")
    let broken = "\(nonce) said\n" + log + "\nCorc body \(nonce) ends\n"
    XCTAssertFalse(PromptMarkers.markers(in: broken, limit: 4).contains(nonce), "the nonce's lone end line breaks it")
    let line = try PromptLine.messagePreface(id: wire, sender: "claude·peer").get().text
    let body = try PromptBody.framing(try PromptSanitizer.sanitizeBody("hello\nworld").get(), nonce: nonce).get().text
    XCTAssertEqual(PromptMarkers.markers(in: log + "\n" + line + body), Array(PromptMarkers.markers(in: log)) + [wire, nonce])
  }
}
