import XCTest

@testable import FileWorkspaceCore

/// S7: what the slot at the end of an editor tab shows. The pointer wins, then unsaved edits, then
/// the active tab; any other tab shows nothing there.
final class EditorTabCloseSlotTests: XCTestCase {
  func testEveryCombinationOfHoveredActiveAndDirty() {
    let cases: [(hovered: Bool, active: Bool, dirty: Bool, slot: EditorTabCloseSlot)] = [
      (true, true, true, .closeButton),
      (true, true, false, .closeButton),
      (true, false, true, .closeButton),
      (true, false, false, .closeButton),
      (false, true, true, .unsavedDot),
      (false, false, true, .unsavedDot),
      (false, true, false, .closeButton),
      (false, false, false, .empty),
    ]
    for (hovered, active, dirty, slot) in cases {
      XCTAssertEqual(
        EditorTabCloseSlot.showing(isHovered: hovered, isActive: active, isDirty: dirty), slot,
        "hovered \(hovered), active \(active), dirty \(dirty)")
    }
  }

  func testOnlyTheCloseButtonTakesClicks() {
    XCTAssertTrue(EditorTabCloseSlot.closeButton.showsCloseButton)
    XCTAssertFalse(EditorTabCloseSlot.unsavedDot.showsCloseButton)
    XCTAssertFalse(EditorTabCloseSlot.empty.showsCloseButton)
    XCTAssertTrue(EditorTabCloseSlot.unsavedDot.showsUnsavedDot)
    XCTAssertFalse(EditorTabCloseSlot.closeButton.showsUnsavedDot)
    XCTAssertFalse(EditorTabCloseSlot.empty.showsUnsavedDot)
  }
}
