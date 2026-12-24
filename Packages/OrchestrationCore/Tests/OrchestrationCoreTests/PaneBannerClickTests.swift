import Foundation
@testable import OrchestrationCore
import XCTest

/// F1 #3 — where every banner button goes (review-f1 B2).
final class PaneBannerClickTests: XCTestCase {
  /// ⟲ Each action, once: the grid opens a sheet for Show Handoff and Show Details, focuses the cell for
  /// Show Pane, takes the banner off the board for Dismiss ("Do Nothing"), and hands the rest to the seam.
  func testEveryBannerActionGoesWhereItShould() {
    let expected: [(AutomationBannerAction, PaneBannerClick)] = [
      (.rotateNow, .perform(.rotateNow)),
      (.notNow, .perform(.notNow)),
      (.rotateAnyway, .perform(.rotateAnyway)),
      (.cancelRotation, .perform(.cancelRotation)),
      (.showHandoff, .openSheet(.handoff)),
      (.tryAgain, .perform(.tryAgain)),
      (.showDetails, .openSheet(.history)),
      (.startFreshSession, .perform(.startFreshSession)),
      (.handOffNow, .perform(.handOffNow)),
      (.showPane, .focusAndPerform(.showPane)),
      (.keepDelivering, .perform(.keepDelivering)),
      (.turnOnUsage, .perform(.turnOnUsage)),
      (.dismiss, .dismiss(.limit)),
    ]
    for (action, click) in expected {
      XCTAssertEqual(PaneBannerClick.of(action, on: .limit), click, "\(action)")
    }
  }

  /// Dismiss clears the banner of the source that published it.
  func testDismissNamesTheBannersOwnSource() {
    for source in PaneAutomationSource.allCases {
      XCTAssertEqual(PaneBannerClick.of(.dismiss, on: source), .dismiss(source))
    }
  }
}
