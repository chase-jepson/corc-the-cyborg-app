import PlaybookCore
import XCTest

final class PlaybookNoticeCategoryTests: XCTestCase {
  /// A playbook result posted while CommandOS is frontmost must still show (plan D2); every other
  /// category keeps its own rule.
  func testOnlyThePlaybookCategoryShowsWhileFrontmost() {
    XCTAssertTrue(PlaybookNoticeCategory.showsWhileFrontmost(PlaybookNoticeCategory.identifier))

    for other in ["", "commandos.agent-notice", "commandos.usage-alert", "commandos.waiting-alert"] {
      XCTAssertFalse(PlaybookNoticeCategory.showsWhileFrontmost(other), other)
    }
  }
}
