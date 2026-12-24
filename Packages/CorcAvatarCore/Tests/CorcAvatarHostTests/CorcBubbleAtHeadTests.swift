import XCTest

@testable import CorcAvatarHost

/// The bubble comes out of Corc's head, not his belly (Chase, 2026-11-02, F-2): a bottom aligned bubble has its
/// bottom edge at the mouth line. Corc never moves for it.
final class CorcBubbleAtHeadTests: XCTestCase {
  private typealias Layout = CorcPanelLayout
  private let display = CGRect(x: 0, y: 70, width: 1440, height: 805)

  private func corc(_ points: Int, at origin: CGPoint) -> CGRect {
    CGRect(origin: origin, size: Layout.avatarSize(height: points))
  }

  private func shifted(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }

  private func bubbleOnScreen(_ placed: Layout.Placement) -> CGRect {
    CGRect(origin: shifted(placed.panelFrame.origin, placed.geometry.bubbleOrigin), size: placed.geometry.bubble)
  }

  private func avatarOnScreen(_ placed: Layout.Placement) -> CGRect {
    CGRect(origin: shifted(placed.panelFrame.origin, placed.geometry.avatarOrigin), size: placed.geometry.avatar)
  }

  func testAShortBubbleSitsBesideHisHeadWithItsBottomAtTheMouthLine() {
    for side in [Layout.BubbleSide.left, .right] {
      let geometry = Layout.geometry(
        avatarHeight: 100, bubbleContent: CGSize(width: 200, height: 40), bubbleSize: .standard,
        arrangement: Layout.Arrangement(side: side, vertical: .bottom))
      let mouth = Layout.mouthOffset(avatarHeight: 100)
      XCTAssertEqual(geometry.bubbleOrigin.y, mouth, "\(side): bottom edge at the mouth line")
      XCTAssertEqual(mouth, 53)
      XCTAssertLessThanOrEqual(geometry.bubbleOrigin.y + geometry.bubble.height, geometry.avatar.height, "\(side): inside the top part of his frame")
      XCTAssertGreaterThan(geometry.bubbleOrigin.y, geometry.avatar.height / 2, "\(side): above his middle")
    }
  }

  func testAShortBubbleDoesNotMakeThePanelTallerThanCorc() {
    for points in [64, 100, 150] {
      let geometry = Layout.geometry(avatarHeight: points, bubbleContent: CGSize(width: 200, height: 30), bubbleSize: .standard)
      XCTAssertEqual(geometry.panel.height, CGFloat(points), "\(points) pt")
    }
  }

  func testATallBubbleGrowsUpFromTheMouthLine() {
    let geometry = Layout.geometry(avatarHeight: 100, bubbleContent: CGSize(width: 300, height: 200), bubbleSize: .large)
    XCTAssertEqual(geometry.bubbleOrigin.y, 53)
    XCTAssertEqual(geometry.panel.height, 253, "bubble plus the mouth offset")
    XCTAssertEqual(geometry.avatarOrigin.y, 0)
  }

  func testTopAlignedBubbleKeepsItsTopAtCorcsTop() {
    let geometry = Layout.geometry(
      avatarHeight: 100, bubbleContent: CGSize(width: 300, height: 200), bubbleSize: .large,
      arrangement: Layout.Arrangement(side: .left, vertical: .top))
    XCTAssertEqual(geometry.panel.height, 200)
    XCTAssertEqual(geometry.bubbleOrigin.y + geometry.bubble.height, geometry.avatarOrigin.y + geometry.avatar.height)
  }

  func testCorcNeverMovesForTheBubbleInEitherArrangement() {
    let spot = corc(100, at: CGPoint(x: 700, y: 300))
    for bubble in [CGSize(width: 200, height: 40), CGSize(width: 300, height: 200), CGSize(width: 300, height: 400)] {
      for keeping in [Layout.Arrangement(side: .left, vertical: .bottom), Layout.Arrangement(side: .right, vertical: .top)] {
        let placed = Layout.place(
          avatarHeight: 100, bubbleContent: bubble, bubbleSize: .large, avatar: spot, displays: [display], keeping: keeping)
        XCTAssertEqual(avatarOnScreen(placed), spot, "\(bubble) \(keeping)")
      }
    }
  }

  func testTheRoomAboveCountsFromTheMouthLineNotFromHisBottom() {
    // 330 pt above Corc's bottom: enough for a 300 pt bubble from his bottom, not from his mouth (277 pt).
    let spot = corc(100, at: CGPoint(x: 700, y: 300))
    let tight = CGRect(x: 0, y: 70, width: 1440, height: 300 + 330 - 70)
    let flipped = Layout.place(
      avatarHeight: 100, bubbleContent: CGSize(width: 340, height: 300), bubbleSize: .large, avatar: spot,
      displays: [tight], keeping: nil)
    XCTAssertEqual(flipped.arrangement?.vertical, .top, "no room above his mouth, room below: it flips")
    XCTAssertTrue(tight.contains(bubbleOnScreen(flipped)))

    // Same, but no room below either: the bubble stays bottom aligned and is capped to the room above the mouth.
    let squeezed = CGRect(x: 0, y: 300 - 20, width: 1440, height: 20 + 330)
    let capped = Layout.place(
      avatarHeight: 100, bubbleContent: CGSize(width: 340, height: 300), bubbleSize: .large, avatar: spot,
      displays: [squeezed], keeping: nil)
    XCTAssertEqual(capped.arrangement?.vertical, .bottom)
    XCTAssertEqual(capped.maxBubble?.height, 277)
    XCTAssertTrue(squeezed.contains(bubbleOnScreen(capped)), "the capped bubble stays on the display")
    XCTAssertTrue(squeezed.contains(capped.panelFrame), "and so does the panel")
  }

  func testTheMouthLineScalesWithSmallMediumAndLarge() {
    for points in [64, 100, 150] {
      let expected = (CGFloat(points) * Layout.mouthLine).rounded()
      let geometry = Layout.geometry(avatarHeight: points, bubbleContent: CGSize(width: 200, height: 60), bubbleSize: .standard)
      XCTAssertEqual(geometry.bubbleOrigin.y, expected, "\(points) pt")
      XCTAssertEqual(Layout.mouthOffset(avatarHeight: CGFloat(points)), expected)
    }
    XCTAssertEqual(Layout.mouthOffset(avatarHeight: 64), 34)
    XCTAssertEqual(Layout.mouthOffset(avatarHeight: 150), 80)
  }
}
