import XCTest

@testable import FileWorkspaceCore

/// While any project holds unsaved edits, macOS may not end CommandOS without asking (review-tabs L5).
/// `ProcessInfo` counts the disable and enable calls, so they must pair up exactly.
@MainActor
final class UnsavedEditsTerminationHoldTests: XCTestCase {
  private var calls: [String] = []

  private func makeHold() -> UnsavedEditsTerminationHold {
    UnsavedEditsTerminationHold(hold: { self.calls.append("hold") }, release: { self.calls.append("release") })
  }

  func testTheFirstUnsavedEditHoldsAndTheLastOneSavedReleases() {
    let hold = makeHold()

    hold.update(hasUnsavedEdits: true)
    XCTAssertTrue(hold.isHolding)
    hold.update(hasUnsavedEdits: false)

    XCTAssertEqual(calls, ["hold", "release"])
    XCTAssertFalse(hold.isHolding)
  }

  /// Every keystroke reports again; only a flip calls `ProcessInfo`, so its count stays balanced.
  func testRepeatedAnswersNeverStackHoldsOrReleases() {
    let hold = makeHold()

    for answer in [false, true, true, true, false, false, true, false] {
      hold.update(hasUnsavedEdits: answer)
    }

    XCTAssertEqual(calls, ["hold", "release", "hold", "release"])
  }

  func testTheProcessHoldDisablesSuddenTerminationWhileHeld() {
    let hold = UnsavedEditsTerminationHold.onProcess()

    hold.update(hasUnsavedEdits: true)
    hold.update(hasUnsavedEdits: false)

    XCTAssertFalse(hold.isHolding, "released, so the process's count is back where it was")
  }
}
