import AppKit
import XCTest

@testable import CorcAvatarHost

/// F-2 (#84), Chase 2026-11-02: "move [the bubble] closer to the corc avatar, maybe reduce the area between his head and
/// the bubble by 50%". The gap he sees is the bubble's gap plus the clear margin inside Corc's frame beside his head.
/// Every number below was measured from `corc-vector.svg` on its own (not read from `CorcPanelLayout`).
final class CorcBubbleGapTests: XCTestCase {
  private typealias Layout = CorcPanelLayout
  private let sizes = [64, 100, 150]
  private let frameUnits: CGFloat = 1664
  private let frameHeightUnits: CGFloat = 1199

  /// Clear distance, in frame units, from the frame's edge to the art across the head band (rows 250 to 563 from the top).
  private func headClear(_ side: Layout.BubbleSide) -> CGFloat { side == .left ? 311 : 284 }

  /// Per 50-row band from the top (rows [y, y + 50)): the nearest art's distance from the frame's left and right edge,
  /// in frame units. Bands 0 and 1150 hold no art on the left or right of the frame's edge that matters (antenna rows
  /// 51 to 250 sit at 1229/317 and beyond).
  private let bands: [(top: CGFloat, left: CGFloat, right: CGFloat)] = [
    (50, 1229, 317), (100, 1228, 316), (150, 1216, 330), (200, 545, 397), (250, 476, 390), (300, 446, 373),
    (350, 416, 352), (400, 389, 337), (450, 340, 317), (500, 315, 289), (550, 307, 280), (600, 308, 281),
    (650, 312, 291), (700, 274, 253), (750, 255, 235), (800, 254, 229), (850, 254, 224), (900, 232, 224),
    (950, 230, 224), (1000, 237, 230), (1050, 246, 246), (1100, 247, 247),
  ]

  private func width(_ height: Int) -> CGFloat { Layout.avatarSize(height: height).width }

  func testTheVisibleGapAcrossTheHeadIsHalfOfTheOldOneOnEachSideAtEverySize() {
    for height in sizes {
      let w = width(height)
      for side in [Layout.BubbleSide.left, .right] {
        let clear = headClear(side) / frameUnits * w
        let oldVisible = Layout.bubbleGap + clear
        let newVisible = clear + Layout.gap(side: side, vertical: .bottom, avatarWidth: w)
        XCTAssertEqual(newVisible, oldVisible / 2, accuracy: 0.5, "\(side) at \(height) pt: old \(oldVisible), new \(newVisible)")
        XCTAssertGreaterThan(newVisible, 0, "never zero")
      }
    }
  }

  /// The distance from the bubble's inner edge to the nearest art, over the bands a bubble spanning `rows` touches.
  private func nearestArt(
    side: Layout.BubbleSide, rows: ClosedRange<CGFloat>, gap: CGFloat, avatarWidth w: CGFloat
  ) -> CGFloat {
    let touched = bands.filter { $0.top + 50 > rows.lowerBound && $0.top <= rows.upperBound }
    let units = touched.map { side == .left ? $0.left : $0.right }.min() ?? .infinity
    return units / frameUnits * w + gap
  }

  /// The rows (from the top of the frame, in frame units) a bubble of `bubbleHeight` occupies in an arrangement.
  private func rows(vertical: Layout.BubbleVertical, height: Int, bubbleHeight: CGFloat) -> ClosedRange<CGFloat> {
    let geometry = Layout.geometry(
      avatarHeight: height, bubbleContent: CGSize(width: 200, height: bubbleHeight), bubbleSize: .large,
      arrangement: Layout.Arrangement(side: .left, vertical: vertical))
    let h = geometry.avatar.height
    let bottom = geometry.bubbleOrigin.y - geometry.avatarOrigin.y
    let top = bottom + geometry.bubble.height
    let toUnits = { (y: CGFloat) in (h - y) / h * self.frameHeightUnits }
    return max(toUnits(top), 0)...min(max(toUnits(bottom), 0), frameHeightUnits)
  }

  func testTheBubbleNeverCoversHisArtInEitherArrangementTallOrShort() {
    for height in sizes {
      let w = width(height)
      for side in [Layout.BubbleSide.left, .right] {
        for vertical in [Layout.BubbleVertical.bottom, .top] {
          for bubbleHeight in [CGFloat(24), 60, 220, 420] {
            let span = rows(vertical: vertical, height: height, bubbleHeight: bubbleHeight)
            let gap = Layout.gap(side: side, vertical: vertical, avatarWidth: w)
            let near = nearestArt(side: side, rows: span, gap: gap, avatarWidth: w)
            XCTAssertGreaterThanOrEqual(
              near, 1, "\(side) \(vertical) \(bubbleHeight) pt bubble at \(height) pt: \(near) pt from the art")
          }
        }
      }
    }
  }

  /// With the constants retuned too far the bubble still stops short of the art, in both arrangements.
  func testARetunedConstantStillStopsShortOfTheArt() {
    for height in sizes {
      let w = width(height)
      for side in [Layout.BubbleSide.left, .right] {
        for vertical in [Layout.BubbleVertical.bottom, .top] {
          let span: ClosedRange<CGFloat> = vertical == .bottom ? 0...563 : 0...frameHeightUnits
          let gap = Layout.gap(side: side, vertical: vertical, avatarWidth: w, kept: 0)
          let near = nearestArt(side: side, rows: span, gap: gap, avatarWidth: w)
          XCTAssertGreaterThanOrEqual(near, 1, "\(side) \(vertical) at \(height) pt kept 0: \(near) pt from the art")
        }
      }
    }
  }

  func testCorcsFrameIsTheSameOnBothSidesAndTheBubbleOverlapsOnlyHisClearMargin() {
    let display = CGRect(x: 0, y: 70, width: 1440, height: 805)
    for height in sizes {
      let size = Layout.avatarSize(height: height)
      for x in [CGFloat(700), 8] {  // middle: bubble left; near the left edge: bubble right
        let corc = CGRect(origin: CGPoint(x: x, y: 300), size: size)
        let placed = Layout.place(
          avatarHeight: height, bubbleContent: CGSize(width: 300, height: 200), bubbleSize: .large, avatar: corc,
          displays: [display], keeping: nil)
        let frame = CGRect(origin: placed.panelFrame.origin + placed.geometry.avatarOrigin, size: placed.geometry.avatar)
        XCTAssertEqual(frame, corc, "Corc did not move at \(height) pt, x \(x)")
        let bubble = CGRect(origin: placed.panelFrame.origin + placed.geometry.bubbleOrigin, size: placed.geometry.bubble)
        XCTAssertTrue(bubble.intersects(corc), "the bubble overlaps his frame (\(placed.arrangement!))")
        XCTAssertTrue(display.contains(bubble))
        XCTAssertEqual(placed.panelFrame.width, bubble.width + corc.width + Layout.gap(side: placed.arrangement!.side, vertical: placed.arrangement!.vertical, avatarWidth: size.width))
      }
    }
  }

  /// A bubble whose width exactly fills the room beside Corc fits, on the left and on the right, with the overlap.
  func testRoomAtTheScreenEdgesCountsTheOverlap() {
    let display = CGRect(x: 0, y: 70, width: 1440, height: 805)
    let size = Layout.avatarSize(height: 100)
    let leftGap = Layout.gap(side: .left, vertical: .bottom, avatarWidth: size.width)
    // Left room is exactly 300: a 300 bubble goes left (it fits only with the overlap; the old 8 gap left 292).
    let atLeft = CGRect(origin: CGPoint(x: 300 + leftGap, y: 300), size: size)
    let placedLeft = Layout.place(
      avatarHeight: 100, bubbleContent: CGSize(width: 300, height: 100), bubbleSize: .large, avatar: atLeft,
      displays: [display], keeping: nil)
    XCTAssertEqual(placedLeft.arrangement?.side, .left)
    XCTAssertNil(placedLeft.maxBubble, "it fits in full")
    XCTAssertEqual(placedLeft.geometry.bubble.width, 300)
    // One point less room and it flips to the right.
    let tight = CGRect(origin: CGPoint(x: 299 + leftGap, y: 300), size: size)
    XCTAssertEqual(
      Layout.place(
        avatarHeight: 100, bubbleContent: CGSize(width: 300, height: 100), bubbleSize: .large, avatar: tight,
        displays: [display], keeping: nil
      ).arrangement?.side, .right)
    // Right room exactly 300 when the left cannot take it.
    let rightGap = Layout.gap(side: .right, vertical: .bottom, avatarWidth: size.width)
    let atRight = CGRect(origin: CGPoint(x: display.maxX - 300 - rightGap - size.width, y: 300), size: size)
    let placedRight = Layout.place(
      avatarHeight: 100, bubbleContent: CGSize(width: 300, height: 100), bubbleSize: .large, avatar: atRight,
      displays: [CGRect(x: atRight.minX - 100, y: 70, width: 100 + atRight.width + 300 + rightGap, height: 805)], keeping: nil)
    XCTAssertEqual(placedRight.arrangement?.side, .right)
    XCTAssertNil(placedRight.maxBubble)
    let bubble = CGRect(origin: placedRight.panelFrame.origin + placedRight.geometry.bubbleOrigin, size: placedRight.geometry.bubble)
    XCTAssertEqual(bubble.maxX, atRight.maxX + rightGap + 300)
  }
}

private func + (lhs: CGPoint, rhs: CGPoint) -> CGPoint { CGPoint(x: lhs.x + rhs.x, y: lhs.y + rhs.y) }

/// A press where the bubble overlaps Corc's frame never reaches Corc; a press on his art does.
///
/// The assertions are on `interaction.hitTest` itself, not `content.hitTest`: the real host takes the hit on its
/// background, then SwiftUI's forwarding inside the host's `mouseDown` hit-tests the SIBLING beneath it (measured live,
/// 2026-11-02). So what matters is whether the interaction layer answers that second hit test.
@MainActor
final class CorcBubbleOverlapHitTests: XCTestCase {
  private typealias Layout = CorcPanelLayout
  private let display = CGRect(x: 0, y: 70, width: 1440, height: 805)

  private func lay(x: CGFloat, y: CGFloat, height: CGFloat) -> (content: CorcPanelContentView, placed: Layout.Placement) {
    _ = NSApplication.shared
    let content = CorcPanelContentView(avatarView: NSView(), bubbleView: NSView(), avatarHeight: 100)
    content.bubbleContent = CGSize(width: 300, height: height)
    let corc = CGRect(origin: CGPoint(x: x, y: y), size: Layout.avatarSize(height: 100))
    let placed = Layout.place(
      avatarHeight: 100, bubbleContent: content.bubbleContent, bubbleSize: .large, avatar: corc, displays: [display],
      keeping: nil)
    content.apply(placed)
    content.frame = CGRect(origin: .zero, size: placed.panelFrame.size)
    NSView(frame: content.frame).addSubview(content)
    content.layoutSubtreeIfNeeded()
    return (content, placed)
  }

  /// Bubble left and bottom, right and bottom, left and top, right and top.
  private var spots: [(x: CGFloat, y: CGFloat)] { [(700, 300), (8, 300), (700, display.maxY - 110), (8, display.maxY - 110)] }

  func testTheInteractionLayerRefusesTheOverlapAndKeepsTheArtAndTheMargin() {
    for spot in spots {
      let (content, placed) = lay(x: spot.x, y: spot.y, height: 200)
      let bubble = content.bubbleView.frame
      let avatar = content.avatarCell
      let overlap = bubble.intersection(avatar)
      XCTAssertFalse(overlap.isNull || overlap.width < 1, "\(spot): the bubble overlaps the frame")
      for point in [CGPoint(x: overlap.midX, y: overlap.midY), CGPoint(x: overlap.midX, y: overlap.minY + 1)] {
        XCTAssertNil(content.interaction.hitTest(point), "\(spot): the layer answered a point in the bubble's frame")
      }
      let onArt = CGPoint(x: avatar.midX, y: avatar.minY + avatar.height * 0.3)
      XCTAssertFalse(bubble.contains(onArt))
      XCTAssertTrue(content.interaction.hitTest(onArt) === content.interaction, "\(spot): Corc's art reaches Corc")
      let margin = CGPoint(x: placed.arrangement?.side == .left ? avatar.maxX - 1 : avatar.minX + 1, y: avatar.minY + 2)
      XCTAssertFalse(bubble.contains(margin))
      XCTAssertTrue(content.interaction.hitTest(margin) === content.interaction, "\(spot): clear margin outside the bubble is as before")
      XCTAssertTrue(content.hitTest(CGPoint(x: overlap.midX, y: overlap.midY)) === content.bubbleView, "\(spot): the bubble is on top")
    }
  }

  /// The stale-frame trap: once the bubble closes, the same point reaches Corc again.
  func testTheRefusalGoesWhenTheBubbleCloses() {
    for spot in spots {
      let (content, placed) = lay(x: spot.x, y: spot.y, height: 200)
      let overlap = content.bubbleView.frame.intersection(content.avatarCell)
      let point = CGPoint(x: overlap.midX, y: overlap.midY)
      XCTAssertNil(content.interaction.hitTest(point), "\(spot): refused while the bubble shows")
      content.bubbleContent = nil
      content.apply(Layout.place(
        avatarHeight: 100, bubbleContent: nil, bubbleSize: .large, avatar: content.avatarScreenFrame(panelFrame: placed.panelFrame),
        displays: [display], keeping: nil))
      content.frame = CGRect(origin: .zero, size: content.avatarCell.size)
      content.layoutSubtreeIfNeeded()
      XCTAssertTrue(content.bubbleView.isHidden)
      let cell = content.avatarCell
      for fx in stride(from: 0.05, through: 0.95, by: 0.15) {
        for fy in stride(from: 0.05, through: 0.95, by: 0.15) {
          let probe = CGPoint(x: cell.minX + cell.width * fx, y: cell.minY + cell.height * fy)
          XCTAssertTrue(content.interaction.hitTest(probe) === content.interaction, "\(spot): Corc answers everywhere with no bubble")
        }
      }
    }
  }
}
