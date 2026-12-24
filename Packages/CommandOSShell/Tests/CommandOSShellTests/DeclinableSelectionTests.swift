import AppKit
import Observation
import SwiftUI
import XCTest

@testable import CommandOSShell

/// The sidebar's list selects the clicked row before the owner answers. When the owner declines (Cancel
/// on "save changes before switching projects?"), the highlight must go back to the row that is still
/// open. Hosts a real SwiftUI List in an off-screen window and reads its table view's selected row.
@MainActor
final class DeclinableSelectionTests: XCTestCase {
  @MainActor @Observable final class Owner {
    var selection: String? = "a"
    var allowsLeaving = false
    private(set) var requests: [String?] = []

    func select(_ requested: String?) {
      requests.append(requested)
      if allowsLeaving { selection = requested }
    }
  }

  struct Sidebar: View {
    let owner: Owner
    var body: some View {
      DeclinableSelection(current: { owner.selection }, request: { owner.select($0) }) { selection in
        List(selection: selection) {
          ForEach(["a", "b", "c"], id: \.self) { Text($0).tag($0) }
        }
      }
    }
  }

  @MainActor private struct Harness {
    let window: NSWindow
    let hosting: NSView
    let table: NSTableView

    /// Lets queued main-thread work and SwiftUI's view updates run. Non-blocking turns only — a fixed
    /// count, never a wait.
    func settle() { DeclinableSelectionTests.settle(window, hosting) }
  }

  private static func settle(_ window: NSWindow, _ hosting: NSView) {
    for _ in 0..<20 {
      RunLoop.main.run(mode: .default, before: .distantPast)
      hosting.layoutSubtreeIfNeeded()
      window.displayIfNeeded()
    }
  }

  private func host(_ owner: Owner) throws -> Harness {
    _ = NSApplication.shared
    let window = NSWindow(
      contentRect: NSRect(x: -10000, y: -10000, width: 240, height: 240), styleMask: .borderless,
      backing: .buffered, defer: false)
    let hosting = NSHostingView(rootView: Sidebar(owner: owner))
    hosting.frame = NSRect(x: 0, y: 0, width: 240, height: 240)
    window.contentView = hosting
    Self.settle(window, hosting)
    let table = try XCTUnwrap(Self.table(in: hosting), "the List has no table view")
    let harness = Harness(window: window, hosting: hosting, table: table)
    XCTAssertEqual(table.numberOfRows, 3)
    XCTAssertEqual(table.selectedRow, 0, "starts on the open row")
    return harness
  }

  private static func table(in view: NSView) -> NSTableView? {
    if let table = view as? NSTableView { return table }
    return view.subviews.lazy.compactMap { table(in: $0) }.first
  }

  func testADeclinedRowGivesTheHighlightBackToTheOpenRow() throws {
    let owner = Owner()
    let harness = try host(owner)

    // The table moves its highlight first, then SwiftUI asks the owner — as a click on row b does.
    harness.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    harness.settle()

    XCTAssertEqual(owner.requests.first, "b", "the owner was asked about row b")
    XCTAssertEqual(owner.selection, "a")
    XCTAssertEqual(harness.table.selectedRow, 0, "the highlight is back on the row that is still open")
    XCTAssertFalse(owner.requests.dropFirst().contains("b"), "asked about row b only once")
  }

  func testAnAcceptedRowKeepsTheHighlight() throws {
    let owner = Owner()
    owner.allowsLeaving = true
    let harness = try host(owner)

    harness.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    harness.settle()

    XCTAssertEqual(owner.selection, "b")
    XCTAssertEqual(harness.table.selectedRow, 1)
  }

  /// Open Project, Remove from Recents and the launch pick change the owner directly.
  func testAChangeMadeByTheOwnerMovesTheHighlight() throws {
    let owner = Owner()
    let harness = try host(owner)

    owner.selection = "c"
    harness.settle()

    XCTAssertEqual(harness.table.selectedRow, 2)
    XCTAssertEqual(owner.requests, [], "an owner's own change asks nothing")
  }
}
