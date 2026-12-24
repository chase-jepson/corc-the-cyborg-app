import SessionRotation
import XCTest
@testable import OrchestrationCore

final class RotationHistoryNoticeTests: XCTestCase {
  func testHistoryGetsTheExactReasonOfferedByShowDetails() throws {
    let failed = try XCTUnwrap(RotationBanners.display(
      RotationStatus(phase: .rolledBack, lastRollback: .noHandoff),
      facts: BannerCatalog.facts(), time: BannerCatalog.clock).banner)
    XCTAssertTrue(failed.buttons.contains { $0.action == .showDetails })
    XCTAssertEqual(RotationHistoryNotice.failure(in: [failed]), failed.text)
  }

  func testHistoryDoesNotPresentAnotherBannerAsARotationFailure() throws {
    let failed = try XCTUnwrap(RotationBanners.display(
      RotationStatus(phase: .rolledBack, lastRollback: .noHandoff),
      facts: BannerCatalog.facts(), time: BannerCatalog.clock).banner)
    let unrelated = PaneAutomationBanner(
      source: .messages, text: "Another notice", detail: .init(.messageLoop),
      buttons: [.init("Show Details", action: .showDetails)])
    XCTAssertNil(RotationHistoryNotice.failure(in: [unrelated]))
    XCTAssertEqual(RotationHistoryNotice.failure(in: [unrelated, failed]), failed.text)
  }

  func testHistoryDoesNotCallAnUnrelatedRotationBannerAFailure() throws {
    let pending = try XCTUnwrap(RotationBanners.display(
      RotationStatus(phase: .pending, reason: .context, wait: .askFirst),
      facts: BannerCatalog.facts(), time: BannerCatalog.clock).banner)
    XCTAssertNil(RotationHistoryNotice.failure(in: [pending]))
  }
}
