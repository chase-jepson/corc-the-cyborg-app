import AgentSignalsCore
import Foundation
import SwiftTerm
import XCTest

/// lane-prec: the Debug PTY tap's replay (`PtyTapReplay`), proven on synthetic taps built from Claude
/// 2.1.296's own bytes (the QA pane's capture, `w58x40`, 58x40): replayed into a real view, the box holds
/// the pasted line — and a cell redrawn after it is named, with its SGR attributes. `testReplayTheNamedTap`
/// replays a live tap when `PTY_TAP` names one (`Scripts/replay-pty-tap.sh`).
@MainActor
final class PtyTapReplayTests: XCTestCase {
  private static let fixtures = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // SwiftTermContractTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // SwiftTermContract
    .deletingLastPathComponent()  // Packages
    .appendingPathComponent("AgentSignalsCore/Tests/AgentSignalsCoreTests/Fixtures/claude/lp-paste-echo-2.1.296")

  private struct Points: Decodable {
    struct Capture: Decodable {
      struct Point: Decodable {
        let screen: String
        let offset: Int
      }

      let capture: String
      let points: [Point]
    }

    let id: String
    let sender: String
    let captures: [Capture]
  }

  /// A tap as the App writes one: the view's size, the capture's bytes up to the line's echo as frames
  /// handed and fed, the line's paste as automation's write, then `extra` frames, a look of the line's
  /// wait that saw `framesFed` frames, and a hold. Numbered in order.
  private func syntheticTap(
    extra: [String] = [], lookSeesExtra: Int? = nil, narrowedFrom wide: Int? = nil
  ) throws -> (records: [PtyTapRecord], line: String) {
    let points = try JSONDecoder().decode(Points.self, from: Data(contentsOf: Self.fixtures.appendingPathComponent("points.json")))
    let capture = try XCTUnwrap(points.captures.first { $0.capture == "w58x40" })
    let lineAt = try XCTUnwrap(capture.points.first { $0.screen == "w58x40-line" }).offset
    let bytes = [UInt8](try Data(contentsOf: Self.fixtures.appendingPathComponent("w58x40.pty")))
    let line = try capturedPreface(id: points.id, sender: points.sender).text
    var records: [PtyTapRecord] = []
    func add(_ record: PtyTapRecord) {
      var numbered = record
      numbered.n = UInt64(records.count)
      records.append(numbered)
    }
    var meta = PtyTapRecord(t: "meta", ns: 0, wallMs: 0)
    meta.cols = wide ?? 58
    meta.rows = 40
    add(meta)
    var sequence: UInt64 = 0
    func frame(_ chunk: [UInt8]) {
      var out = PtyTapRecord(t: "out", ns: 0, wallMs: 0).with(bytes: Data(chunk))
      out.seq = sequence
      add(out)
      var fed = PtyTapRecord(t: "fed", ns: 0, wallMs: 0)
      fed.seq = sequence
      add(fed)
      sequence += 1
    }
    if let wide {
      // The pane alone, wide: a full-width rule on every row of the alternate screen; then a second pane.
      frame(Array(("\u{1B}[?1049h" + (1...40).map { "\u{1B}[\($0);1H" + String(repeating: "─", count: wide) }.joined()).utf8))
      var size = PtyTapRecord(t: "size", ns: 0, wallMs: 0)
      size.cols = 58
      size.rows = 40
      add(size)
    }
    var offset = 0
    while offset < lineAt {
      let end = min(offset + 700, lineAt)
      frame(Array(bytes[offset..<end]))
      offset = end
    }
    let paste = "\u{1B}[200~\(line)\u{1B}[201~"
    add(PtyTapRecord(t: "src", ns: 0, wallMs: 0).with(bytes: Data(paste.utf8)).sourced("automation"))
    var input = PtyTapRecord(t: "in", ns: 0, wallMs: 0).with(bytes: Data(paste.utf8))
    input.path = "bounded"
    add(input)
    let base = sequence
    for text in extra { frame(Array(text.utf8)) }
    var look = PtyTapRecord(t: "look", ns: 0, wallMs: 0)
    look.phase = "wait"
    look.part = "line"
    look.framesFed = base + UInt64(lookSeesExtra ?? extra.count)
    add(look)
    var hold = PtyTapRecord(t: "hold", ns: 0, wallMs: 0)
    hold.code = "screenLineMissing"
    add(hold)
    return (records, line)
  }

  /// Claude's own redraw of one box cell, the cursor kept: the line's third character (row 32, column 4;
  /// the box of the line's moment runs over rows 32–36, under its top rule on row 31).
  private func redraw(_ character: String, sgr: String) -> String {
    "\u{1B}7\u{1B}[33;5H\u{1B}[\(sgr)m\(character)\u{1B}[0m\u{1B}8"
  }

  /// ⟲ The capture replayed up to the look reads `ours`: the box holds the line, no cell differs, and the
  /// box's cells are listed one by one.
  func testATapOfAPlainEchoReplaysToOurs() throws {
    let (records, line) = try syntheticTap()
    let report = try PtyTapReplay(records: records).replay()
    print(report.text)
    XCTAssertEqual(report.replayed?.reading, .ours)
    XCTAssertEqual(report.line, line)
    XCTAssertNil(report.firstDifference)
    XCTAssertEqual(report.screen.cursorRow, report.boxRows?.upperBound)
    XCTAssertEqual(report.boxRows, 32...36)
    XCTAssertEqual(report.cells.count, line.filter { !$0.isWhitespace }.count)
    XCTAssertTrue(report.text.contains("first difference: none"))
  }

  /// ⟲ A cell Claude redraws as another character, dimmed: the replay reads what the rule reads
  /// (`otherText`) and names the first differing cell — its row, column, character and `dim`.
  func testADimmedWrongCellIsNamedWithItsAttributes() throws {
    let (records, _) = try syntheticTap(extra: [redraw("X", sgr: "2")])
    let report = try PtyTapReplay(records: records).replay()
    print(report.text)
    XCTAssertEqual(report.replayed, .unseen(.otherText))
    let difference = try XCTUnwrap(report.firstDifference)
    XCTAssertTrue(difference.contains("row 32 column 4"), difference)
    XCTAssertTrue(difference.contains("'X'(U+0058)[dim]"), difference)
    XCTAssertTrue(difference.contains("expected 'm'"), difference)
  }

  /// ⟲ The same character redrawn dim reads as ours (the rule reads text only), and the replay still shows
  /// the cell's `dim`; a frame the view took after the look is not replayed.
  func testADimmedRightCellReadsAsOursAndShowsItsDim() throws {
    let (records, _) = try syntheticTap(extra: [redraw("m", sgr: "2;38;5;8"), redraw("Z", sgr: "7")], lookSeesExtra: 1)
    let report = try PtyTapReplay(records: records).replay()
    print(report.text)
    XCTAssertEqual(report.replayed?.reading, .ours)
    XCTAssertNil(report.firstDifference)
    let cell = try XCTUnwrap(report.cells.first { $0.row == 32 && $0.column == 4 })
    XCTAssertEqual(cell.character, "m")
    XCTAssertTrue(cell.style.contains(.dim))
    XCTAssertEqual(cell.described, "'m'(U+006D)[dim fg=ansi(8)]")
  }

  /// ⟲ Blocker 4's live miss, replayed: pane A drawn at 119 columns, then narrowed to 58x40. The replay reads
  /// the rows as the App now does — up to the width — so the box holds the line; every box row shows its
  /// stored 119 cells and the stale rule past the edge. Read whole (as 3bad5b37 did), the comparison points at
  /// the first stale cell after the line's first row.
  func testANarrowedPaneShowsItsOldCellsAndReadsOurs() throws {
    let (records, line) = try syntheticTap(narrowedFrom: 119)
    let report = try PtyTapReplay(records: records).replay()
    print(report.text)
    XCTAssertEqual(report.replayed?.reading, .ours)
    XCTAssertNil(report.firstDifference)
    XCTAssertEqual(report.columns, 58)
    XCTAssertEqual(report.stored[32]?.length, 119)
    XCTAssertTrue(report.stored[32]?.pastTheEdge.hasPrefix("────") == true)
    XCTAssertTrue(report.text.contains("stored 119 cells, width 58; past the edge (not read): ────"))
    let rows = report.screen.rows.enumerated().map { index, row in
      index >= 32 && index <= 36 ? row + String(repeating: " ", count: max(0, 58 - row.count)) + String(repeating: "─", count: 61) : row
    }
    let whole = PaneScreen(
      rows: rows, cursorRow: report.screen.cursorRow, cursorColumn: report.screen.cursorColumn, isCursorVisible: true,
      isAlternateScreen: true)
    let pointed = try XCTUnwrap(PtyTapReplay.firstDifference(in: whole, box: 32...36, from: line, cells: []))
    XCTAssertTrue(pointed.hasPrefix("character 36 of the line, row 32 column 58: got '─'"), pointed)
  }

  /// ⟲ The tap's own file round trip: what `PtyTap` writes, `PtyTap.read` reads back, and the replay
  /// gives the same report from it.
  func testATapWrittenToAFileReplaysTheSame() throws {
    let (records, _) = try syntheticTap(extra: [redraw("X", sgr: "2")])
    let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("pty-tap-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let tap = PtyTap()
    for record in records { tap.record(record) }
    try tap.open(at: folder.appendingPathComponent("agent-1.tap"))
    tap.close()
    let read = try PtyTap.read(folder.appendingPathComponent("agent-1.tap"))
    XCTAssertEqual(read, records)
    XCTAssertEqual(try PtyTapReplay(records: read).replay().text, try PtyTapReplay(records: records).replay().text)
  }

  /// Replays the live tap `PTY_TAP` names, at the look `PTY_TAP_LOOK` names (a record's `n`), else at the
  /// last look before its first hold, and prints the report. Skipped without `PTY_TAP`.
  func testReplayTheNamedTap() throws {
    let environment = ProcessInfo.processInfo.environment
    guard let path = environment["PTY_TAP"] else { throw XCTSkip("PTY_TAP is not set") }
    let records = try PtyTap.read(URL(fileURLWithPath: path))
    let look = environment["PTY_TAP_LOOK"].flatMap { UInt64($0) }
    let report = try PtyTapReplay(records: records).replay(at: look)
    print("\n######## PTY tap replay: \(path)\n\(report.text)\n########")
  }
}
