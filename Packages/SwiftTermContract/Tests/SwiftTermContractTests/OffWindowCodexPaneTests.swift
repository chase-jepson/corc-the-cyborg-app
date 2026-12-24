import AppKit
import SessionPaneCore
import SwiftTerm
import TerminalTheming
import XCTest

@testable import AgentSignalsCore

/// #89: a Codex pane's view is made when the pane starts, with no window and no frame. Codex's own bytes on the harness's stand-in (`Fixtures/codex-0166-first-show`).
@MainActor
final class OffWindowCodexPaneTests: XCTestCase {
  private static let sizes: [(columns: Int, rows: Int)] = [(39, 19), (58, 19), (120, 40)]

  /// A view with a real frame at exactly these cells, as a shown pane's is.
  private func sizedView(columns: Int, rows: Int) -> TerminalView {
    let cell = FirstShowView.preferences.cellSize
    let reserve = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .overlay)
    let view = FirstShowView.preferences.makeTerminalView()
    view.setFrameSize(NSSize(width: cell.width * CGFloat(columns) + reserve + 0.5, height: cell.height * CGFloat(rows)))
    return view
  }

  /// ⟲ Item 1. At each size, off window: the same bytes give the same rows and the same cursor as a sized view, at every point of a real session, and the reader reads the same. The view sends the PTY no resize. Mutant: the view is made with no cells, so it holds SwiftTerm's default.
  func testOffWindowTheSameBytesGiveTheSameRowsAsASizedView() throws {
    let thread = try FirstShowCapture.threadName()
    for size in Self.sizes {
      let name = "start-\(size.columns)x\(size.rows)"
      let capture = try FirstShowCapture(name)
      let clock = FirstShowClock()
      let offWindow = FirstShowView(columns: size.columns, rows: size.rows, clock: clock, source: nil)
      let sized = sizedView(columns: size.columns, rows: size.rows)
      XCTAssertEqual(sized.getTerminal().cols, size.columns, name)
      XCTAssertEqual(sized.getTerminal().rows, size.rows, name)
      var last = 0
      for point in capture.points.sorted(by: { $0.value < $1.value }) {
        offWindow.feedBytes(ArraySlice(capture.bytes[last..<point.value]))
        sized.feed(byteArray: ArraySlice(capture.bytes[last..<point.value]))
        last = point.value
        XCTAssertNil(offWindow.view.window, name)
        XCTAssertEqual(offWindow.view.frame.size, .zero, name)
        let rows = TerminalScreenRows.rows(of: offWindow.view.getTerminal())
        XCTAssertEqual(rows, TerminalScreenRows.rows(of: sized.getTerminal()), "\(name) \(point.key)")
        XCTAssertEqual(rows.count, size.rows, name)
        XCTAssertEqual(offWindow.view.getTerminal().getCursorLocation().x, sized.getTerminal().getCursorLocation().x, "\(name) \(point.key)")
        XCTAssertEqual(offWindow.view.getTerminal().getCursorLocation().y, sized.getTerminal().getCursorLocation().y, "\(name) \(point.key)")
        XCTAssertTrue(offWindow.view.getTerminal().isCurrentBufferAlternate, "\(name) \(point.key)")
        XCTAssertEqual(offWindow.sizes, [], "\(name): no resize, so no SIGWINCH and no redraw")
        let reading = CodexScreenReader.read(offWindow.screen(), hasHadSubAgent: false, threadName: thread)
        XCTAssertEqual(reading, .mainConversation, "\(name) \(point.key): \(rows.suffix(5))")
      }
    }
  }

  /// ⟲ The same with the wrong cells is plainly wrong, so the test above can fail: at SwiftTerm's default the rows don't match Codex's 58x19 draw.
  func testADefaultSizedViewReadsSomethingElse() throws {
    let capture = try FirstShowCapture("start-58x19")
    let view = FirstShowView.preferences.makeTerminalView()
    let sized = sizedView(columns: 58, rows: 19)
    view.feed(byteArray: ArraySlice(capture.bytes))
    sized.feed(byteArray: ArraySlice(capture.bytes))
    XCTAssertNotEqual(TerminalScreenRows.rows(of: view.getTerminal()), TerminalScreenRows.rows(of: sized.getTerminal()))
  }

  /// ⟲ Item 6. The rule itself: a Codex pane's view comes with it. A Claude pane's never does: it keeps today's path, no view until it mounts.
  func testOnlyACodexPaneGetsItsViewAtItsStart() {
    XCTAssertTrue(PaneViewStart.comesWithThePane(provider: .codex))
    XCTAssertFalse(PaneViewStart.comesWithThePane(provider: .claude))
  }
}
