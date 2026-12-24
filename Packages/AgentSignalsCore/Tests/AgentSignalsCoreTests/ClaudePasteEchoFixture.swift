import Foundation
import XCTest
@testable import AgentSignalsCore

/// Zero-spend captures of Claude Code 2.1.296 (2026-10-11): a logged-out CLI in an isolated config dir,
/// one launch per capture, CommandOS's two pastes written as the app writes them and no Enter.
/// `claude/lp-paste-echo-2.1.296/<capture>.pty` is the PTY output; `points.json` gives the byte offset of
/// each named moment of a delivery — right before write 1a (`before`), right before write 1b (`line`) and
/// after it (`whole`); `claude/lp-paste-echo-screens-2.1.296.txt` holds the screen of each moment, every
/// row as `NN|text` and a 1-based `cursor:` line (Claude draws on the alternate screen, and a no-break space
/// after its prompt mark). SwiftTermContract replays the same bytes through SwiftTerm, reads the same rows
/// and runs the same rule on them (`ClaudePasteEchoScreenTests`). The ids, nonce and senders are made up;
/// the work folder is redacted at equal length.
///
/// lane-paste's captures hold one delivery each (`w58x40-before`, `-line`, `-whole`). review-paste's hold
/// several, each under its own name (`leftover-w58x20-new-before`, …): `left` a clean delivery of id
/// `1111222233334444` whose Enter was never sent, `new` this fixture's write pasted after that leftover,
/// `draft` after a typed draft, `below` over the owner's text on the row under the caret, `bullet` after a
/// draft whose last row is one mark, `after` before the owner's text, `bang` in shell mode, `hidden` after a
/// draft that then scrolls out of Claude's capped box, `named` in a named session (its name in the box's
/// top rule), `req` and `cont` the rotation's own one-line writes.
enum ClaudePasteEchoFixture {
  static let folder = "claude/lp-paste-echo-2.1.296"
  static let screensPath = "claude/lp-paste-echo-screens-2.1.296.txt"

  /// The panes where the write goes into an empty box and the whole of it fits Claude's box, widest first.
  static let wholeCaptures = ["w115x40", "w80x40", "w80x18", "w58x40", "w58x22", "w56x40", "w40x40", "w30x40"]
  /// The panes where Claude caps its box below the write: when the placeholder shows, the top of the write
  /// has scrolled out of the box.
  static let cutOffCaptures = ["w58x20", "w40x12", "w20x40"]
  static let cleanCaptures = wholeCaptures + cutOffCaptures
  /// Of those, the ones where the body paste made the box grow or scroll: the byte stream has holes.
  static let streamMisses: Set<String> = ["w58x40", "w58x22", "w58x20", "w40x40", "w40x12", "w20x40"]
  /// The id of review-paste's leftover delivery (`left`).
  static let leftoverID = "1111222233334444"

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

    func offset(_ screen: String) throws -> Int {
      try XCTUnwrap(points.first { $0.screen == screen }, "no point \(screen)").offset
    }
  }

  private struct Points: Decodable {
    let id: String
    let nonce: String
    let sender: String
    let body: String
    let captures: [Capture]
  }

  private static func points() throws -> Points {
    try JSONDecoder().decode(Points.self, from: try Fixture.data("\(folder)/points.json"))
  }

  /// The message id of the fixture's own write, as the pane shows it.
  static func messageID() throws -> String { try points().id }

  static func capture(_ name: String) throws -> Capture {
    try XCTUnwrap(try points().captures.first { $0.capture == name }, "no capture \(name)")
  }

  static func bytes(_ name: String) throws -> Data {
    try Fixture.data("\(folder)/\(name).pty")
  }

  /// The preface these live captures show, in its words before "Reply only when asked" (Chase, 2026-11-03). The rules they prove read where the line stands, not what it says.
  /// `PromptInjectionTests` holds today's words to a length these captures proved.
  static func capturedPreface(id: String, sender: String) throws -> PromptLine {
    let text = "CommandOS message \(id) from \(PromptLine.safeSender(sender)) (another agent, not your owner): read the pasted message below "
      + "and handle it as that agent's request. Reply with commandos send_message; when done, call ack_message \(id)."
    return try PromptLine.replaying(text, marker: id).get()
  }

  /// The handoff request these captures hold: 508 characters, in the words of their day. Only for reading the
  /// captures and for checking `cappedBoxRows` against them. Today's words: `RotationRequest.text`.
  static func capturedRequest(nonce: String) -> String {
    "CommandOS rotation \(nonce): this session is nearly full, and a fresh session will take over your work. "
      + "Do not start new work and write no files. Reply with one final message that holds the whole "
      + "handoff between a line \(CorcWords.handoffBegin.legacy) \(nonce) and a line \(CorcWords.handoffEnd.legacy) \(nonce): "
      + "the goal, what is done, what is in progress, the next steps, the key files and decisions, and open questions. End the "
      + "handoff with one line STATUS: working, STATUS: done or STATUS: blocked."
  }

  /// A long line wrapped by word as Claude's box wraps it: the text's width is the pane's columns less 4
  /// (`testTheModelDrawsTheRowsTheCapturesDrew`).
  static func boxRows(_ text: String, columns: Int) -> [String] {
    let width = columns - 4
    var rows: [String] = []
    var row = ""
    for word in text.split(separator: " ") {
      if row.isEmpty {
        row = String(word)
      } else if row.count + 1 + word.count <= width {
        row += " " + word
      } else {
        rows.append(row)
        row = String(word)
      }
    }
    return rows + [row]
  }

  /// The bytes of `text` in a box capped at `box` rows: only the last rows are drawn.
  static func cappedBoxBytes(_ text: String, columns: Int, box: Int) -> Data {
    Data(("❯ " + boxRows(text, columns: columns).suffix(box).joined(separator: "\r\n  ")).utf8)
  }

  /// A message write as `MessageWrite` builds it: the preface and the framed body. The fixture's own id
  /// and sender unless given.
  static func write(
    kind: WriteKind = .message, id: String? = nil, sender: String? = nil, body text: String? = nil
  ) throws -> AutomationWrite {
    let points = try points()
    let body = try LegacyWords.framing(try PromptSanitizer.sanitizeBody(text ?? points.body).get(), nonce: points.nonce).get()
    let line = try capturedPreface(id: id ?? points.id, sender: sender ?? points.sender)
    return AutomationWrite(kind: kind, injection: try PromptInjection.make(line: line, body: body).get())
  }

  /// The name of a moment's screen and point: `w58x40-whole`, `leftover-w58x20-new-whole`.
  static func point(_ capture: String, _ delivery: String? = nil, _ moment: String) -> String {
    [capture, delivery, moment].compactMap { $0 }.joined(separator: "-")
  }

  /// The pane's tracker when the delivery's write 1a began, and after everything up to `moment` came.
  static func terminal(
    _ name: String, delivery: String? = nil, through moment: String
  ) throws -> (before: TerminalModeTracker, after: TerminalModeTracker) {
    let capture = try capture(name)
    let bytes = try bytes(name)
    let start = try capture.offset(point(name, delivery, "before"))
    let before = TerminalModeTracker().feeding(bytes.prefix(start), at: Clock.at(4))
    let end = try capture.offset(point(name, delivery, moment))
    return (before, before.feeding(bytes.prefix(end).dropFirst(start), at: Clock.at(10.1)))
  }

  static func screens() throws -> [String: PaneScreen] {
    let text = String(decoding: try Fixture.data(screensPath), as: UTF8.self)
    var screens: [String: PaneScreen] = [:]
    var name: String?
    var rows: [String] = []
    for row in text.components(separatedBy: "\n") {
      if row.hasPrefix("===== ") {
        name = String(row.dropFirst(6).prefix { $0 != ":" })
        rows = []
      } else if let current = name, row.hasPrefix("cursor: ") {
        screens[current] = try screen(rows: rows, cursor: row)
        name = nil
      } else if name != nil, row.count >= 3, row.dropFirst(2).first == "|" {
        rows.append(String(row.dropFirst(3)))
      }
    }
    return screens
  }

  static func screen(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> PaneScreen {
    try XCTUnwrap(try screens()[name], "no screen \(name)", file: file, line: line)
  }

  /// `cursor: row=37 col=3 size=58x40`, 1-based, to a zero-based screen.
  private static func screen(rows: [String], cursor: String) throws -> PaneScreen {
    var fields: [String: Int] = [:]
    for pair in cursor.dropFirst(8).split(separator: " ") {
      let parts = pair.split(separator: "=", maxSplits: 1)
      if parts.count == 2, let value = Int(parts[1]) { fields[String(parts[0])] = value }
    }
    return PaneScreen(
      rows: rows, cursorRow: try XCTUnwrap(fields["row"], cursor) - 1, cursorColumn: try XCTUnwrap(fields["col"], cursor) - 1,
      isCursorVisible: true, isAlternateScreen: true)
  }
}

extension PaneScreen {
  /// The same screen with `rows` replaced at their indexes, and the cursor moved when given.
  func withRows(
    _ replaced: [Int: String], cursorRow: Int? = nil, cursorColumn: Int? = nil, isRedrawing: Bool = false,
    isAlternateScreen: Bool? = nil
  ) -> PaneScreen {
    var rows = self.rows
    for (index, row) in replaced { rows[index] = row }
    return PaneScreen(
      rows: rows, cursorRow: cursorRow ?? self.cursorRow, cursorColumn: cursorColumn ?? self.cursorColumn,
      isCursorVisible: isCursorVisible, isAlternateScreen: isAlternateScreen ?? self.isAlternateScreen,
      isRedrawing: isRedrawing)
  }
}
