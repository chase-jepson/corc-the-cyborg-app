import AppKit
import ObjectiveC
import SwiftUI
import XCTest

import SessionPaneCore

/// QA pass 9 (HIGH, on fca1d566): a tile's Relaunch popover opened below the main window, its arrow at
/// the grid's bottom centre — it pointed at the whole grid, not the tile's ⟲ button. These tests host
/// the real presenter, as the grid and the Agents sheet add it, and catch the rect SwiftUI gives
/// `NSPopover.show(relativeTo:of:preferredEdge:)`: the rect the popover points at. The window is never
/// ordered in; it only says it is visible, since SwiftUI presents a popover in a visible window only.
/// `show` is replaced while a test runs, so no popover window opens either.
@MainActor
final class RelaunchAskPresenterAnchorTests: XCTestCase {
  private struct Shown {
    let rect: CGRect
    let edge: NSRectEdge
  }

  /// The shows caught: the rect in its positioning view's coordinates.
  private final class ShowCatcher {
    var shown: [(rect: CGRect, view: NSView, edge: NSRectEdge)] = []
  }

  /// A window that says it is visible but is never ordered in.
  private final class SaysVisibleWindow: NSWindow {
    override var isVisible: Bool { true }
  }

  /// Replaces `NSPopover.show(relativeTo:of:preferredEdge:)` while `body` runs: each call is caught
  /// and shows nothing.
  private func catchingShows(_ body: (ShowCatcher) -> Void) {
    let catcher = ShowCatcher()
    let selector = #selector(NSPopover.show(relativeTo:of:preferredEdge:))
    guard let method = class_getInstanceMethod(NSPopover.self, selector) else {
      return XCTFail("NSPopover has no show(relativeTo:of:preferredEdge:)")
    }
    let original = method_getImplementation(method)
    let replacement: @convention(block) (NSPopover, NSRect, NSView, NSRectEdge) -> Void = { _, rect, view, edge in
      catcher.shown.append((rect, view, edge))
    }
    let catching = imp_implementationWithBlock(replacement)
    method_setImplementation(method, catching)
    defer {
      method_setImplementation(method, original)
      // The IMP holds the block: free it once `show` is back, or each call leaks one.
      imp_removeBlock(catching)
    }
    body(catcher)
  }

  /// Lays `root` out `size` big in a window that is never shown, with the popover catcher on, and
  /// returns what was shown, in the host's coordinates (top-left origin, as SwiftUI lays out) —
  /// waiting at most 2 s for the first show.
  private func shows(of root: some View, size: CGSize) -> [Shown] {
    _ = NSApplication.shared
    var shown: [Shown] = []
    catchingShows { catcher in
      let window = SaysVisibleWindow(
        contentRect: NSRect(origin: CGPoint(x: -10_000, y: -10_000), size: size), styleMask: .borderless,
        backing: .buffered, defer: false)
      let host = NSHostingView(rootView: root)
      window.contentView = host
      host.frame = NSRect(origin: .zero, size: size)
      host.layoutSubtreeIfNeeded()
      let deadline = Date().addingTimeInterval(2)
      while catcher.shown.isEmpty, Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        host.layoutSubtreeIfNeeded()
      }
      shown = catcher.shown.map { Shown(rect: $0.view.convert($0.rect, to: host), edge: $0.edge) }
      // Gone before `show` is put back, so nothing presents for real later.
      window.contentView = nil
      RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    return shown
  }

  // MARK: A grid cell's ⟲

  private static let gridSize = CGSize(width: 800, height: 500)
  private static let button = CGSize(width: 24, height: 16)
  private static let buttonInset: CGFloat = 4

  /// A 2×2 grid; each cell's Relaunch button sits at its top-right corner, as a tile's ⟲ does. The
  /// presenter is the whole grid's background, as in the Sessions pane.
  private struct Grid: View {
    let sessions: [[UUID]]
    let asked: UUID

    var body: some View {
      VStack(spacing: 0) {
        ForEach(0..<2, id: \.self) { row in
          HStack(spacing: 0) {
            ForEach(0..<2, id: \.self) { column in
              Color.clear
                .overlay(alignment: .topTrailing) {
                  Color.gray
                    .frame(width: button.width, height: button.height)
                    .anchorPreference(key: RelaunchButtonAnchors.self, value: .bounds) {
                      [sessions[row][column]: $0]
                    }
                    .padding(buttonInset)
                }
            }
          }
        }
      }
      .frame(width: gridSize.width, height: gridSize.height)
      .backgroundPreferenceValue(RelaunchButtonAnchors.self) { anchors in
        RelaunchAskPresenter(anchors: anchors, session: asked, onDismiss: { _ in }) {
          Text("Claude isn't signed in.")
        }
      }
    }
  }

  /// ⟲ Each cell's popover points at that cell's Relaunch button — the top-right one too, where QA
  /// clicked — never at the grid, and opens below it.
  func testACellsPopoverPointsAtItsRelaunchButton() {
    let sessions = [[UUID(), UUID()], [UUID(), UUID()]]
    let cell = CGSize(width: Self.gridSize.width / 2, height: Self.gridSize.height / 2)
    for row in 0..<2 {
      for column in 0..<2 {
        let expected = CGRect(
          x: CGFloat(column + 1) * cell.width - Self.buttonInset - Self.button.width,
          y: CGFloat(row) * cell.height + Self.buttonInset, width: Self.button.width, height: Self.button.height)
        let shown = shows(of: Grid(sessions: sessions, asked: sessions[row][column]), size: Self.gridSize)
        guard let first = shown.first else {
          XCTFail("cell \(row),\(column): no popover shown")
          continue
        }
        XCTAssertEqual(first.rect, expected, "cell \(row),\(column): the popover points elsewhere (grid: 0,0,800,500)")
        XCTAssertEqual(first.edge, .maxY, "cell \(row),\(column): the popover does not open below the button")
      }
    }
  }

  // MARK: A Previous sessions row's Relaunch, in a scrolled list

  private static let sheetSize = CGSize(width: 480, height: 360)
  private static let sheetHeader: CGFloat = 41
  private static let rowHeight: CGFloat = 40
  private static let rowButton = CGSize(width: 60, height: 20)
  private static let rowInset: CGFloat = 8

  /// The Agents sheet's shape: a header, then the rows in a scroll view, scrolled so row `top` is the
  /// first one showing. The presenter is the whole sheet's background, outside the scroll view.
  private struct Sheet: View {
    let sessions: [UUID]
    let asked: UUID
    @State var top: Int?

    var body: some View {
      VStack(spacing: 0) {
        Color.clear.frame(height: sheetHeader)
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(sessions.indices, id: \.self) { index in
              HStack {
                Text("Session \(index)")
                Spacer()
                Color.gray
                  .frame(width: rowButton.width, height: rowButton.height)
                  .anchorPreference(key: RelaunchButtonAnchors.self, value: .bounds) { [sessions[index]: $0] }
              }
              .padding(.horizontal, rowInset)
              .frame(height: rowHeight)
              .id(index)
            }
          }
          .scrollTargetLayout()
        }
        .scrollPosition(id: $top, anchor: .top)
      }
      .frame(width: sheetSize.width, height: sheetSize.height)
      .backgroundPreferenceValue(RelaunchButtonAnchors.self) { anchors in
        RelaunchAskPresenter(anchors: anchors, session: asked, onDismiss: { _ in }) {
          Text("Claude isn't signed in.")
        }
      }
    }
  }

  /// ⟲ A row's popover points at that row's Relaunch button where the scrolled list shows it (row 15
  /// at the top, 600 pt down the list) — not at the sheet, and not where the row would be unscrolled.
  func testARowsPopoverPointsAtItsRelaunchButtonInAScrolledList() {
    let sessions = (0..<30).map { _ in UUID() }
    let shown = shows(of: Sheet(sessions: sessions, asked: sessions[15], top: 15), size: Self.sheetSize)
    let expected = CGRect(
      x: Self.sheetSize.width - Self.rowInset - Self.rowButton.width,
      y: Self.sheetHeader + (Self.rowHeight - Self.rowButton.height) / 2,
      width: Self.rowButton.width, height: Self.rowButton.height)
    guard let first = shown.first else { return XCTFail("no popover shown") }
    XCTAssertEqual(first.rect, expected, "the popover points elsewhere (sheet: 0,0,480,360)")
    XCTAssertEqual(first.edge, .maxY, "the popover does not open below the button")
  }

  /// No session asked: no popover.
  func testNoPopoverWhileNothingIsAsked() {
    let session = UUID()
    let root = Color.gray
      .frame(width: 24, height: 16)
      .anchorPreference(key: RelaunchButtonAnchors.self, value: .bounds) { [session: $0] }
      .frame(width: 200, height: 100)
      .backgroundPreferenceValue(RelaunchButtonAnchors.self) { anchors in
        RelaunchAskPresenter(anchors: anchors, session: nil, onDismiss: { _ in }) { Text("Hidden") }
      }
    XCTAssertTrue(shows(of: root, size: CGSize(width: 200, height: 100)).isEmpty)
  }
}
