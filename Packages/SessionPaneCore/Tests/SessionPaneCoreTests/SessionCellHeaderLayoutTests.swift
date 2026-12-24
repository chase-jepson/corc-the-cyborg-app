import AppKit
import SwiftUI
import XCTest

@testable import SessionPaneCore

/// The focused cell must always show its close button (there is no close shortcut), even in a 3×3
/// grid in the narrowest window: 851 pt window = 420 pt sidebar + 1 + 430 pt workspace, so cells of
/// about 142 pt. Headed QA found × cut off on a focused "Exited (code 0)" cell. These tests lay the
/// real header out in a window that is never shown and read the close button's frame, and the
/// elapsed time's and the compose chip's.
@MainActor
final class SessionCellHeaderLayoutTests: XCTestCase {
  private static let narrowestCell: CGFloat = 142
  private static let statuses: [PaneStatus] = [
    .exited(.code(0)), .exited(.code(127)), .exited(.signal(9)),
    .waiting(sinceNanos: 1), .working, .idle(sinceNanos: 1),
  ]

  private static let elapsed = "1h 23m"
  private static let longBranch = "cos/very-long-task-name-for-chip-truncation"

  private final class Measured {
    var close: CGRect?
    var header: CGSize?
    var elapsed: CGRect?
    var compose: CGRect?
    var label: CGRect?
    var context: CGRect?
    var takeover: CGRect?
    var badge: CGRect?
  }

  typealias Header = SessionCellHeader<Button<Text>, Button<Text>>

  private func header(
    status: PaneStatus, branch: String?, isComposing: Bool = false, label: String = "codex-personal-gpt-6-sol",
    marks: SessionCellAgentMarks = .none, hasPaneMenu: Bool = false
  ) -> Header {
    SessionCellHeader(
      label: label, elapsed: Self.elapsed, status: status, statusColor: .orange,
      isComposing: isComposing,
      branch: branch, branchHelp: "Runs in its own copy", hasBranchMenu: branch != nil,
      showsPaneButtons: true, isMaximized: false, relaunchHelp: "Resume this conversation",
      marks: marks, hasPaneMenu: hasPaneMenu,
      onRelaunch: {}, onToggleMaximize: {}, onClose: {}
    ) {
      Button("Show Changes") {}
    } paneMenuItems: {
      Button("Rotate Now") {}
    }
  }

  /// Lays `header` out `width` wide and returns the close button's, elapsed time's, compose chip's, label's,
  /// context meter's, `↻ N`'s and first badge's frames in header coordinates.
  private func measure(_ header: Header, width: CGFloat) -> Measured {
    _ = NSApplication.shared
    let measured = Measured()
    let root = header
      .frame(width: width)
      .overlayPreferenceValue(SessionCellHeaderCloseBoundsKey.self) { anchor in
        GeometryReader { proxy in
          let close = anchor.map { proxy[$0] }
          Color.clear
            .onAppear {
              measured.close = close
              measured.header = proxy.size
            }
            .onChange(of: close) { _, newClose in measured.close = newClose }
        }
      }
      .overlayPreferenceValue(SessionCellHeaderElapsedBoundsKey.self) { anchor in
        GeometryReader { proxy in
          let elapsed = anchor.map { proxy[$0] }
          Color.clear
            .onAppear { measured.elapsed = elapsed }
            .onChange(of: elapsed) { _, newElapsed in measured.elapsed = newElapsed }
        }
      }
      .overlayPreferenceValue(SessionCellHeaderComposeBoundsKey.self) { anchor in
        GeometryReader { proxy in
          let compose = anchor.map { proxy[$0] }
          Color.clear
            .onAppear { measured.compose = compose }
            .onChange(of: compose) { _, newCompose in measured.compose = newCompose }
        }
      }
      .overlayPreferenceValue(SessionCellHeaderLabelBoundsKey.self) { anchor in
        GeometryReader { proxy in
          let label = anchor.map { proxy[$0] }
          Color.clear
            .onAppear { measured.label = label }
            .onChange(of: label) { _, newLabel in measured.label = newLabel }
        }
      }
      .overlayPreferenceValue(SessionCellHeaderContextBoundsKey.self) { anchor in
        GeometryReader { proxy in
          let context = anchor.map { proxy[$0] }
          Color.clear
            .onAppear { measured.context = context }
            .onChange(of: context) { _, newContext in measured.context = newContext }
        }
      }
      .overlayPreferenceValue(SessionCellHeaderTakeoverBoundsKey.self) { anchor in
        GeometryReader { proxy in
          let takeover = anchor.map { proxy[$0] }
          Color.clear
            .onAppear { measured.takeover = takeover }
            .onChange(of: takeover) { _, newTakeover in measured.takeover = newTakeover }
        }
      }
      .overlayPreferenceValue(SessionCellHeaderBadgeBoundsKey.self) { anchor in
        GeometryReader { proxy in
          let badge = anchor.map { proxy[$0] }
          Color.clear
            .onAppear { measured.badge = badge }
            .onChange(of: badge) { _, newBadge in measured.badge = newBadge }
        }
      }
    let window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: width, height: SessionCellHeaderMetrics.height),
      styleMask: .borderless, backing: .buffered, defer: false)
    let host = NSHostingView(rootView: root)
    window.contentView = host
    host.frame = NSRect(x: 0, y: 0, width: width, height: SessionCellHeaderMetrics.height)
    host.layoutSubtreeIfNeeded()
    // One run-loop turn lets SwiftUI resolve the preference and call onAppear.
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    host.layoutSubtreeIfNeeded()
    return measured
  }

  /// The width `view` takes when nothing squeezes it, in the header's font.
  private func naturalWidth(_ view: some View) -> CGFloat {
    NSHostingView(rootView: view.font(.caption).fixedSize()).fittingSize.width
  }

  private func assertCloseInsideHeader(
    branch: String?, isComposing: Bool = false, marks: SessionCellAgentMarks = .none, hasPaneMenu: Bool = false,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let width = Self.narrowestCell
    for status in Self.statuses {
      let measured = measure(
        header(status: status, branch: branch, isComposing: isComposing, marks: marks, hasPaneMenu: hasPaneMenu),
        width: width)
      let name =
        "\(status.label), \(branch == nil ? "no chip" : "own-copy chip")\(isComposing ? ", composing" : "")"
      guard let close = measured.close else {
        return XCTFail("no close button frame for \(name)", file: file, line: line)
      }
      XCTAssertEqual(measured.header?.width, width, "header width for \(name)", file: file, line: line)
      XCTAssertGreaterThan(close.width, 0, "close has no width for \(name)", file: file, line: line)
      XCTAssertGreaterThanOrEqual(close.minX, 0, "close starts left of the header for \(name)", file: file, line: line)
      XCTAssertLessThanOrEqual(
        close.maxX, width, "close ends at \(close.maxX), past the \(width) pt header, for \(name)",
        file: file, line: line)
    }
  }

  func testCloseStaysInsideTheNarrowestCellWithoutAChip() {
    assertCloseInsideHeader(branch: nil)
  }

  func testCloseStaysInsideTheNarrowestCellWithAnOwnCopyChip() {
    assertCloseInsideHeader(branch: Self.longBranch)
  }

  // MARK: Q23 — the compose chip never pushes close out (A9)

  func testCloseStaysInsideTheNarrowestCellWhileComposing() {
    assertCloseInsideHeader(branch: nil, isComposing: true)
  }

  func testCloseStaysInsideTheNarrowestCellWithAnOwnCopyChipWhileComposing() {
    assertCloseInsideHeader(branch: Self.longBranch, isComposing: true)
  }

  /// With room, the chip shows its word; a pane that does not compose has no chip at all.
  func testTheComposeChipShowsInFullInAWideCellAndOnlyWhileComposing() throws {
    let word = naturalWidth(Text("⌥ Compose"))
    let composing = measure(header(status: .working, branch: nil, isComposing: true), width: 400)
    let chip = try XCTUnwrap(composing.compose, "no compose chip while composing")
    XCTAssertGreaterThanOrEqual(chip.width, word, "the chip's word is cut at 400 pt")
    XCTAssertNil(measure(header(status: .working, branch: nil), width: 400).compose)
  }

  // MARK: Q20 — elapsed shows in full or not at all

  /// Squeezed, "12m" drew as "1", which reads as a count. From the narrowest cell to a wide one, the
  /// time is either hidden or wider than its text.
  func testElapsedShowsInFullOrNotAtAll() {
    let full = naturalWidth(Text(Self.elapsed).monospacedDigit())
    for branch in [nil, Self.longBranch] {
      for width in stride(from: Self.narrowestCell, through: 400, by: 4) {
        let measured = measure(header(status: .exited(.code(0)), branch: branch), width: width)
        guard let elapsed = measured.elapsed else {
          return XCTFail("no elapsed frame at \(width) pt")
        }
        XCTAssert(
          elapsed.width == 0 || elapsed.width >= full - 0.5,
          "elapsed is \(elapsed.width) pt of \(full) at \(width) pt, \(branch == nil ? "no chip" : "own-copy chip")")
      }
    }
  }

  /// A6: an elapsed that is always hidden would pass the test above.
  func testElapsedShowsInFullInAWideCell() throws {
    let full = naturalWidth(Text(Self.elapsed).monospacedDigit())
    let measured = measure(header(status: .working, branch: nil), width: 400)
    let elapsed = try XCTUnwrap(measured.elapsed)
    XCTAssertGreaterThanOrEqual(elapsed.width, full - 0.5)
  }

  /// The guard is live: a cell far too narrow for the header does push close out.
  func testTheMeasurementSeesAnOverflow() {
    let measured = measure(header(status: .exited(.code(0)), branch: nil), width: 60)
    let close = try? XCTUnwrap(measured.close)
    XCTAssertGreaterThan(close?.maxX ?? 0, 60)
  }

  // MARK: F1 — an agent's marks (core-three §4): the meter hides before the name is cut

  private static let agentLabel = "claude·personal·opus 2"
  private static let meter = SessionCellChip(
    text: "42%", help: "Context: 42% used. Source: Claude's status line; 1M window.",
    accessibilityLabel: "Context: 42% used")
  private static let marks = SessionCellAgentMarks(
    context: meter, takeovers: 2,
    badges: [SessionCellChip(text: "✉ 1", help: "1 message waits", accessibilityLabel: "1 message waits")])

  /// Header widths of a 1024 pt and a 1440 pt window's cells (sidebar at its ideal 300 pt + 1, the grid's
  /// 1 pt edges and lines): 1, 2 and 3 columns.
  private static let cellsAt1024: [CGFloat] = [721, 360, 239]
  private static let cellsAt1440: [CGFloat] = [1137, 568, 378]

  /// The meter chip's own width, as drawn (its capsule's padding included).
  private var meterWidth: CGFloat {
    naturalWidth(Text(Self.meter.text).monospacedDigit().padding(.horizontal, 5))
  }

  private func agentHeader(branch: String? = nil) -> Header {
    header(status: .working, branch: branch, label: Self.agentLabel, marks: Self.marks, hasPaneMenu: true)
  }

  /// ⟲ From the narrowest cell to a wide one: the meter and `↻ N` show in full or not at all, and
  /// never while the name is cut — they give way first (F1 #2).
  func testTheMarksGiveWayBeforeTheNameIsCut() throws {
    let name = naturalWidth(Text(Self.agentLabel))
    let meter = meterWidth
    let takeover = naturalWidth(Text("↻ 2").monospacedDigit())
    for (branch, step) in [(nil, CGFloat(2)), (Self.longBranch, CGFloat(4))] {
      for width in stride(from: Self.narrowestCell, through: 520, by: step) {
        let measured = measure(agentHeader(branch: branch), width: width)
        let where_ = "at \(width) pt, \(branch == nil ? "no chip" : "own-copy chip")"
        let label = try XCTUnwrap(measured.label, "no label frame \(where_)")
        let context = try XCTUnwrap(measured.context, "no meter frame \(where_)")
        let mark = try XCTUnwrap(measured.takeover, "no ↻ frame \(where_)")
        XCTAssert(context.width == 0 || context.width >= meter - 0.5, "the meter is cut: \(context.width) pt \(where_)")
        XCTAssert(mark.width == 0 || mark.width >= takeover - 0.5, "↻ is cut: \(mark.width) pt \(where_)")
        if label.width < name - 0.5 {
          XCTAssertEqual(context.width, 0, "the meter shows while the name is cut to \(label.width) pt \(where_)")
          XCTAssertEqual(mark.width, 0, "↻ shows while the name is cut to \(label.width) pt \(where_)")
        }
      }
    }
  }

  /// ⟲ (review-f1 B4) The marks give way in rank order: the badges first, then the meter, then `↻ N`. From
  /// a wide cell down to the narrowest, a mark never shows while one ranked above it is hidden — here each
  /// mark is as wide as the one below it or wider, so the room a hidden one leaves can't fit the next.
  func testTheMarksGiveWayInRankOrder() throws {
    let badge = SessionCellChip(text: "✉ 100", help: "100 messages wait", accessibilityLabel: "100 messages wait")
    let marks = SessionCellAgentMarks(context: Self.meter, takeovers: 2, badges: [badge])
    XCTAssertGreaterThanOrEqual(
      naturalWidth(Text(badge.text).padding(.horizontal, 5)), meterWidth - 0.5, "the badge is narrower than the meter")
    XCTAssertGreaterThanOrEqual(
      meterWidth, naturalWidth(Text("↻ 2").monospacedDigit()) - 0.5, "the meter is narrower than ↻")
    var seen: Set<String> = []
    for width in stride(from: Self.narrowestCell, through: 520, by: 2) {
      let measured = measure(
        header(status: .working, branch: nil, label: Self.agentLabel, marks: marks, hasPaneMenu: true), width: width)
      let showsBadge = try XCTUnwrap(measured.badge, "no badge frame at \(width) pt").width > 0
      let showsMeter = try XCTUnwrap(measured.context, "no meter frame at \(width) pt").width > 0
      let showsTakeover = try XCTUnwrap(measured.takeover, "no ↻ frame at \(width) pt").width > 0
      if showsBadge { XCTAssertTrue(showsMeter, "the badge shows while the meter is hidden at \(width) pt") }
      if showsMeter { XCTAssertTrue(showsTakeover, "the meter shows while ↻ is hidden at \(width) pt") }
      seen.insert([showsBadge, showsMeter, showsTakeover].map { $0 ? "shown" : "hidden" }.joined(separator: " "))
    }
    // The guard is live: the sweep goes through every step, from all three down to none.
    XCTAssertEqual(
      seen, ["shown shown shown", "hidden shown shown", "hidden hidden shown", "hidden hidden hidden"])
  }

  /// The guard above is live: in a 1024 pt window's two-column cells and wider, the name and every mark
  /// show in full (a meter that never showed would pass it).
  func testAt1024And1440TheMeterShowsBesideTheFullName() throws {
    let name = naturalWidth(Text(Self.agentLabel))
    for width in Self.cellsAt1024.dropLast() + Self.cellsAt1440 {
      let measured = measure(agentHeader(), width: width)
      XCTAssertGreaterThanOrEqual(try XCTUnwrap(measured.label).width, name - 0.5, "the name is cut at \(width) pt")
      XCTAssertGreaterThanOrEqual(try XCTUnwrap(measured.context).width, meterWidth - 0.5, "no meter at \(width) pt")
      XCTAssertGreaterThan(try XCTUnwrap(measured.takeover).width, 0, "no ↻ at \(width) pt")
      let close = try XCTUnwrap(measured.close)
      XCTAssertLessThanOrEqual(close.maxX, width, "close is out at \(width) pt")
    }
  }

  /// In a 1024 pt window's three-column cells the name keeps its room; the meter shows only if it fits
  /// beside it, and close stays in.
  func testIn1024ThreeColumnCellsTheNameKeepsItsRoom() throws {
    let width = try XCTUnwrap(Self.cellsAt1024.last)
    let measured = measure(agentHeader(), width: width)
    let label = try XCTUnwrap(measured.label)
    let context = try XCTUnwrap(measured.context)
    XCTAssert(context.width == 0 || label.width >= naturalWidth(Text(Self.agentLabel)) - 0.5)
    XCTAssertLessThanOrEqual(try XCTUnwrap(measured.close).maxX, width)
  }

  /// The narrowest cell still shows close with every mark, the pane menu, a branch and the compose chip.
  func testCloseStaysInsideTheNarrowestCellWithEveryAgentMark() {
    assertCloseInsideHeader(branch: Self.longBranch, isComposing: true, marks: Self.marks, hasPaneMenu: true)
    assertCloseInsideHeader(branch: nil, marks: Self.marks, hasPaneMenu: true)
  }

  /// A shell has no meter, no `↻` and no pane menu.
  func testAShellHeaderHasNoMarks() {
    let measured = measure(header(status: .working, branch: nil), width: 400)
    XCTAssertNil(measured.context)
    XCTAssertNil(measured.takeover)
  }
}
