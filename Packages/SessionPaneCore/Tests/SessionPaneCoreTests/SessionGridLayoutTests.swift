import Foundation
import XCTest

@testable import SessionPaneCore

final class SessionGridLayoutTests: XCTestCase {
  private let a = UUID()
  private let b = UUID()
  private let c = UUID()

  private func layout(_ ids: [UUID]) -> SessionGridLayout {
    var layout = SessionGridLayout()
    ids.forEach { layout.append($0) }
    return layout
  }

  // MARK: shape

  func testShapeTable() {
    let expected: [(Int, Int)] = [(0, 0), (1, 1), (2, 1), (2, 2), (2, 2), (3, 2), (3, 2), (3, 3), (3, 3), (3, 3)]
    for (count, shape) in expected.enumerated() {
      let actual = SessionGridLayout.shape(count: count)
      XCTAssertEqual(actual.columns, shape.0, "columns for \(count)")
      XCTAssertEqual(actual.rows, shape.1, "rows for \(count)")
    }
  }

  // MARK: append / remove

  func testAppendFocusesTheNewPane() {
    let layout = layout([a, b])
    XCTAssertEqual(layout.ids, [a, b])
    XCTAssertEqual(layout.focusedID, b)
  }

  func testAppendIgnoresADuplicate() {
    var layout = layout([a, b])
    layout.focus(a)
    layout.append(b)
    XCTAssertEqual(layout.ids, [a, b])
    XCTAssertEqual(layout.focusedID, a)
  }

  func testRemoveFocusedMovesFocusRight() {
    var layout = layout([a, b, c])
    layout.focus(b)
    layout.remove(b)
    XCTAssertEqual(layout.ids, [a, c])
    XCTAssertEqual(layout.focusedID, c)
  }

  func testRemoveFocusedAtEndMovesFocusLeft() {
    var layout = layout([a, b, c])
    layout.remove(c)
    XCTAssertEqual(layout.focusedID, b)
  }

  func testRemoveLastPaneClearsFocus() {
    var layout = layout([a])
    layout.remove(a)
    XCTAssertEqual(layout.ids, [])
    XCTAssertNil(layout.focusedID)
  }

  func testRemoveUnfocusedKeepsFocus() {
    var layout = layout([a, b, c])
    layout.remove(a)
    XCTAssertEqual(layout.focusedID, c)
  }

  func testRemoveMaximizedClearsMaximize() {
    var layout = layout([a, b])
    layout.toggleMaximize()
    XCTAssertEqual(layout.maximizedID, b)
    layout.remove(b)
    XCTAssertNil(layout.maximizedID)
  }

  // MARK: replace (Relaunch)

  func testReplaceKeepsSlotAndCarriesFocusAndMaximize() {
    var layout = layout([a, b, c])
    layout.focus(b)
    layout.toggleMaximize()
    let fresh = UUID()
    layout.replace(b, with: fresh)
    XCTAssertEqual(layout.ids, [a, fresh, c])
    XCTAssertEqual(layout.focusedID, fresh)
    XCTAssertEqual(layout.maximizedID, fresh)
  }

  // M-B: an async Relaunch's new pane can reach a refresh before the swap is applied — reconcile then
  // appends it at the end. The swap must still put it in the old slot with focus and maximize.
  func testReplaceTakesTheOldSlotEvenAfterReconcileAppendedTheNewPane() {
    var layout = layout([a, b, c])
    layout.focus(b)
    layout.toggleMaximize()
    let fresh = UUID()
    layout.reconcile(liveIDs: [a, b, c, fresh])
    layout.replace(b, with: fresh)
    XCTAssertEqual(layout.ids, [a, fresh, c])
    XCTAssertEqual(layout.focusedID, fresh)
    XCTAssertEqual(layout.maximizedID, fresh)
  }

  func testReplaceStaleIdIsNoOp() {
    var layout = layout([a, b])
    let before = layout
    layout.replace(UUID(), with: UUID())
    XCTAssertEqual(layout, before)
  }

  // MARK: focus / maximize

  func testFocusByIndexAndOutOfRangeIsNoOp() {
    var layout = layout([a, b, c])
    layout.focus(index: 0)
    XCTAssertEqual(layout.focusedID, a)
    layout.focus(index: 3)
    XCTAssertEqual(layout.focusedID, a)
    layout.focus(index: -1)
    XCTAssertEqual(layout.focusedID, a)
  }

  func testFocusStaleIdIsNoOp() {
    var layout = layout([a, b])
    layout.focus(UUID())
    XCTAssertEqual(layout.focusedID, b)
  }

  func testToggleMaximizeRestores() {
    var layout = layout([a, b])
    layout.toggleMaximize()
    layout.toggleMaximize()
    XCTAssertNil(layout.maximizedID)
  }

  func testFocusingAnotherCellWhileMaximizedMaximizesThatCell() {
    // ⌘N while maximized shows cell N — never a hidden focused cell behind a maximized one.
    var layout = layout([a, b])
    layout.toggleMaximize()
    layout.focus(index: 0)
    XCTAssertEqual(layout.maximizedID, a)
  }

  // MARK: visible ids

  func testVisibleIDsPerMode() {
    var layout = layout([a, b, c])
    layout.focus(b)
    XCTAssertEqual(layout.visibleIDs, [a, b, c])
    layout.mode = .single
    XCTAssertEqual(layout.visibleIDs, [b])
    layout.mode = .grid
    layout.toggleMaximize()
    XCTAssertEqual(layout.visibleIDs, [b])
  }

  // MARK: reconcile

  func testReconcileDropsVanishedFocusedAndMaximized() {
    var layout = layout([a, b, c])
    layout.focus(b)
    layout.toggleMaximize()
    layout.reconcile(liveIDs: [a, c])
    XCTAssertEqual(layout.ids, [a, c])
    XCTAssertEqual(layout.focusedID, c)
    XCTAssertNil(layout.maximizedID)
  }

  func testReconcileAppendsNewInOrderWithoutStealingFocus() {
    var layout = layout([a])
    layout.reconcile(liveIDs: [c, a, b])
    XCTAssertEqual(layout.ids, [a, c, b])
    XCTAssertEqual(layout.focusedID, a)
  }

  func testReconcileFocusesFirstPaneWhenNothingFocused() {
    var layout = SessionGridLayout()
    layout.reconcile(liveIDs: [a, b])
    XCTAssertEqual(layout.ids, [a, b])
    XCTAssertEqual(layout.focusedID, a)
  }

  func testReconcileToEmptyClearsEverything() {
    var layout = layout([a, b])
    layout.toggleMaximize()
    layout.reconcile(liveIDs: [])
    XCTAssertEqual(layout, {
      var empty = SessionGridLayout()
      empty.mode = layout.mode
      return empty
    }())
  }
}

/// Pins the launch ordering `SessionGridModel.didLaunch` relies on: append, then reconcile, focuses the
/// new pane (after a reconcile has added an id, `append` is a no-op).
final class SessionGridLayoutLaunchOrderTests: XCTestCase {
  func testAppendThenReconcileFocusesTheLaunchedPane() {
    let existing = UUID()
    let launched = UUID()
    var layout = SessionGridLayout()
    layout.reconcile(liveIDs: [existing])

    layout.append(launched)
    layout.reconcile(liveIDs: [existing, launched])

    XCTAssertEqual(layout.focusedID, launched)
  }
}
