import Foundation
import XCTest

@testable import SessionPaneCore

final class PaneActionBannerTests: XCTestCase {
  private let a = UUID()
  private let b = UUID()

  private func banner(_ message: String, about id: UUID?) -> PaneActionBanner {
    var banner = PaneActionBanner()
    banner.show(message, about: id)
    return banner
  }

  func testShowKeepsTheMessageAndItsPane() {
    let banner = banner("Relaunch failed: gone", about: a)
    XCTAssertEqual(banner.message, "Relaunch failed: gone")
    XCTAssertEqual(banner.paneID, a)
  }

  func testShowingNilClearsTheBanner() {
    var banner = banner("Relaunch failed: gone", about: a)
    banner.show(nil, about: b)
    XCTAssertNil(banner.message)
    XCTAssertNil(banner.paneID)
  }

  func testDismissClearsTheBanner() {
    var banner = banner("Relaunch failed: gone", about: a)
    banner.dismiss()
    XCTAssertNil(banner.message)
  }

  func testClosingThePaneClearsItsMessage() {
    var banner = banner("Relaunch failed: gone", about: a)
    banner.reconcile(liveIDs: [b])
    XCTAssertNil(banner.message)
  }

  func testClosingEveryPaneClearsItsMessage() {
    var banner = banner("Relaunch failed: gone", about: a)
    banner.reconcile(liveIDs: [])
    XCTAssertNil(banner.message)
  }

  func testTheMessageStaysWhileItsPaneIsLive() {
    var banner = banner("Relaunch failed: gone", about: a)
    banner.reconcile(liveIDs: [b, a])
    XCTAssertEqual(banner.message, "Relaunch failed: gone")
  }

  func testAMessageAboutNoPaneSurvivesReconcile() {
    var banner = banner("Could not save", about: nil)
    banner.reconcile(liveIDs: [])
    XCTAssertEqual(banner.message, "Could not save")
  }
}
