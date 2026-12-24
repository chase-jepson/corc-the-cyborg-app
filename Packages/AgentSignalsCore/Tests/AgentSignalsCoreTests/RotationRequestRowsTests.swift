import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

private typealias Captured = ClaudePasteEchoFixture

/// CX8e. The rotation's handoff request gets its Enter only if its nonce shows in the bytes since the paste, and
/// Claude's capped box draws only the last rows of a long line. These tests draw those rows from the real words, on the
/// capture's own tracker: the captures themselves hold an older text, and they pass whatever the template says.
final class RotationRequestRowsTests: XCTestCase {
  private let nonce = "0f1e2d3c4b5a6978"
  private var text: String { RotationRequest.text(nonce: nonce) }
  private let enter = EnterGuard.Decision.sendEnter(Data([0x0D]))
  /// Words enough to fill a row at 58 columns.
  private let oneRowMore = "and one row of words after it, long enough to fill a row of this box"
  private let lineMissing = EnterGuard.Decision.withhold("The pasted line did not show in the session.")

  private func decide(
    _ text: String, capture: String, columns: Int, box: Int, machine: AgentInputStateMachine = .claudeAtPrompt()
  ) throws -> EnterGuard.Decision {
    let injection = PromptInjection(line: try PromptLine.replaying(text, marker: nonce).get())
    let before = try Captured.terminal(capture, delivery: "req", through: "whole").before
    let shown = before.feeding(Captured.cappedBoxBytes(text, columns: columns, box: box)[...], at: Clock.at(10.1))
    return EnterGuard.decide(
      machine: machine, kind: .handoffRequest, injection: injection, pasteStartedAt: Clock.at(10),
      pasteMark: before.mark, now: Clock.at(10.5), context: openContext(terminal: shown), screen: nil, boxBefore: nil)
  }

  /// The drawing is what the live CLI drew: for the text the captures hold, its last 5 rows are the box's rows on
  /// the captured screen, at both widths, and that text gets its Enter.
  func testTheModelDrawsTheRowsTheCapturesDrew() throws {
    let old = Captured.capturedRequest(nonce: nonce)
    for (capture, columns) in [("rotation-w58x20", 58), ("rotation-w80x20", 80)] {
      let screen = try Captured.screen("\(capture)-req-whole")
      let box = screen.rows[12...16].map { row in
        row.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "❯", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
      }
      XCTAssertEqual(box, Array(Captured.boxRows(old, columns: columns).suffix(5)), capture)
      XCTAssertEqual(try decide(old, capture: capture, columns: columns, box: 5), enter, capture)
    }
  }

  /// The pin: the last nonce ends the request, at each width the rotation's panes use. A word after it costs a row
  /// the box may not draw, and with no nonce in the bytes there is no Enter, no rotation and a stalled night.
  func testNoRowFollowsTheLastNonce() {
    for columns in [58, 60, 80] {
      let rows = Captured.boxRows(text, columns: columns)
      let last = rows.lastIndex { $0.contains(nonce) }
      XCTAssertEqual(last, rows.count - 1, "\(columns) columns")
      XCTAssertEqual(rows.last?.hasSuffix(nonce), true, "\(columns) columns: nothing after the nonce, not even a stop")
    }
    XCTAssertTrue(text.hasSuffix(" \(CorcWords.handoffEnd.current) \(nonce)"))
  }

  /// A reply's marker line must equal the words asked for: a mark after the last nonce could be copied into it
  /// (`HandoffCapture` compares the whole line).
  func testTheRequestAsksForBothMarkersAndTheWholeHandoffInsideThem() throws {
    let markers = try XCTUnwrap(text.range(of: "between a line \(CorcWords.handoffBegin.current) \(nonce) and a line \(CorcWords.handoffEnd.current) \(nonce)"))
    let status = try XCTUnwrap(text.range(of: "End the handoff with one line STATUS:"))
    XCTAssertLessThan(status.lowerBound, markers.lowerBound, "the STATUS line's words stand before the last nonce")
  }

  /// The request gets its Enter in every box a short pane caps it at, down to one row. 5 rows is 58x20 and 80x20, 6 is
  /// 58x22 and 60x22, 4 is 80x18.
  func testTheRequestGetsItsEnterWhateverTheBoxCaps() throws {
    for (capture, columns, boxes) in [
      ("rotation-w58x20", 58, 1...6), ("rotation-w58x20", 60, 1...6), ("rotation-w80x20", 80, 1...6), ("rotation-w58x20", 40, 1...6),
    ] {
      for box in boxes {
        XCTAssertEqual(try decide(text, capture: capture, columns: columns, box: box), enter, "\(columns) columns, \(box) rows")
      }
    }
  }

  /// The control: this drawing CAN fail. A tail longer than the box leaves no nonce in the bytes: no Enter. (The line's
  /// 800-character limit leaves room for only this much more, so the box here is one row.)
  func testATailPastTheBoxGetsNoEnter() throws {
    XCTAssertEqual(try decide(text + " " + oneRowMore, capture: "rotation-w58x20", columns: 58, box: 1), lineMissing)
  }

  /// Codex's Enter reads the same bytes by the same rule. No capture shows a Codex composer capped, so this is the rule
  /// and the last row only: a request whose nonce ends it passes on whatever row the composer keeps.
  func testACodexPaneReadsTheRequestFromTheSameRow() throws {
    let machine = AgentInputStateMachine(subscription: .codexPersonal, generation: 1).applying([
      signal(.sessionStarted(.startup), at: 0), signal(promptIn, at: 1), signal(cleanStop, at: 5),
    ])
    XCTAssertEqual(try decide(text, capture: "rotation-w58x20", columns: 58, box: 1, machine: machine), enter)
    XCTAssertEqual(try decide(text + " " + oneRowMore, capture: "rotation-w58x20", columns: 58, box: 1, machine: machine), lineMissing)
  }
}
