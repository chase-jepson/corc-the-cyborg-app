import AgentSignalsCore
import Foundation
import SwiftTerm
import TerminalTheming
import XCTest

/// lane-paste against SwiftTerm itself. Claude Code 2.1.296's own output, from lane-paste's zero-spend
/// captures (AgentSignalsCore's `Fixtures/claude/lp-paste-echo-2.1.296/*.pty`: a logged-out CLI, one launch
/// per capture, CommandOS's two pastes and no Enter; review-paste's captures among them), replays into a
/// SwiftTerm terminal of each size. At
/// each captured moment — the box before the write, the line pasted, the body pasted — the rows and the cursor, read
/// as the App reads its view (`TerminalViewStore.screen(of:)`), match the screens AgentSignalsCore's guards
/// are tested on (`claude/lp-paste-echo-screens-2.1.296.txt`), and the real rule (`ScreenEcho.read`) reads
/// SwiftTerm's own screen: the whole placeholder at 58 columns, where the byte stream has `[P` `sted`.
final class ClaudePasteEchoScreenTests: XCTestCase {
  private struct Points: Decodable {
    struct Capture: Decodable {
      struct Point: Decodable {
        let screen: String
        let offset: Int
      }

      let capture: String
      let columns: Int
      let rows: Int
      let points: [Point]
      /// The capture's own id and sender, when they are not the fixture's.
      let id: String?
      let sender: String?
    }

    let id: String
    let nonce: String
    let sender: String
    let body: String
    let captures: [Capture]
  }

  private struct Expected {
    var rows: [String] = []
    var cursorRow = 0
    var cursorColumn = 0
  }

  private static let fixtures = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // SwiftTermContractTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // SwiftTermContract
    .deletingLastPathComponent()  // Packages
    .appendingPathComponent("AgentSignalsCore/Tests/AgentSignalsCoreTests/Fixtures/claude")

  /// The fixture's screens: every row as `NN|text` (trailing spaces trimmed) and a 1-based `cursor:` line.
  private static func expectedScreens() throws -> [String: Expected] {
    let path = fixtures.appendingPathComponent("lp-paste-echo-screens-2.1.296.txt")
    var screens: [String: Expected] = [:]
    var name: String?
    for row in try String(contentsOf: path, encoding: .utf8).components(separatedBy: "\n") {
      if row.hasPrefix("===== ") {
        name = String(row.dropFirst(6).prefix { $0 != ":" })
        screens[name ?? ""] = Expected()
      } else if let current = name, row.hasPrefix("cursor: ") {
        for pair in row.dropFirst(8).split(separator: " ") {
          let parts = pair.split(separator: "=", maxSplits: 1)
          guard parts.count == 2, let value = Int(parts[1]) else { continue }
          if parts[0] == "row" { screens[current]?.cursorRow = value - 1 }
          if parts[0] == "col" { screens[current]?.cursorColumn = value - 1 }
        }
        name = nil
      } else if let current = name, row.count >= 3, row.dropFirst(2).first == "|" {
        screens[current]?.rows.append(String(row.dropFirst(3)))
      }
    }
    return screens
  }

  /// ⟲ Every capture, moment by moment: SwiftTerm shows the fixture's rows and puts the cursor where the
  /// fixture says — at Claude's caret. Claude 2.1.296 draws on the alternate screen: the rows are its live
  /// screen, never scrollback, wherever the owner scrolled.
  func testClaudeOutputReadsThroughSwiftTermAsCaptured() throws {
    let folder = Self.fixtures.appendingPathComponent("lp-paste-echo-2.1.296")
    let points = try JSONDecoder().decode(Points.self, from: Data(contentsOf: folder.appendingPathComponent("points.json")))
    let expected = try Self.expectedScreens()
    XCTAssertEqual(points.captures.count, 22)
    XCTAssertEqual(Set(points.captures.flatMap { $0.points.map(\.screen) }), Set(expected.keys))
    for capture in points.captures {
      let bytes = [UInt8](try Data(contentsOf: folder.appendingPathComponent("\(capture.capture).pty")))
      let screen = HeadlessClaudeScreen(columns: capture.columns, rows: capture.rows)
      var fed = 0
      for point in capture.points {
        screen.feed(bytes[fed..<point.offset])
        fed = point.offset
        let read = screen.paneScreen()
        let want = try XCTUnwrap(expected[point.screen], point.screen)
        XCTAssertEqual(read.rows, want.rows, point.screen)
        XCTAssertEqual(read.cursorRow, want.cursorRow, point.screen)
        XCTAssertEqual(read.cursorColumn, want.cursorColumn, point.screen)
        XCTAssertTrue(read.isAlternateScreen, point.screen)
        XCTAssertFalse(read.isRedrawing, point.screen)
      }
      XCTAssertEqual(fed, bytes.count, capture.capture)
    }
  }

  /// What the real rule says of one screen: the box as a look before a write, then the line, the whole
  /// write, and the whole write for Deliver Now (which takes the text before it).
  private typealias Readings = (before: ScreenEcho.Before, line: ScreenEcho.Reading, whole: ScreenEcho.Reading, deliverNow: ScreenEcho.Reading)
  /// A delivery's three moments: `before`, `line`, `whole`.
  private typealias Delivery = [String: Readings]

  private static func delivery(_ before: Readings, _ line: Readings, _ whole: Readings) -> Delivery {
    ["before": before, "line": line, "whole": whole]
  }

  /// Every capture's deliveries: `""` for a capture of one delivery.
  private static let expected: [String: [String: Delivery]] = {
    let empty: Readings = (.empty, .notShown, .notShown, .notShown)
    let held: Readings = (.notEmpty, .notShown, .notShown, .notShown)
    // The whole write fits Claude's box.
    let fits = delivery(empty, (.notEmpty, .ours, .lineOnly, .lineOnly), (.notEmpty, .notOnlyOurs, .ours, .ours))
    // After text the owner left before it: more than the write, but Deliver Now takes that text with it.
    let afterText = delivery(
      held, (.notEmpty, .notOnlyOurs, .notOnlyOurs, .lineOnly), (.notEmpty, .notOnlyOurs, .notOnlyOurs, .ours))
    // With the owner's text after or under it: more than the write, for Deliver Now too.
    let withTextAfter = delivery(
      held, (.notEmpty, .notOnlyOurs, .notOnlyOurs, .notOnlyOurs), (.notEmpty, .notOnlyOurs, .notOnlyOurs, .notOnlyOurs))
    func cutOff(_ columns: Int, _ rows: Int, lineFits: Bool, before: Readings) -> Delivery {
      let part = ScreenEcho.Reading.notWhole(columns: columns, rows: rows)
      let line: Readings = lineFits ? (.notEmpty, .ours, .lineOnly, .lineOnly) : (.notEmpty, part, part, part)
      return delivery(before, line, (.notEmpty, .notShown, part, part))
    }
    var table: [String: [String: Delivery]] = [:]
    for name in ["w115x40", "w80x40", "w80x18", "w58x40", "w58x22", "w56x40", "w40x40", "w30x40", "long-w58x24"] {
      table[name] = ["": fits]
    }
    // A 2x2 cell: the line fits Claude's capped box; the line and the placeholder do not.
    table["w58x20"] = ["": cutOff(58, 20, lineFits: true, before: empty)]
    table["w40x12"] = ["": cutOff(40, 12, lineFits: false, before: empty)]
    table["w20x40"] = ["": cutOff(20, 40, lineFits: false, before: empty)]
    // Nine rows: Claude's frame is clipped, the box has no rule under it.
    let unseen: Readings = (.notSeen, .notShown, .notShown, .notShown)
    table["w58x9"] = ["": delivery(empty, unseen, unseen)]
    table["draft-w56x40"] = ["": afterText]
    table["other-paste-w56x40"] = ["": afterText]
    let cell = ScreenEcho.Reading.notWhole(columns: 58, rows: 20)
    table["leftover-w58x20"] = [
      "left": cutOff(58, 20, lineFits: true, before: empty),
      "new": cutOff(58, 20, lineFits: false, before: held),
      "draft": delivery(held, (.notEmpty, .notOnlyOurs, .notOnlyOurs, .lineOnly), (.notEmpty, .notShown, cell, cell)),
    ]
    table["leftover-w80x20"] = ["left": fits, "new": afterText, "draft": afterText]
    let shell: Readings = (.notEmpty, .otherMode, .otherMode, .otherMode)
    table["box-cases-w80x40"] = [
      "below": withTextAfter, "bullet": afterText, "after": withTextAfter, "bang": delivery(shell, shell, shell),
    ]
    // A named session: the box under a top rule that holds the name.
    table["named-w80x40"] = ["named": fits]
    // A draft that scrolled out of Claude's capped box: to the eye a clean delivery; only the look before tells.
    table["hidden-draft-w115x16"] = ["hidden": delivery(held, (.notEmpty, .ours, .lineOnly, .lineOnly), (.notEmpty, .notOnlyOurs, .ours, .ours))]
    // The rotation's one-line writes: not judged by the screen rule (replayed for their rows only).
    table["rotation-w58x20"] = [:]
    table["rotation-w80x20"] = [:]
    return table
  }()

  /// ⟲ Real bytes, the real terminal model, the real rule: each capture replays into SwiftTerm, and
  /// `ScreenEcho` on SwiftTerm's own screen says what the capture showed, moment by moment — ours wherever
  /// the whole write fits Claude's box (115x40 down to 30x40, 80x18, 58x22, the longest preface at 58x24);
  /// not whole where the box is capped below the write; not only ours after a draft, a leftover, a mark the
  /// owner typed, or over the owner's text under or after the caret; another mode for shell mode.
  func testTheRealRuleReadsEveryCaptureThroughSwiftTerm() throws {
    let folder = Self.fixtures.appendingPathComponent("lp-paste-echo-2.1.296")
    let points = try JSONDecoder().decode(Points.self, from: Data(contentsOf: folder.appendingPathComponent("points.json")))
    let body = try LegacyWords.framing(try PromptSanitizer.sanitizeBody(points.body).get(), nonce: points.nonce).get()
    let write = { (id: String?, sender: String?) in
      try PromptInjection.make(
        line: try capturedPreface(id: id ?? points.id, sender: sender ?? points.sender), body: body).get()
    }
    XCTAssertEqual(Set(points.captures.map(\.capture)), Set(Self.expected.keys))
    var checked = 0
    for capture in points.captures {
      let bytes = [UInt8](try Data(contentsOf: folder.appendingPathComponent("\(capture.capture).pty")))
      let screen = HeadlessClaudeScreen(columns: capture.columns, rows: capture.rows)
      let deliveries = try XCTUnwrap(Self.expected[capture.capture], capture.capture)
      var fed = 0
      for point in capture.points {
        screen.feed(bytes[fed..<point.offset])
        fed = point.offset
        // `w58x40-whole`, or `leftover-w58x20-new-whole`; a point between deliveries (`cleared`) is only fed.
        let parts = point.screen.dropFirst(capture.capture.count + 1).split(separator: "-").map(String.init)
        let delivery = parts.count == 2 ? parts[0] : ""
        guard let moment = parts.last, let want = deliveries[delivery]?[moment] else { continue }
        let injection = try write(delivery == "left" ? "1111222233334444" : capture.id, capture.sender)
        let read = screen.paneScreen()
        XCTAssertEqual(ScreenEcho.before(on: read), want.before, "\(point.screen) before")
        XCTAssertEqual(ScreenEcho.read(.line, of: injection, on: read, takesTextBefore: false), want.line, "\(point.screen) line")
        XCTAssertEqual(ScreenEcho.read(.whole, of: injection, on: read, takesTextBefore: false), want.whole, "\(point.screen) whole")
        XCTAssertEqual(
          ScreenEcho.read(.whole, of: injection, on: read, takesTextBefore: true), want.deliverNow, "\(point.screen) Deliver Now")
        checked += 1
      }
    }
    XCTAssertEqual(checked, 3 * (15 + 3 + 3 + 4 + 1 + 1))
  }

  /// ⟲ The headed failure's pane (the wrap of 57 to 59 columns): the view shows the whole placeholder over
  /// two rows, the caret right after it.
  func testTheViewShowsTheWholePlaceholderAtTheQAWidth() throws {
    let folder = Self.fixtures.appendingPathComponent("lp-paste-echo-2.1.296")
    let screen = HeadlessClaudeScreen(columns: 58, rows: 40)
    screen.feed([UInt8](try Data(contentsOf: folder.appendingPathComponent("w58x40.pty")))[...])
    let read = screen.paneScreen()
    XCTAssertEqual(read.rows[35], "  when done, call ack_message A1B2C3D4E5F60718.[Pasted")
    XCTAssertEqual(read.rows[36], "  text #1 +3 lines]")
    XCTAssertEqual(read.cursorRow, 36)
    XCTAssertEqual(read.cursorColumn, read.rows[36].count)
  }
}

/// A pane's terminal as the App holds it, with no view: SwiftTerm's engine, and the cursor tracker fed the
/// same bytes in the same order (`PaneTerminalCoordinator.feed`).
final class HeadlessClaudeScreen: TerminalDelegate {
  private var terminal: Terminal!
  private var tracker = CursorVisibilityTracker()

  init(columns: Int, rows: Int) {
    terminal = Terminal(delegate: self, options: TerminalOptions(cols: columns, rows: rows))
  }

  func feed(_ bytes: ArraySlice<UInt8>) {
    terminal.feed(buffer: bytes)
    tracker = tracker.feeding(bytes)
  }

  /// The screen as `TerminalViewStore.screen(of:)` reads it.
  func paneScreen() -> PaneScreen {
    let rows = TerminalScreenRows.rows(of: terminal)
    let cursor = terminal.getCursorLocation()
    return PaneScreen(
      rows: rows, cursorRow: cursor.y, cursorColumn: cursor.x, isCursorVisible: tracker.isCursorVisible,
      isAlternateScreen: terminal.isCurrentBufferAlternate, isRedrawing: terminal.synchronizedOutputActive)
  }

  func send(source: Terminal, data: ArraySlice<UInt8>) {}
}
