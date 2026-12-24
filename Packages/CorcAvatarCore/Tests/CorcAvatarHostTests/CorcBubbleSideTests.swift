import XCTest

@testable import CorcAvatarHost

/// The bubble goes around Corc; Corc never moves for the bubble (Chase, 2026-10-31: "he shouldn't move").
final class CorcBubbleSideTests: XCTestCase {
  private typealias Layout = CorcPanelLayout
  private let display = CGRect(x: 0, y: 70, width: 1440, height: 805)
  private let height = 100
  private let bubble = CGSize(width: 360, height: 300)

  private var avatarSize: CGSize { Layout.avatarSize(height: height) }

  /// An avatar whose bottom left corner is at `origin`.
  private func avatar(at origin: CGPoint) -> CGRect { CGRect(origin: origin, size: avatarSize) }

  private func place(
    _ avatar: CGRect, bubble: CGSize? = nil, displays: [CGRect]? = nil, keeping: Layout.Arrangement? = nil
  ) -> Layout.Placement {
    Layout.place(
      avatarHeight: height, bubbleContent: bubble ?? self.bubble, bubbleSize: .large, avatar: avatar,
      displays: displays ?? [display], keeping: keeping)
  }

  /// The box around Corc's art inside his frame (the nearest art at any height, per side): the bubble may overlap the
  /// clear margin of his frame (F-2) but never this.
  private func artBox(of frame: CGRect) -> CGRect {
    let left = Layout.leftArtClear * frame.width
    let right = Layout.rightArtClear * frame.width
    return CGRect(x: frame.minX + left, y: frame.minY, width: frame.width - left - right, height: frame.height)
  }

  /// The avatar's frame on screen after placing.
  private func avatarOnScreen(_ placement: Layout.Placement) -> CGRect {
    CGRect(origin: placement.panelFrame.origin + placement.geometry.avatarOrigin, size: placement.geometry.avatar)
  }

  private func bubbleOnScreen(_ placement: Layout.Placement) -> CGRect {
    CGRect(origin: placement.panelFrame.origin + placement.geometry.bubbleOrigin, size: placement.geometry.bubble)
  }

  /// Every guard: the avatar is where he was, the bubble is inside the display, and the two do not overlap.
  private func assertSound(
    _ placement: Layout.Placement, avatar: CGRect, display: CGRect? = nil, _ note: String, line: UInt = #line
  ) {
    XCTAssertEqual(avatarOnScreen(placement), avatar, "\(note): the avatar moved", line: line)
    guard placement.geometry.hasBubble else { return XCTFail("\(note): no bubble", line: line) }
    let box = bubbleOnScreen(placement)
    XCTAssertTrue((display ?? self.display).contains(box), "\(note): bubble \(box) is off the display", line: line)
    XCTAssertFalse(box.intersects(artBox(of: avatar)), "\(note): bubble covers Corc's art", line: line)
  }

  func testInTheMiddleOfTheDisplayTheBubbleIsLeftAndBottomAlignedAsBefore() {
    let corc = avatar(at: CGPoint(x: 700, y: 300))
    let placement = place(corc)
    XCTAssertEqual(placement.arrangement, Layout.Arrangement(side: .left, vertical: .bottom))
    assertSound(placement, avatar: corc, "middle")
    XCTAssertEqual(bubbleOnScreen(placement).minY, corc.minY + Layout.mouthOffset(avatarHeight: corc.height))
    XCTAssertEqual(bubbleOnScreen(placement).maxX + Layout.gap(side: .left, vertical: .bottom, avatarWidth: corc.width), corc.minX)
  }

  func testAtTheLeftEdgeTheBubbleOpensOnTheRightAndCorcStays() {
    let corc = avatar(at: CGPoint(x: 24, y: 300))
    let placement = place(corc)
    XCTAssertEqual(placement.arrangement?.side, .right)
    assertSound(placement, avatar: corc, "left edge")
    XCTAssertEqual(bubbleOnScreen(placement).minX, corc.maxX + Layout.gap(side: .right, vertical: .bottom, avatarWidth: corc.width))
  }

  func testAtTheTopEdgeTheBubbleHangsDownAndCorcStays() {
    let corc = avatar(at: CGPoint(x: 700, y: display.maxY - avatarSize.height - 10))
    let placement = place(corc)
    XCTAssertEqual(placement.arrangement?.vertical, .top)
    assertSound(placement, avatar: corc, "top edge")
    XCTAssertEqual(bubbleOnScreen(placement).maxY, corc.maxY, "top aligned")
  }

  func testInTheTopLeftCornerTheBubbleIsRightAndTopAligned() {
    let corc = avatar(at: CGPoint(x: 10, y: display.maxY - avatarSize.height - 10))
    let placement = place(corc)
    XCTAssertEqual(placement.arrangement, Layout.Arrangement(side: .right, vertical: .top))
    assertSound(placement, avatar: corc, "top left corner")
  }

  func testAtTheBottomRightCornerNothingMovesAndTheBubbleStaysLeftAndUp() {
    let corc = avatar(at: CGPoint(x: display.maxX - 24 - avatarSize.width, y: display.minY + 24))
    let placement = place(corc)
    XCTAssertEqual(placement.arrangement, Layout.Arrangement())
    assertSound(placement, avatar: corc, "bottom right")
  }

  func testADisplayNarrowerThanTheBubbleNarrowsTheBubbleNotCorc() {
    let narrow = CGRect(x: 0, y: 0, width: 400, height: 800)
    let corc = avatar(at: CGPoint(x: 200, y: 300))
    let placement = place(corc, displays: [narrow])
    assertSound(placement, avatar: corc, display: narrow, "narrow display")
    XCTAssertLessThan(placement.geometry.bubble.width, bubble.width, "narrowed to the room")
  }

  func testWhenNeitherSideFitsTheSideWithMoreRoomWinsAndTheBubbleIsNarrowed() {
    let narrow = CGRect(x: 0, y: 0, width: 400, height: 800)
    let nearLeft = avatar(at: CGPoint(x: 60, y: 300))
    XCTAssertEqual(place(nearLeft, displays: [narrow]).arrangement?.side, .right)
    let nearRight = avatar(at: CGPoint(x: 200, y: 300))
    XCTAssertEqual(place(nearRight, displays: [narrow]).arrangement?.side, .left)
  }

  func testATallBubbleInAShortDisplayIsShortenedNotMovingCorc() {
    let short = CGRect(x: 0, y: 0, width: 1440, height: 200)
    let corc = avatar(at: CGPoint(x: 700, y: 50))
    let placement = place(corc, displays: [short])
    assertSound(placement, avatar: corc, display: short, "short display")
    XCTAssertLessThan(placement.geometry.bubble.height, bubble.height)
  }

  func testTwoDisplaysSideBySideWithCorcAtTheInnerEdgeKeepsTheBubbleOnHisDisplay() {
    let second = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
    let corc = avatar(at: CGPoint(x: 1440 + 10, y: 300))
    let placement = place(corc, displays: [display, second])
    XCTAssertEqual(placement.arrangement?.side, .right, "the left side is on the other display")
    assertSound(placement, avatar: corc, display: second, "inner edge")
    let atInnerEdgeOfFirst = avatar(at: CGPoint(x: 1440 - 10 - avatarSize.width, y: 300))
    let other = place(atInnerEdgeOfFirst, displays: [display, second])
    assertSound(other, avatar: atInnerEdgeOfFirst, display: display, "inner edge of the first display")
  }

  func testDockedInANarrowWindowAtTheLeftOfTheDisplayOpensRight() {
    let workspace = CGRect(x: 0, y: 100, width: 300, height: 400)
    let corc = CGRect(origin: .zero, size: avatarSize)
    let anchor = Layout.dockAnchor(workspaceFrame: workspace)
    let docked = Layout.frame(size: corc.size, anchoredAt: anchor)
    let placement = place(docked)
    assertSound(placement, avatar: docked, "docked, narrow window")
    XCTAssertEqual(placement.arrangement?.side, .right)
  }

  func testTheAvatarIsTheSameWithAndWithoutTheBubbleAtEveryEdge() {
    let spots = [
      CGPoint(x: 0, y: 70), CGPoint(x: 5, y: 700), CGPoint(x: 700, y: 760), CGPoint(x: 1300, y: 760),
      CGPoint(x: 1300, y: 70), CGPoint(x: 700, y: 400),
    ]
    for spot in spots {
      let corc = avatar(at: spot)
      let without = Layout.place(
        avatarHeight: height, bubbleContent: nil, avatar: corc, displays: [display], keeping: nil)
      XCTAssertEqual(without.panelFrame, corc, "no bubble: the panel is the avatar")
      assertSound(place(corc), avatar: corc, "spot \(spot)")
    }
  }

  func testTheChosenSideIsKeptWhileItFitsAndFlipsOnlyWhenItWouldLeaveTheDisplay() {
    let corc = avatar(at: CGPoint(x: 560, y: 300))
    // Opened on the right of a corner-ish spot: 560 leaves 560 - 8 = 552 on the left, so left fits a 360 bubble.
    let keptRight = place(corc, keeping: Layout.Arrangement(side: .right, vertical: .bottom))
    XCTAssertEqual(keptRight.arrangement?.side, .right, "right fits, so it stays right although left fits too")
    assertSound(keptRight, avatar: corc, "kept right")
    let tooTight = avatar(at: CGPoint(x: 1300, y: 300))
    let flipped = place(tooTight, keeping: Layout.Arrangement(side: .right, vertical: .bottom))
    XCTAssertEqual(flipped.arrangement?.side, .left, "right no longer fits")
    assertSound(flipped, avatar: tooTight, "flipped")
    let keptDown = place(corc, keeping: Layout.Arrangement(side: .left, vertical: .top))
    XCTAssertEqual(keptDown.arrangement?.vertical, .top)
  }

  func testAGrowingBubbleKeepsItsSideWhileTheAnswerStreams() {
    // Mid-display both sides fit at every width, so only `keeping` holds the right side.
    let corc = avatar(at: CGPoint(x: 600, y: 300))
    var arrangement: Layout.Arrangement? = Layout.Arrangement(side: .right, vertical: .top)
    for width in stride(from: 100.0, through: 360.0, by: 40.0) {
      let placement = place(corc, bubble: CGSize(width: width, height: 80), keeping: arrangement)
      arrangement = placement.arrangement
      XCTAssertEqual(placement.arrangement, Layout.Arrangement(side: .right, vertical: .top), "width \(width)")
      XCTAssertEqual(avatarOnScreen(placement), corc, "width \(width)")
    }
  }

  func testNoBubbleForgetsTheArrangement() {
    let corc = avatar(at: CGPoint(x: 24, y: 300))
    let closed = place(corc, bubble: CGSize(width: 1, height: 1), keeping: Layout.Arrangement(side: .right, vertical: .top))
    XCTAssertNil(closed.arrangement)
    XCTAssertEqual(closed.panelFrame, corc)
  }

  func testBothSidesGiveCorcTheSameAvatarCellInsideThePanel() {
    for side in [Layout.BubbleSide.left, .right] {
      for vertical in [Layout.BubbleVertical.bottom, .top] {
        let geometry = Layout.geometry(
          avatarHeight: height, bubbleContent: CGSize(width: 200, height: 250), bubbleSize: .large,
          arrangement: Layout.Arrangement(side: side, vertical: vertical))
        let avatarBox = CGRect(origin: geometry.avatarOrigin, size: geometry.avatar)
        let bubbleBox = CGRect(origin: geometry.bubbleOrigin, size: geometry.bubble)
        XCTAssertTrue(CGRect(origin: .zero, size: geometry.panel).contains(avatarBox), "\(side) \(vertical)")
        XCTAssertTrue(CGRect(origin: .zero, size: geometry.panel).contains(bubbleBox), "\(side) \(vertical)")
        XCTAssertFalse(artBox(of: avatarBox).intersects(bubbleBox), "\(side) \(vertical): the bubble covers his art")
        XCTAssertEqual(avatarBox.width + Layout.gap(side: side, vertical: vertical, avatarWidth: avatarBox.width) + bubbleBox.width, geometry.panel.width)
      }
    }
  }
}

private func + (lhs: CGPoint, rhs: CGPoint) -> CGPoint { CGPoint(x: lhs.x + rhs.x, y: lhs.y + rhs.y) }

// MARK: - The cap does not stick, and only limits when it must

extension CorcBubbleSideTests {
  func testABubbleNarrowedBeforeGoesToTheSideWhereItFitsInFull() {
    // Left room 340 (a 360 bubble does not fit), right room huge. Measured 300 = the old cap: it was narrowed.
    let corc = avatar(at: CGPoint(x: 340 + Layout.gap(side: .left, vertical: .bottom, avatarWidth: avatarSize.width), y: 300))
    let sticky = place(
      corc, bubble: CGSize(width: 300, height: 80), keeping: Layout.Arrangement(side: .left, vertical: .bottom))
    XCTAssertEqual(sticky.arrangement?.side, .left, "without the history, 300 fits left")
    let placed = Layout.place(
      avatarHeight: height, bubbleContent: CGSize(width: 300, height: 80), bubbleSize: .large, avatar: corc,
      displays: [display], keeping: Layout.Arrangement(side: .left, vertical: .bottom),
      previousCap: CGSize(width: 300, height: 400))
    XCTAssertEqual(placed.arrangement?.side, .right, "it was narrowed, so the side is chosen for the full size")
    XCTAssertNil(placed.maxBubble, "and nothing limits it there")
    XCTAssertEqual(avatarOnScreen(placed), corc)
  }

  func testTheHostGetsACapOnlyWhenItLimitsTheBubble() {
    XCTAssertNil(place(avatar(at: CGPoint(x: 700, y: 300))).maxBubble, "room to spare: no cap")
    let narrow = CGRect(x: 0, y: 0, width: 400, height: 800)
    let tight = place(avatar(at: CGPoint(x: 200, y: 300)), displays: [narrow])
    XCTAssertNotNil(tight.maxBubble)
    XCTAssertLessThan(tight.maxBubble?.width ?? 999, Layout.BubbleSize.large.limit.width)
  }

  func testTheFirstSpotOfANeverDraggedCorcIsRememberedOnlyWhileThereIsADisplay() {
    let screen = Layout.Screen(frame: display, visibleFrame: display)
    let corc = avatar(at: CGPoint(x: 700, y: 300))
    let corner = Layout.corner(of: corc)
    XCTAssertEqual(Layout.restingSpot(current: nil, saved: nil, avatar: corc, screens: [screen]), corner)
    XCTAssertNil(Layout.restingSpot(current: nil, saved: nil, avatar: corc, screens: []), "no display: nothing remembered")
    XCTAssertEqual(
      Layout.restingSpot(current: CGPoint(x: 5, y: 5), saved: nil, avatar: corc, screens: [screen]), CGPoint(x: 5, y: 5),
      "an earlier spot is kept")
    XCTAssertNil(Layout.restingSpot(current: nil, saved: CGPoint(x: 9, y: 9), avatar: corc, screens: [screen]), "a saved spot needs no memory")
  }
}

// MARK: - The cap binds only when it must (hysteresis)

extension CorcBubbleSideTests {
  /// Closing a capped bubble while hidden clears its arrangement. A short new bubble in the same room
  /// must be measured afresh, instead of inheriting the old bubble's cap hysteresis.
  func testANewBubbleAfterHiddenCloseDoesNotInheritThePreviousCap() {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 415 + Layout.mouthOffset(avatarHeight: CGFloat(height)))
    let corc = avatar(at: CGPoint(x: 700, y: 0))
    let short = CGSize(width: 300, height: 250)
    let stale = Layout.place(
      avatarHeight: height, bubbleContent: short, bubbleSize: .large, avatar: corc, displays: [screen],
      keeping: nil, previousCap: CGSize(width: CGFloat.infinity, height: 380))
    let reopened = Layout.place(
      avatarHeight: height, bubbleContent: short, bubbleSize: .large, avatar: corc, displays: [screen],
      keeping: nil, previousCap: nil)
    XCTAssertNotNil(stale.maxBubble, "the old cap would keep the new bubble squeezed")
    XCTAssertNil(reopened.maxBubble, "a new bubble fits the room without the old cap")
  }

  /// Upper half of the display: 375 pt of room above Corc. An ask plus the open question field measures ~306.
  func testABubbleThatFitsItsRoomGetsNoCapAndKeepsFullSizes() {
    let corc = avatar(at: CGPoint(x: 700, y: display.maxY - 375 - 0))  // up room = maxY - minY = 375
    let placed = place(corc, bubble: CGSize(width: 340, height: 306))
    XCTAssertNil(placed.maxBubble, "it fits: no cap, so the budget never squeezes it")
    XCTAssertEqual(placed.geometry.bubble, CGSize(width: 340, height: 306))
    XCTAssertEqual(placed.arrangement?.vertical, .bottom)
  }

  func testACappedBubbleStaysCappedUntilTheRoomReachesTheLimitThenStaysUncapped() {
    // Corc sits at the bottom of a display H + mouth offset high: the room above his mouth line is H.
    let limit = Layout.BubbleSize.large.limit
    var previous: CGSize?
    var measured = CGSize(width: 340, height: 500)  // wants more than the room
    var arrangement: Layout.Arrangement?
    func step(_ roomHeight: CGFloat) -> Layout.Placement {
      let screen = CGRect(x: 0, y: 0, width: 1440, height: roomHeight + Layout.mouthOffset(avatarHeight: CGFloat(height)))
      let corc = avatar(at: CGPoint(x: 700, y: 0))
      let placed = Layout.place(
        avatarHeight: height, bubbleContent: measured, bubbleSize: .large, avatar: corc, displays: [screen],
        keeping: arrangement, previousCap: previous)
      previous = placed.maxBubble
      arrangement = placed.arrangement
      return placed
    }
    for room in [300.0, 340, 380, 410] {
      let placed = step(room)
      XCTAssertNotNil(placed.maxBubble, "room \(room) is below the limit: capped")
      measured = CGSize(width: 340, height: (placed.maxBubble?.height ?? 500) - 20)  // slack under the cap
    }
    // Still capped when the bubble fits with slack and the room is just under the limit (a plain `fits` would uncap).
    XCTAssertNotNil(step(415).maxBubble, "capped stays capped below the limit")
    for round in 0..<5 {
      XCTAssertNil(step(limit.height).maxBubble, "round \(round): uncapped at the limit, and stays uncapped")
      measured = CGSize(width: 340, height: 400)  // now measured at full size, below the room
    }
  }
}

// MARK: - The measure/place loop, and a cap that binds on one axis

extension CorcBubbleSideTests {
  /// The review's oscillation: a capped bubble measures 260 x 212 (`.standard`), an uncapped one 260 x 364 (`.large`).
  /// The size is re-picked on every pass by the REAL `CorcBubbleMeasure.size(for:)`, as the app does.
  @MainActor
  func testRepeatedMeasureAndPlaceThroughTheRealSizePickerDoesNotFlap() {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 363)
    let corc = avatar(at: CGPoint(x: 700, y: 0))
    var previous: CGSize?
    var arrangement: Layout.Arrangement?
    var capped: [Bool] = []
    var measured = CGSize(width: 260, height: 364)
    for _ in 0..<8 {
      let size = CorcBubbleMeasure.size(for: measured)
      let placed = Layout.place(
        avatarHeight: height, bubbleContent: measured, bubbleSize: size, avatar: corc, displays: [screen],
        keeping: arrangement, previousCap: previous)
      previous = placed.maxBubble
      arrangement = placed.arrangement
      capped.append(placed.maxBubble != nil)
      measured = placed.maxBubble != nil ? CGSize(width: 260, height: 212) : CGSize(width: 260, height: 364)
    }
    XCTAssertEqual(Set(capped).count, 1, "the cap never flips: \(capped)")
  }

  func testACapThatBindsOnWidthAloneLeavesTheHeightUnbounded() {
    let small = CGRect(x: 0, y: 0, width: 780, height: 900)  // both rooms (309, 349) are under 360 with the F-2 overlap
    let corc = avatar(at: CGPoint(x: 300, y: 400))
    let placed = place(corc, displays: [small])
    let cap = try? XCTUnwrap(placed.maxBubble)
    XCTAssertNotNil(cap)
    XCTAssertLessThan(cap?.width ?? .infinity, bubble.width, "the width binds")
    XCTAssertTrue(cap?.height.isInfinite ?? false, "and the height is not limited by it")
    assertSound(placed, avatar: corc, display: small, "width-only cap")
    XCTAssertEqual(placed.geometry.bubble.height, bubble.height)
  }
}
