import AppKit
@testable import CorcAvatarHost
import XCTest

@MainActor
final class CorcFloatingDragFrameTests: XCTestCase {
  private let primary = CGRect(x: 0, y: 0, width: 3440, height: 1440)
  private let appKit = CGRect(x: 2928, y: 668, width: 139, height: 100)
  private let committed = CGRect(x: 2936, y: 669, width: 139, height: 100)

  func testMovingPanelFollowsItsCommittedPosition() {
    XCTAssertEqual(
      CorcFloatingDragFrame.resolvedPanelFrame(
        appKitFrame: appKit, windowServerBounds: committed, primaryScreenFrame: primary),
      CGRect(x: 2936, y: 671, width: 139, height: 100))
  }

  func testPanelAboveAndLeftOfPrimaryUsesPrimaryCoordinateSystem() {
    let secondary = CGRect(x: -1216, y: 1987, width: 139, height: 100)
    XCTAssertEqual(
      CorcFloatingDragFrame.resolvedPanelFrame(
        appKitFrame: secondary,
        windowServerBounds: CGRect(x: -1208, y: -650, width: 139, height: 100),
        primaryScreenFrame: primary),
      CGRect(x: -1208, y: 1990, width: 139, height: 100))
  }

  func testUnavailableGeometryAndAnEarlierSizeFallBackToAppKit() {
    let resized = CGRect(x: 2577, y: 668, width: 490, height: 163)
    for bounds in [nil, .zero, committed, CGRect(x: CGFloat.nan, y: 669, width: 490, height: 163)] as [CGRect?] {
      XCTAssertEqual(
        CorcFloatingDragFrame.resolvedPanelFrame(
          appKitFrame: resized, windowServerBounds: bounds, primaryScreenFrame: primary),
        resized)
    }
    XCTAssertEqual(
      CorcFloatingDragFrame.resolvedPanelFrame(
        appKitFrame: appKit, windowServerBounds: committed, primaryScreenFrame: nil),
      appKit)
    XCTAssertEqual(
      CorcFloatingDragFrame.resolvedPanelFrame(
        appKitFrame: resized, windowServerBounds: CGRect(x: 2585, y: 609, width: 490, height: 163),
        primaryScreenFrame: primary),
      CGRect(x: 2585, y: 668, width: 490, height: 163))
  }
}
