import AppKit
import SettingsCore
import SwiftTerm
import XCTest

@testable import TerminalTheming

/// #89: a Codex pane's terminal view is made when the pane starts, with no window and no frame, at its PTY's size. Real SwiftTerm views with no window. A resize is counted where
/// SwiftTerm reports it (`sizeChanged`), which is what the app's coordinator turns into the child's SIGWINCH.
@MainActor
final class OffWindowViewTests: XCTestCase {
  private final class Capture: NSObject, TerminalViewDelegate {
    var sizes: [String] = []
    var sent = Data()
    func send(source: TerminalView, data: ArraySlice<UInt8>) { sent.append(contentsOf: data) }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) { sizes.append("\(newCols)x\(newRows)") }
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
  }

  private var suite: TestDefaults?
  private var liveViews: [TerminalView] = []

  override func setUp() async throws {
    try await super.setUp()
    suite = try TestDefaults("OffWindowViewTests")
  }

  override func tearDown() async throws {
    liveViews = []
    suite?.remove()
    try await super.tearDown()
  }

  private func preferences() throws -> (TerminalPreferences, SettingsStore) {
    let settings = SettingsStore(defaults: try XCTUnwrap(suite?.defaults))
    let preferences = TerminalPreferences(settings: settings, minimumColumns: 8, minimumRows: 2) { _, size in NSFont(name: "Menlo-Regular", size: size)! }
    preferences.follow(liveViews: { [unowned self] in liveViews })
    return (preferences, settings)
  }

  /// ⟲ The size. The terminal holds the PTY's cells before any frame comes, with no window and no frame. Mutant: `cells` ignored, so it is SwiftTerm's own default.
  func testTheTerminalHoldsThePTYsCellsFromTheStart() throws {
    for (columns, rows) in [(39, 19), (58, 19), (120, 40), (80, 24)] {
      let view = try preferences().0.makeTerminalView(cells: (columns, rows))
      XCTAssertNil(view.window)
      XCTAssertEqual(view.frame.size, .zero)
      XCTAssertEqual(view.getTerminal().cols, columns)
      XCTAssertEqual(view.getTerminal().rows, rows)
    }
  }

  /// ⟲ With no cells the pane's view is today's: a shell's or a Claude pane's first mount doesn't change.
  func testAViewMadeWithNoCellsIsTodays() throws {
    let view = try preferences().0.makeTerminalView()
    let defaults = TerminalOptions.default
    XCTAssertEqual(view.getTerminal().cols, defaults.cols)
    XCTAssertEqual(view.getTerminal().rows, defaults.rows)
  }

  /// ⟲ A PTY whose size can't be a pane's never makes a tiny terminal. Mutant: no floor.
  func testASizeUnderTheSmallestUsableOneIsIgnored() throws {
    for cells in [(0, 0), (7, 24), (80, 1)] {
      let view = try preferences().0.makeTerminalView(cells: cells)
      XCTAssertEqual(view.getTerminal().cols, TerminalOptions.default.cols, "\(cells)")
      XCTAssertEqual(view.getTerminal().rows, TerminalOptions.default.rows, "\(cells)")
    }
  }

  /// ⟲ A zero frame is no size: however often the view is told so, its terminal keeps its cells, and the PTY hears nothing. Frames fed with no window change nothing either.
  func testAZeroFrameNeverBecomesATinyTerminalOrAResize() throws {
    let view = try preferences().0.makeTerminalView(cells: (58, 19))
    let capture = Capture()
    view.terminalDelegate = capture
    view.setFrameSize(.zero)
    view.frame = .zero
    view.feed(text: "\u{1B}[?1049h\u{1B}[2Jhello")
    view.needsLayout = true
    view.layoutSubtreeIfNeeded()
    XCTAssertEqual(capture.sizes, [])
    XCTAssertEqual(view.getTerminal().cols, 58)
    XCTAssertEqual(view.getTerminal().rows, 19)
  }

  /// ⟲ A font change reaches a view with no frame as a new cell only: no resize, so no SIGWINCH to a Codex pane nobody has shown.
  func testAFontChangeNeverResizesAViewWithNoFrame() throws {
    let (preferences, settings) = try preferences()
    let view = preferences.makeTerminalView(cells: (58, 19))
    let capture = Capture()
    view.terminalDelegate = capture
    liveViews = [view]
    settings.terminalFontSize = 18
    XCTAssertEqual(view.font.pointSize, 18)
    XCTAssertEqual(capture.sizes, [])
    XCTAssertEqual(view.getTerminal().cols, 58)
    XCTAssertEqual(view.getTerminal().rows, 19)
  }

  /// ⟲ The view answers a query with no window, as a shown one does: Codex's cursor report at its start, which would otherwise wait for a Show.
  func testAViewWithNoWindowAnswersACursorReport() throws {
    let view = try preferences().0.makeTerminalView(cells: (58, 19))
    let capture = Capture()
    view.terminalDelegate = capture
    view.feed(text: "\u{1B}[3;7H\u{1B}[6n")
    XCTAssertEqual(String(decoding: capture.sent, as: UTF8.self), "\u{1B}[3;7R")
  }

  /// ⟲ The first frame is the first size change, and it goes the way every resize goes: `sizeChanged`, once, with the real cells. A first frame of the PTY's own size sends nothing at all.
  func testTheFirstFrameIsAnOrdinaryResize() throws {
    let (preferences, _) = try preferences()
    let cell = preferences.cellSize
    let reserve = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .overlay)
    let view = preferences.makeTerminalView(cells: (80, 24))
    let capture = Capture()
    view.terminalDelegate = capture
    view.setFrameSize(NSSize(width: cell.width * 120 + reserve + 0.5, height: cell.height * 40))
    XCTAssertEqual(capture.sizes, ["120x40"])
    XCTAssertEqual(view.getTerminal().cols, 120)
    XCTAssertEqual(view.getTerminal().rows, 40)

    let same = preferences.makeTerminalView(cells: (120, 40))
    let quiet = Capture()
    same.terminalDelegate = quiet
    same.setFrameSize(NSSize(width: cell.width * 120 + reserve + 0.5, height: cell.height * 40))
    XCTAssertEqual(quiet.sizes, [], "the PTY has this size already")
  }
}
