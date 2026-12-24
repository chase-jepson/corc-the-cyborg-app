import XCTest

@testable import GitPanelCore

/// Review 2026-09-30: a slow diff for file A failed after Chase selected file B. It posted A's error
/// and blanked B's diff. Only the newest load's result — its diff or its error — may land.
final class LatestLoadTests: XCTestCase {
  func testALoadStartedBeforeAnotherSelectionIsDropped() {
    var loads = LatestLoad()
    let fileA = loads.begin()
    let fileB = loads.begin()
    XCTAssertTrue(loads.isLatest(fileB), "B's diff lands")
    XCTAssertFalse(loads.isLatest(fileA), "A's late diff or error is dropped")
  }

  /// A, then B, then A again: the first load of A is as stale as B's. Comparing selections would let
  /// it land — a late error for A over the diff of A that did load.
  func testReselectingAFileStillDropsItsEarlierLoad() {
    var loads = LatestLoad()
    let firstA = loads.begin()
    let fileB = loads.begin()
    let secondA = loads.begin()
    XCTAssertFalse(loads.isLatest(firstA))
    XCTAssertFalse(loads.isLatest(fileB))
    XCTAssertTrue(loads.isLatest(secondA))
  }

  func testTheOnlyLoadLands() {
    var loads = LatestLoad()
    let only = loads.begin()
    XCTAssertTrue(loads.isLatest(only))
  }
}
