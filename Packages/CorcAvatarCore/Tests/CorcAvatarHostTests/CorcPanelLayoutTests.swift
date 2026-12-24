import XCTest

@testable import CorcAvatarHost

final class CorcPanelLayoutTests: XCTestCase {
  func testTheThreeAvatarSizesKeepTheViewBoxAspect() {
    for (points, width) in [(64, 89), (100, 139), (150, 208)] {
      let size = CorcPanelLayout.avatarSize(height: points)
      XCTAssertEqual(size.height, CGFloat(points))
      XCTAssertEqual(size.width, CGFloat(width), "\(points) pt high")
    }
  }

  func testNoBubbleMeansThePanelIsJustTheAvatar() {
    for points in [64, 100, 150] {
      let geometry = CorcPanelLayout.geometry(avatarHeight: points, bubbleContent: nil)
      XCTAssertEqual(geometry.panel, geometry.avatar)
      XCTAssertFalse(geometry.hasBubble)
      XCTAssertEqual(geometry.avatarOrigin, .zero)
    }
    XCTAssertFalse(CorcPanelLayout.geometry(avatarHeight: 100, bubbleContent: CGSize(width: 10, height: 10)).hasBubble, "a sliver is no bubble")
  }

  func testTheBubbleSitsLeftOfTheAvatarBottomAligned() {
    let leftGap = CorcPanelLayout.gap(side: .left, vertical: .bottom, avatarWidth: 139)
    XCTAssertEqual(leftGap, -9, "F-2: half of the old head gap at Medium")
    let geometry = CorcPanelLayout.geometry(avatarHeight: 100, bubbleContent: CGSize(width: 200, height: 60), bubbleSize: .standard)
    XCTAssertEqual(geometry.bubble, CGSize(width: 200, height: 60))
    XCTAssertEqual(geometry.panel, CGSize(width: 200 + leftGap + 139, height: 113))  // 53 (mouth line) + 60; the gap is negative: the bubble overlaps his frame margin
    XCTAssertEqual(geometry.bubbleOrigin, CGPoint(x: 0, y: CorcPanelLayout.mouthOffset(avatarHeight: 100)))
    XCTAssertEqual(geometry.avatarOrigin, CGPoint(x: 200 + leftGap, y: 0))
  }

  func testATallBubbleMakesThePanelTallerAndTheAvatarStaysAtTheBottom() {
    let geometry = CorcPanelLayout.geometry(avatarHeight: 64, bubbleContent: CGSize(width: 300, height: 180), bubbleSize: .large)
    XCTAssertEqual(geometry.panel.height, 180 + CorcPanelLayout.mouthOffset(avatarHeight: 64))
    XCTAssertEqual(geometry.avatarOrigin.y, 0)
  }

  func testTheTwoBubbleSizesClampWhatTheContentMeasures() {
    let huge = CGSize(width: 900, height: 900)
    let standard = CorcPanelLayout.geometry(avatarHeight: 100, bubbleContent: huge, bubbleSize: .standard)
    let large = CorcPanelLayout.geometry(avatarHeight: 100, bubbleContent: huge, bubbleSize: .large)
    XCTAssertEqual(standard.bubble, CorcPanelLayout.BubbleSize.standard.limit)
    XCTAssertEqual(large.bubble, CorcPanelLayout.BubbleSize.large.limit)
    XCTAssertGreaterThan(large.panel.width, standard.panel.width)
  }

  func testFramesAnchorAtTheBottomRightCorner() {
    let frame = CorcPanelLayout.frame(size: CGSize(width: 300, height: 120), anchoredAt: CGPoint(x: 1000, y: 40))
    XCTAssertEqual(frame, CGRect(x: 700, y: 40, width: 300, height: 120))
    let narrow = CorcPanelLayout.frame(size: CGSize(width: 139, height: 100), anchoredAt: CGPoint(x: 1000, y: 40))
    XCTAssertEqual(narrow.maxX, frame.maxX, "the corner stays when the bubble goes")
  }

  func testTheDockAnchorIsInsideTheWorkspaceWindowsBottomRight() {
    let anchor = CorcPanelLayout.dockAnchor(workspaceFrame: CGRect(x: 100, y: 200, width: 1280, height: 820))
    XCTAssertEqual(anchor, CGPoint(x: 1364, y: 216))
  }

  func testAFrameIsClampedIntoTheNearestDisplay() {
    let main = CGRect(x: 0, y: 0, width: 1440, height: 875)
    let side = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
    let panel = CGSize(width: 300, height: 120)
    // Past the right edge of the main display and overlapping nothing else.
    let beyond = CorcPanelLayout.clamped(CGRect(origin: CGPoint(x: -500, y: 100), size: panel), toDisplays: [main])
    XCTAssertEqual(beyond.origin, CGPoint(x: 0, y: 100))
    // Mostly on the second display: stays there.
    let onSide = CorcPanelLayout.clamped(CGRect(origin: CGPoint(x: 3300, y: 1000), size: panel), toDisplays: [main, side])
    XCTAssertEqual(onSide.maxX, side.maxX)
    XCTAssertEqual(onSide.maxY, side.maxY)
    // Wholly off every display: pulled to the closest.
    let far = CorcPanelLayout.clamped(CGRect(origin: CGPoint(x: 9000, y: -4000), size: panel), toDisplays: [main, side])
    XCTAssertTrue(side.contains(far))
    XCTAssertEqual(CorcPanelLayout.clamped(CGRect(x: 5, y: 5, width: 10, height: 10), toDisplays: []), CGRect(x: 5, y: 5, width: 10, height: 10))
  }

  func testASavedSpotOnADisplayThatIsGoneIsNotOnADisplay() {
    let main = CGRect(x: 0, y: 0, width: 1440, height: 875)
    XCTAssertTrue(CorcPanelLayout.isOnADisplay(CGPoint(x: 1000, y: 100), displays: [main]))
    XCTAssertFalse(CorcPanelLayout.isOnADisplay(CGPoint(x: 2000, y: 100), displays: [main]))
  }

  // MARK: - The floating spot (L4)

  /// A 1440 by 900 display with the menu bar (25 pt) and a Dock at the bottom (70 pt), and a second display.
  private let main = CorcPanelLayout.Screen(
    frame: CGRect(x: 0, y: 0, width: 1440, height: 900), visibleFrame: CGRect(x: 0, y: 70, width: 1440, height: 805))
  private let side = CorcPanelLayout.Screen(
    frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), visibleFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1055))
  private let panel = CGSize(width: 139, height: 100)

  /// ⟲ A saved corner over the Dock is NOT a display that is gone: the panel stays at that spot, moved up just clear
  /// of the Dock, never sent back to the first floating spot.
  func testASavedCornerOverTheDockStaysAndIsClampedClearOfIt() {
    let saved = CGPoint(x: 700, y: 30)
    let frame = CorcPanelLayout.floatingFrame(size: panel, saved: saved, screens: [main, side], mainVisibleFrame: main.visibleFrame)
    XCTAssertEqual(frame.maxX, 700, "the saved spot's x is kept")
    XCTAssertEqual(frame.minY, 70, "clamped just above the Dock")
  }

  /// ⟲ A saved corner on a display that is gone falls back to the main display's first spot.
  func testASavedCornerOnADisplayThatIsGoneFallsBackToTheFirstSpot() {
    let frame = CorcPanelLayout.floatingFrame(
      size: panel, saved: CGPoint(x: 2500, y: 400), screens: [main], mainVisibleFrame: main.visibleFrame)
    XCTAssertEqual(CGPoint(x: frame.maxX, y: frame.minY), CorcPanelLayout.defaultFloatingAnchor(visibleFrame: main.visibleFrame))
    let none = CorcPanelLayout.floatingFrame(size: panel, saved: nil, screens: [main, side], mainVisibleFrame: main.visibleFrame)
    XCTAssertEqual(none, frame, "no saved spot: the first spot")
  }

  /// ⟲ During a drag the panel keeps its current corner, whatever the saved spot: a bubble measure in the middle of
  /// the drag changes only its size. After the drag ends, placing uses the saved spot again (the drag's end saved
  /// the new corner).
  func testDuringADragThePanelKeepsItsCurrentCornerAndOnlyItsSizeChanges() {
    let current = CGRect(x: 900, y: 400, width: 139, height: 100)
    let grown = CGSize(width: 400, height: 140)
    let frame = CorcPanelLayout.floatingFrame(
      size: grown, saved: CGPoint(x: 700, y: 30), screens: [main, side], mainVisibleFrame: main.visibleFrame,
      dragging: current)
    XCTAssertEqual(CGPoint(x: frame.maxX, y: frame.minY), CGPoint(x: current.maxX, y: current.minY), "no snap back")
    XCTAssertEqual(frame.size, grown)

    let endCorner = CGPoint(x: 1200, y: 300)
    let after = CorcPanelLayout.floatingFrame(
      size: grown, saved: endCorner, screens: [main, side], mainVisibleFrame: main.visibleFrame, dragging: nil)
    XCTAssertEqual(CGPoint(x: after.maxX, y: after.minY), endCorner, "after the drag: the saved spot")
  }

  /// ⟲ D-L1 (review-u1 probe D2): a drag that ends with the corner off every display lands on the display it was
  /// dropped on, clamped, and the next placing keeps it there (never the first spot).
  func testADragEndingOffEveryDisplayLandsOnItsOwnDisplay() {
    let cases: [(corner: CGPoint, screens: [CorcPanelLayout.Screen], landing: CGPoint)] = [
      (CGPoint(x: 1500, y: 400), [main], CGPoint(x: 1440, y: 400)),  // past the right edge, one display
      (CGPoint(x: 3420, y: 500), [main, side], CGPoint(x: 3360, y: 500)),  // past the second display's right edge
      (CGPoint(x: 800, y: -20), [main, side], CGPoint(x: 800, y: 70)),  // below the main display: above the Dock
    ]
    for (corner, screens, landing) in cases {
      let dropped = CorcPanelLayout.frame(size: panel, anchoredAt: corner)
      let frame = CorcPanelLayout.droppedFrame(dropped, screens: screens)
      XCTAssertEqual(CorcPanelLayout.corner(of: frame), landing, "dropped at \(corner)")
      let next = CorcPanelLayout.floatingFrame(
        size: panel, saved: CorcPanelLayout.corner(of: frame), screens: screens, mainVisibleFrame: main.visibleFrame)
      XCTAssertEqual(next, frame, "the next placing keeps the spot the drag saved (dropped at \(corner))")
    }
  }

  /// A saved corner on the second display stays there.
  func testASavedCornerOnTheSecondDisplayStaysThere() {
    let saved = CGPoint(x: 3000, y: 500)
    let frame = CorcPanelLayout.floatingFrame(size: panel, saved: saved, screens: [main, side], mainVisibleFrame: main.visibleFrame)
    XCTAssertEqual(CGPoint(x: frame.maxX, y: frame.minY), saved)
  }

  func testTheDefaultFloatingSpotIsTheDisplaysBottomRightCorner() {
    let anchor = CorcPanelLayout.defaultFloatingAnchor(visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 850))
    XCTAssertEqual(anchor, CGPoint(x: 1416, y: 49))
  }
}
