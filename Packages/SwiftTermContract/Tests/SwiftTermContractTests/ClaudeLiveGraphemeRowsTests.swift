import AgentSignalsCore
import Foundation
import SwiftTerm
import TerminalTheming
import XCTest

/// V1r (lane-graph) against SwiftTerm itself. Claude Code 2.1.303's own output, from lane-graph's zero-spend captures
/// behind a LIVE headless SwiftTerm 1.18.0 that answered Claude's queries as a CommandOS pane does
/// (`Fixtures/claude-2-1-303-graphemes/*.pty`), replays into a SwiftTerm terminal and is read as the App reads its view
/// (`TerminalViewStore.screen(of:)`). SwiftTerm keeps a character that is more than one BMP scalar in its grapheme
/// table, and `TerminalScreenRows` reads it from there, as the view draws it:
/// - the owner's drafts, typed raw (🚀, ❤️ with its selector, 👩‍💻 with its joiner, ✅, 中文, é, a mix), each read in
///   the box as Claude drew it, with the caret at the end and clicked before the draft;
/// - the rocket draft with the caret clicked before it, then CommandOS's message write: the box is never `empty`
///   and the write never reads as ours. On `main` 4db72563 it read `empty`, then `ours` with the draft after the write,
///   and the Enter sent the draft with the message (Claude took the prompt with `🚀` at its end);
/// - a grapheme body: Claude collapses it into its placeholder, so the write reads as on any body; after the turn
///   the transcript shows the body as sent;
/// - a lone skin tone: its own two-cell swatch after the mark (Vendor/SwiftTerm patch 0001, lane-swiftterm
///   2026-10-22). On SwiftTerm 1.18.0 unpatched it merged into the mark's no-break space and stayed there.
/// `docs/evidence/v1r-claude-message-graphemes-2026-10-18.md`.
final class ClaudeLiveGraphemeRowsTests: XCTestCase {
  private struct Points: Decodable {
    struct Capture: Decodable {
      struct Point: Decodable {
        let screen: String
        let offset: Int
        let cursor: [Int]
      }

      let capture: String
      let columns: Int
      let rows: Int
      let points: [Point]
    }

    let id: String
    let nonce: String
    let sender: String
    let rawBody: String
    let drafts: [String: String]
    let blankDrafts: [String: String]
    let captures: [Capture]
  }

  /// The message write's readings at one look: the box before a write, the line, the whole write, Deliver Now.
  private struct Readings: Equatable {
    let before: ScreenEcho.Before
    let line: ScreenEcho.Reading
    let whole: ScreenEcho.Reading
    let deliverNow: ScreenEcho.Reading
  }

  /// Claude's prompt mark and the no-break space after it: an empty box's row.
  private static let mark = "❯\u{A0}"

  private static func box(_ before: ScreenEcho.Before) -> Readings {
    Readings(before: before, line: .notShown, whole: .notShown, deliverNow: .notShown)
  }

  /// Every look but the drafts' (`draftLooks`), by look name.
  private static let expected: [String: Readings] = [
    "g7-before-1a": box(.empty),
    "g7-before-1b": Readings(before: .notEmpty, line: .ours, whole: .lineOnly, deliverNow: .lineOnly),
    "g7-after-1b": Readings(before: .notEmpty, line: .notOnlyOurs, whole: .ours, deliverNow: .ours),
    "g7-after-turn": box(.empty),
    "gd-idle": box(.empty),
    "gdw-idle": box(.empty),
    "gdw-typed": box(.notEmpty),
    // On main: empty, then the line and the whole write `ours`, the draft after them read as blanks.
    "gdw-before-1a": box(.notEmpty),
    "gdw-before-1b": Readings(before: .notEmpty, line: .notOnlyOurs, whole: .notOnlyOurs, deliverNow: .notOnlyOurs),
    "gdw-after-1b": Readings(before: .notEmpty, line: .notOnlyOurs, whole: .notOnlyOurs, deliverNow: .notOnlyOurs),
    "gdw-after-turn": box(.empty),
    // Deliver Now's shape: the write after the owner's draft is ours only for Deliver Now, read either way.
    "gdn-idle": box(.empty),
    "gdn-before-1a": box(.notEmpty),
    "gdn-before-1b": Readings(before: .notEmpty, line: .notOnlyOurs, whole: .notOnlyOurs, deliverNow: .lineOnly),
    "gdn-after-1b": Readings(before: .notEmpty, line: .notOnlyOurs, whole: .notOnlyOurs, deliverNow: .ours),
  ]

  private static func fixture(_ name: String) throws -> Data {
    let root = try XCTUnwrap(Bundle.module.resourceURL)
    return try Data(
      contentsOf: root.appendingPathComponent("Fixtures").appendingPathComponent("claude-2-1-303-graphemes")
        .appendingPathComponent(name))
  }

  private static func points() throws -> Points {
    try JSONDecoder().decode(Points.self, from: try fixture("points.json"))
  }

  /// The write CommandOS made for the captured body (`MessageWrite.make`'s chain).
  private static func write(_ points: Points) throws -> PromptInjection {
    let body = try LegacyWords.framing(try PromptSanitizer.sanitizeBody(points.rawBody).get(), nonce: points.nonce).get()
    return try PromptInjection.make(
      line: try capturedPreface(id: points.id, sender: points.sender), body: body
    ).get()
  }

  /// Each look of `capture`, the terminal fed Claude's output up to it; the screen as the App reads it.
  private func eachLook(
    of capture: String, _ body: (Points.Capture.Point, PaneScreen, Terminal) throws -> Void
  ) throws {
    let points = try Self.points()
    let shape = try XCTUnwrap(points.captures.first { $0.capture == capture }, capture)
    let bytes = [UInt8](try Self.fixture("\(capture).pty"))
    let terminal = HeadlessClaudeTerminal(columns: shape.columns, rows: shape.rows)
    var fed = 0
    for point in shape.points {
      terminal.feed(bytes[fed..<point.offset])
      fed = point.offset
      let screen = terminal.paneScreen()
      XCTAssertEqual([screen.cursorRow, screen.cursorColumn], point.cursor, "\(capture) \(point.screen)")
      XCTAssertTrue(screen.isAlternateScreen, "\(capture) \(point.screen)")
      try body(point, screen, terminal.terminal)
    }
    XCTAssertEqual(fed, bytes.count, capture)
  }

  private func readings(of write: PromptInjection, on screen: PaneScreen) -> Readings {
    Readings(
      before: ScreenEcho.before(on: screen),
      line: ScreenEcho.read(.line, of: write, on: screen, takesTextBefore: false),
      whole: ScreenEcho.read(.whole, of: write, on: screen, takesTextBefore: false),
      deliverNow: ScreenEcho.read(.whole, of: write, on: screen, takesTextBefore: true))
  }

  /// ⟲ The owner's drafts: each reads in the box as Claude drew it (é as Claude's precomposed one), typed and with
  /// the caret clicked before it, and the box is never `empty` until the draft is erased. On main the rocket, heart
  /// and coder drafts read as blanks, and with the caret clicked before them the box read `empty`.
  func testTheOwnersDraftsReadAsClaudeDrewThem() throws {
    let points = try Self.points()
    let write = try Self.write(points)
    var drafts = 0
    try eachLook(of: "gd-80") { point, screen, _ in
      let name = point.screen
      guard name != "gd-idle" else {
        XCTAssertEqual(readings(of: write, on: screen), Self.box(.empty), name)
        return
      }
      let parts = name.dropFirst("gd-".count).split(separator: "-")
      let step = String(try XCTUnwrap(parts.last, name))
      let draft = try XCTUnwrap(points.drafts[parts.dropLast().joined(separator: "-")], name)
      let boxRow = screen.cursorRow
      switch step {
      case "typed", "clicked":
        XCTAssertEqual(screen.rows[boxRow], "\(Self.mark)\(draft)", "\(name): the box row")
        if step == "clicked" { XCTAssertEqual(screen.cursorColumn, 2, "\(name): the caret before the draft") }
        XCTAssertEqual(readings(of: write, on: screen), Self.box(.notEmpty), name)
        XCTAssertEqual(ClaudeBoxLook(on: screen, at: Date()).box, .notEmpty, "\(name) box look")
        drafts += 1
      case "erased":
        XCTAssertEqual(screen.rows[boxRow], Self.mark, name)
        XCTAssertEqual(readings(of: write, on: screen), Self.box(.empty), name)
      default:
        XCTFail("unknown look \(name)")
      }
    }
    XCTAssertEqual(drafts, 7 * 2)
  }

  /// ⟲ The rocket draft, the caret clicked before it, then the message write and Enter: the box is never `empty`
  /// before the write and the write never reads as ours with the draft after it. On main the box read `empty` (a
  /// message stands on that look once the owner's keys were text alone), the line and the whole write read `ours`,
  /// and Claude took the message with the draft at its end: the transcript shows `🚀` on its own row.
  func testAMessageWriteWithTheOwnersDraftAfterItNeverReadsAsOurs() throws {
    let points = try Self.points()
    let write = try Self.write(points)
    var looks = 0
    try eachLook(of: "gdw-80") { point, screen, _ in
      let want = try XCTUnwrap(Self.expected[point.screen], point.screen)
      XCTAssertEqual(readings(of: write, on: screen), want, point.screen)
      XCTAssertEqual(ClaudeBoxLook(on: screen, at: Date()).box, want.before, "\(point.screen) box look")
      if point.screen == "gdw-before-1a" { XCTAssertEqual(screen.rows[screen.cursorRow], "\(Self.mark)\u{1F680}") }
      if point.screen == "gdw-after-1b" {
        XCTAssertTrue(screen.rows[screen.cursorRow].hasSuffix("lines]\u{1F680}"), screen.rows[screen.cursorRow])
      }
      if point.screen == "gdw-after-turn" { XCTAssertTrue(screen.rows.contains("  \u{1F680}"), "the draft went in") }
      looks += 1
    }
    XCTAssertEqual(looks, 6)
  }

  /// ⟲ A grapheme body: Claude collapses it into its placeholder, so the write reads as on any body (the box holds
  /// only CommandOS's line and the placeholder); after the turn the transcript rows read the body as sent. On main
  /// those rows read 🚀, 👩, 💻 and é as blanks.
  func testAGraphemeBodyIsCollapsedThenReadsAsSent() throws {
    let points = try Self.points()
    let write = try Self.write(points)
    let sent = try PromptSanitizer.sanitizeBody(points.rawBody).get().text.split(separator: "\n").map { "  \($0)" }
    var looks = 0
    try eachLook(of: "g7-80") { point, screen, _ in
      XCTAssertEqual(readings(of: write, on: screen), try XCTUnwrap(Self.expected[point.screen]), point.screen)
      if point.screen == "g7-after-turn" {
        for line in sent { XCTAssertTrue(screen.rows.contains(line), "\(line) not in \(screen.rows)") }
      }
      looks += 1
    }
    XCTAssertEqual(looks, 4)
  }

  /// ⟲ Deliver Now's shape: the mixed draft, then the message write after it. The draft reads as Claude drew it, and
  /// the write is ours only for Deliver Now, which takes the text before it.
  func testDeliverNowAfterAGraphemeDraft() throws {
    let points = try Self.points()
    let write = try Self.write(points)
    let draft = try XCTUnwrap(points.drafts["mix"])
    var looks = 0
    try eachLook(of: "gdn-80") { point, screen, _ in
      XCTAssertEqual(readings(of: write, on: screen), try XCTUnwrap(Self.expected[point.screen]), point.screen)
      if point.screen == "gdn-before-1a" { XCTAssertEqual(screen.rows[screen.cursorRow], "\(Self.mark)\(draft)") }
      looks += 1
    }
    XCTAssertEqual(looks, 4)
  }

  // MARK: Blank and combining-only drafts (review-graph SHOULD-1)

  /// gx: the box before a write, by draft and step. Claude draws nothing for a zero-width space or a lone combining
  /// mark, and plain spaces trim with the row: those read as an empty box (whitespace or nothing on screen). The
  /// skin tone is its own swatch after the mark (patch 0001): `notEmpty` while shown, `empty` once erased. On SwiftTerm
  /// 1.18.0 unpatched it merged into the mark's no-break space and stayed there after the erase (fail closed).
  private static let blankDraftBox: [String: [ScreenEcho.Before]] = [
    "nbsp": [.notEmpty, .notEmpty, .empty], "ogham": [.notEmpty, .notEmpty, .empty],
    "ideo": [.notEmpty, .notEmpty, .empty], "spaces": [.notEmpty, .empty, .empty], "zwsp": [.empty, .empty, .empty],
    "acute": [.empty, .empty, .empty], "tone": [.notEmpty, .notEmpty, .empty],
  ]

  /// ⟲ Each blank or combining-only draft, typed, clicked before and erased: the box reads empty only when its row is
  /// exactly Claude's empty one and the caret stands right after the mark. On 44804516 (the flattened text) typed
  /// no-break spaces and U+1680 read empty with the caret at their end, and the skin tone read empty clicked before and
  /// erased: unpatched SwiftTerm merged it into the no-break space in column 1, each time Claude drew it. The tone's
  /// looks are read cell by cell too: the row's text cannot tell, `"❯\u{A0}🏽".count` is 2 either way.
  func testABlankOrCombiningOnlyDraftIsNeverAnEmptyBox() throws {
    let points = try Self.points()
    let steps = ["typed", "clicked", "erased"]
    var looks = 0
    try eachLook(of: "gx-80") { point, screen, terminal in
      let name = point.screen
      guard name != "gx-idle" else {
        XCTAssertEqual(screen.rows[screen.cursorRow], Self.mark, name)
        XCTAssertEqual(ScreenEcho.before(on: screen), .empty, name)
        return
      }
      let parts = name.dropFirst("gx-".count).split(separator: "-").map(String.init)
      let draft = try XCTUnwrap(parts.first, name)
      let step = try XCTUnwrap(steps.firstIndex(of: parts.last ?? ""), name)
      XCTAssertNotNil(points.blankDrafts[draft], name)
      let want = try XCTUnwrap(Self.blankDraftBox[draft], name)[step]
      XCTAssertEqual(ScreenEcho.before(on: screen), want, name)
      XCTAssertEqual(ClaudeBoxLook(on: screen, at: Date()).box, want, "\(name) box look")
      if draft == "tone" {
        let line = try XCTUnwrap(terminal.getLine(row: screen.cursorRow), name)
        XCTAssertEqual(terminal.getCharacter(for: line[1]), "\u{A0}", "\(name): the mark's no-break space stays itself")
        let shown = step < 2
        XCTAssertEqual(terminal.getCharacter(for: line[2]) == "\u{1F3FD}", shown, "\(name): the tone in column 2")
        if shown { XCTAssertEqual(line[2].width, 2, "\(name): the tone is two cells wide") }
      }
      looks += 1
    }
    XCTAssertEqual(looks, 7 * 3)
  }

  /// gxw: each look of the write after a skin tone clicked before, and after U+1680 with the caret at its end.
  private static let expectedAfterBlankDraft: [String: [String: Readings]] = [
    "gxw-tone-80": [
      "gxw-idle": box(.empty), "gxw-typed": box(.notEmpty),
      // On 44804516: empty, and Claude took the message with the skin tone at its end.
      "gxw-before-1a": box(.notEmpty), "gxw-before-1b": box(.notEmpty),
      "gxw-after-1b": Readings(before: .notEmpty, line: .notOnlyOurs, whole: .notOnlyOurs, deliverNow: .notOnlyOurs),
      "gxw-after-turn": box(.empty),
    ],
    "gxw-ogham-80": [
      // On 44804516: empty with the caret at the draft's end, and Claude took the message with U+1680 before it.
      "gxw-idle": box(.empty), "gxw-typed": box(.notEmpty), "gxw-before-1a": box(.notEmpty),
      "gxw-before-1b": Readings(before: .notEmpty, line: .notOnlyOurs, whole: .notOnlyOurs, deliverNow: .lineOnly),
      "gxw-after-1b": Readings(before: .notEmpty, line: .notOnlyOurs, whole: .notOnlyOurs, deliverNow: .ours),
      "gxw-after-turn": box(.empty),
    ],
  ]

  /// ⟲ A message write after a skin tone clicked before it, and after U+1680 with the caret at its end: the box is
  /// never empty before it, so the write waits for the owner; forced, it never reads as ours (Deliver Now takes the
  /// text before it). After the turn Claude redraws the box, and it reads empty again. The tone never merges into the
  /// mark's no-break space, and the transcript's row of the sent tone holds nothing after it: on SwiftTerm 1.18.0
  /// unpatched the cursor stood two columns short of Claude's, and that row kept a stale `e.` past Claude's padding.
  func testAMessageWriteAfterABlankOrCombiningDraftWaits() throws {
    let points = try Self.points()
    let write = try Self.write(points)
    for (capture, expected) in Self.expectedAfterBlankDraft {
      var looks = 0
      try eachLook(of: capture) { point, screen, terminal in
        let name = "\(capture) \(point.screen)"
        let want = try XCTUnwrap(expected[point.screen], name)
        XCTAssertEqual(readings(of: write, on: screen), want, name)
        XCTAssertEqual(ClaudeBoxLook(on: screen, at: Date()).box, want.before, "\(name) box look")
        for row in screen.rows.indices where screen.rows[row].unicodeScalars.starts(with: Self.mark.unicodeScalars) {
          let line = try XCTUnwrap(terminal.getLine(row: row), name)
          XCTAssertEqual(terminal.getCharacter(for: line[1]), "\u{A0}", "\(name) row \(row): the mark's no-break space")
        }
        if capture == "gxw-tone-80", point.screen == "gxw-after-turn" {
          XCTAssertTrue(screen.rows.contains("  \u{1F3FD}"), "the sent tone's row: \(screen.rows)")
        }
        looks += 1
      }
      XCTAssertEqual(looks, 6, capture)
    }
  }
}
