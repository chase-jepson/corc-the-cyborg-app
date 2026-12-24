import AgentSignalsCore
import Foundation
import SessionAllocation
import SwiftTerm
import TerminalTheming
import XCTest

/// CX8d, finding 1 of the first real Codex rotation (docs/evidence/codex-live-cx8b-2026-11-04.md): a look at a pane's input box read just after Corc's own banner changed the pane's height.
/// SwiftTerm's local buffer has the new height at once: a shrink pops rows under the cursor, and the CLI redraws only after the PTY hears it, 0.12 s on. These replay each CLI's own bytes, resize
/// the terminal as the view does, and read as the App reads. So: a look can't read the box across a resize, a redraw gives it back, and no resize ever makes a real draft read empty.
final class LookAcrossResizeTests: XCTestCase {
  /// A pane's terminal as the App holds it, with no view, that can change size with no redraw after it.
  private final class Pane: TerminalDelegate {
    private var terminal: Terminal!
    private var tracker = CursorVisibilityTracker()

    init(columns: Int, rows: Int) {
      terminal = Terminal(delegate: self, options: TerminalOptions(cols: columns, rows: rows))
    }

    func feed(_ bytes: ArraySlice<UInt8>) {
      terminal.feed(buffer: bytes)
      tracker = tracker.feeding(bytes)
    }

    func resize(columns: Int, rows: Int) {
      terminal.resize(cols: columns, rows: rows)
    }

    /// `sizeChanged`: seconds since the view's size changed, as `TerminalViewStore` reads them.
    func screen(sizeChanged: TimeInterval? = nil) -> PaneScreen {
      let rows = TerminalScreenRows.rows(of: terminal)
      let cursor = terminal.getCursorLocation()
      let facts = sizeChanged.map { seconds in
        ViewFacts(
          columns: rows.first?.count ?? 0, rows: rows.count, ptyColumns: nil, ptyRows: nil, topVisibleRow: 0, bufferBase: 0, feed: ViewFeed().snapshot(at: 0),
          focus: .init(isFirstResponder: false, isWindowKey: false, isAppActive: false, isFocusReporting: false), secondsSinceSizeChange: seconds)
      }
      return PaneScreen(
        rows: rows, cursorRow: cursor.y, cursorColumn: cursor.x, isCursorVisible: tracker.isCursorVisible,
        isAlternateScreen: terminal.isCurrentBufferAlternate, isRedrawing: terminal.synchronizedOutputActive, view: facts)
    }

    func send(source: Terminal, data: ArraySlice<UInt8>) {}
  }

  private static let claudeFolder = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // SwiftTermContractTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // SwiftTermContract
    .deletingLastPathComponent()  // Packages
    .appendingPathComponent("AgentSignalsCore/Tests/AgentSignalsCoreTests/Fixtures/claude/rsafe-idle-2.1.300")

  private static let shrinks = [-1, -2, -3]
  private static let grows = [1, 2, 3]

  /// Codex 0.164.0, its own bytes up to a captured screen (120x40).
  private func codex(_ capture: String, upTo offset: Int) throws -> Pane {
    let root = try XCTUnwrap(Bundle.module.resourceURL).appendingPathComponent("Fixtures")
    let bytes = [UInt8](try Data(contentsOf: root.appendingPathComponent("codex-0164-\(capture).pty")))
    let pane = Pane(columns: 120, rows: 40)
    pane.feed(bytes[0..<offset])
    return pane
  }

  private func codexIdle() throws -> Pane { try codex("turns", upTo: 12446) }  // a-A-ready
  private func codexDraft() throws -> Pane { try codex("cx5-wait", upTo: 16938) }  // t-wait-draft

  /// Claude 2.1.300, its own bytes up to a captured moment after a Relaunch (80x24).
  private func claude(_ screen: String) throws -> Pane {
    let points = try JSONSerialization.jsonObject(with: Data(contentsOf: Self.claudeFolder.appendingPathComponent("points.json"))) as? [String: Any]
    let captures = try XCTUnwrap(points?["captures"] as? [[String: Any]])
    let capture = try XCTUnwrap(captures.first { $0["capture"] as? String == "resume" })
    let found = try XCTUnwrap(capture["points"] as? [[String: Any]])
    let offset = try XCTUnwrap(found.first { $0["screen"] as? String == screen }?["offset"] as? Int)
    let bytes = [UInt8](try Data(contentsOf: Self.claudeFolder.appendingPathComponent("resume.pty")))
    let pane = Pane(columns: 80, rows: 24)
    pane.feed(bytes[0..<offset])
    return pane
  }

  private func isCodexIdle(_ screen: PaneScreen) -> Bool {
    CodexScreenReader.showsIdleMainBox(screen, hasHadSubAgent: false, threadName: nil)
  }

  /// The CLI's redraw at the new height: `rows` bottom-aligned, the cursor on the same row counted from the bottom. What Codex's own redraw does (a tap of the first real rotation, read at 87 columns).
  private func redraw(_ pane: Pane, from before: PaneScreen, columns: Int, rows: Int) {
    let delta = rows - before.rows.count
    var text = "\u{1B}[2J"
    for (index, row) in before.rows.enumerated() where index + delta >= 0 && index + delta < rows {
      text += "\u{1B}[\(index + delta + 1);1H\(row)"
    }
    text += "\u{1B}[\(before.cursorRow + delta + 1);\(before.cursorColumn + 1)H"
    pane.feed(Array(text.utf8)[...])
  }

  /// ⟲ The cause, proven: Codex's idle main box reads idle at rest, and not across any resize of 1 to 3 rows, up or down. Its status row and hint row are where the reader finds them from the
  /// screen's bottom, so the rows moving under them hides the box.
  func testCodexsIdleBoxCantBeReadAcrossAResize() throws {
    XCTAssertTrue(isCodexIdle(try codexIdle().screen()))
    for delta in Self.shrinks + Self.grows {
      let pane = try codexIdle()
      pane.resize(columns: 120, rows: 40 + delta)
      XCTAssertFalse(isCodexIdle(pane.screen()), "\(delta) rows")
    }
  }

  /// ⟲ CX8g, the cause of the false first try on real bytes: Codex's idle box, resized and not redrawn, reads as a screen problem in words that aren't true of it (a list or a dialog; no status line). The real rows 34 ms on, with the
  /// view's facts: they say nothing yet. A redraw past the window reads main. Mutant: no rule at the reader.
  func testCodexsIdleBoxAcrossAResizeReadsAsSettlingNotAsAProblem() throws {
    let read = { (screen: PaneScreen) in CodexScreenReader.read(screen, hasHadSubAgent: false, threadName: nil) }
    for delta in Self.shrinks + Self.grows {
      let pane = try codexIdle()
      let before = pane.screen()
      pane.resize(columns: 120, rows: 40 + delta)
      guard case .cannotTell(let doubt) = read(pane.screen()) else { return XCTFail("\(delta) rows: \(read(pane.screen()))") }
      XCTAssertTrue(doubt == .inputBoxHidden || doubt == .noStatusLine, "\(delta) rows: the wrong words, as live: \(doubt)")
      XCTAssertEqual(read(pane.screen(sizeChanged: 0.034)), .cannotTell(.sizeSettling), "\(delta) rows")
      redraw(pane, from: before, columns: 120, rows: 40 + delta)
      XCTAssertEqual(read(pane.screen(sizeChanged: 0.2)), .cannotTell(.sizeSettling), "\(delta) rows: drawn, inside the window")
      XCTAssertEqual(read(pane.screen(sizeChanged: 1.5)), .mainConversation, "\(delta) rows: drawn, past the window")
    }
  }

  /// ⟲ The redraw gives it back, at each height.
  func testARedrawGivesTheBoxBack() throws {
    for delta in Self.shrinks + Self.grows {
      let pane = try codexIdle()
      let before = pane.screen()
      pane.resize(columns: 120, rows: 40 + delta)
      redraw(pane, from: before, columns: 120, rows: 40 + delta)
      XCTAssertTrue(isCodexIdle(pane.screen()), "\(delta) rows")
    }
  }

  /// ⟲ The worst outcome: a real draft in Codex's box reads idle at no size, and not after a redraw.
  func testACodexDraftNeverReadsIdle() throws {
    let rest = try codexDraft().screen()
    XCTAssertFalse(isCodexIdle(rest))
    XCTAssertTrue(rest.rows[rest.cursorRow].hasPrefix("›"), "the draft sits in the box: \(rest.rows[rest.cursorRow])")
    for delta in Self.shrinks + Self.grows {
      let pane = try codexDraft()
      let before = pane.screen()
      pane.resize(columns: 120, rows: 40 + delta)
      XCTAssertFalse(isCodexIdle(pane.screen()), "\(delta) rows")
      redraw(pane, from: before, columns: 120, rows: 40 + delta)
      XCTAssertFalse(isCodexIdle(pane.screen()), "\(delta) rows, redrawn")
    }
  }

  /// ⟲ Claude's box, the same test. It holds through one row off the bottom and any growth: its look stands on its two rules, and the bottom rule is still there. Two rows or more take the bottom
  /// rule, so it reads `.notSeen`. So Claude has the same mis-read, for a banner of two rows or more in one step, and the rotation's wait covers it.
  func testClaudesEmptyBoxAcrossAResize() throws {
    XCTAssertEqual(ScreenEcho.before(on: try claude("resume-idle").screen()), .empty)
    for delta in [-1] + Self.grows {
      let pane = try claude("resume-idle")
      pane.resize(columns: 80, rows: 24 + delta)
      XCTAssertEqual(ScreenEcho.before(on: pane.screen()), .empty, "\(delta) rows")
    }
    for delta in [-2, -3] {
      let pane = try claude("resume-idle")
      pane.resize(columns: 80, rows: 24 + delta)
      XCTAssertEqual(ScreenEcho.before(on: pane.screen()), .notSeen, "\(delta) rows")
    }
  }

  /// ⟲ A real draft in Claude's box reads empty at no size.
  func testAClaudeDraftNeverReadsEmpty() throws {
    XCTAssertEqual(ScreenEcho.before(on: try claude("resume-typed-x").screen()), .notEmpty)
    for delta in Self.shrinks + Self.grows {
      let pane = try claude("resume-typed-x")
      pane.resize(columns: 80, rows: 24 + delta)
      XCTAssertNotEqual(ScreenEcho.before(on: pane.screen()), .empty, "\(delta) rows")
    }
  }
}
