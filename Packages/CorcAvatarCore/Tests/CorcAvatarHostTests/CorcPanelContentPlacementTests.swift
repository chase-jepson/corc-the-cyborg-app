import SwiftUI
import XCTest

@testable import CorcAvatarHost

/// The content view lays out from the ONE placement that sized the panel, so Corc stays where he is on screen even
/// when the bubble changes size before the panel does (a measure in the middle of a drag).
@MainActor
final class CorcPanelContentPlacementTests: XCTestCase {
  private typealias Layout = CorcPanelLayout
  private let display = CGRect(x: 0, y: 70, width: 1440, height: 805)
  private let bubble = CGSize(width: 280, height: 100)

  private func makeContent() -> CorcPanelContentView {
    _ = NSApplication.shared
    return CorcPanelContentView(avatarView: NSView(), bubbleView: NSView(), avatarHeight: 100)
  }

  private func corc(at origin: CGPoint) -> CGRect { CGRect(origin: origin, size: Layout.avatarSize(height: 100)) }

  private func apply(_ content: CorcPanelContentView, avatar: CGRect, keeping: Layout.Arrangement? = nil) -> Layout.Placement {
    let placed = Layout.place(
      avatarHeight: 100, bubbleContent: content.bubbleContent, bubbleSize: content.bubbleSize, avatar: avatar,
      displays: [display], keeping: keeping)
    content.apply(placed)
    return placed
  }

  func testACorcFrameDoesNotChangeWhenTheBubbleChangesBeforeThePanelDoes() {
    let content = makeContent()
    let spot = corc(at: CGPoint(x: 600, y: 300))
    let placed = apply(content, avatar: spot)
    XCTAssertEqual(content.avatarScreenFrame(panelFrame: placed.panelFrame), spot)
    // An ask arrives in the middle of a drag: the bubble is measured, the panel keeps its old frame for now.
    content.bubbleContent = bubble
    content.layoutSubtreeIfNeeded()
    XCTAssertEqual(content.avatarScreenFrame(panelFrame: placed.panelFrame), spot, "bubble opened: Corc stayed")
    XCTAssertEqual(content.interaction.frame, CGRect(origin: .zero, size: spot.size), "and he is laid out where the panel is")
  }

  func testACorcFrameDoesNotChangeWhenTheBubbleGoesAwayOrGrowsBeforeThePanelDoes() {
    let content = makeContent()
    content.bubbleContent = CGSize(width: 300, height: 250)
    let spot = corc(at: CGPoint(x: 24, y: display.maxY - 110))  // top left: right and top aligned
    let placed = apply(content, avatar: spot)
    XCTAssertEqual(placed.arrangement, Layout.Arrangement(side: .right, vertical: .top))
    content.bubbleContent = nil
    content.layoutSubtreeIfNeeded()
    XCTAssertEqual(content.avatarScreenFrame(panelFrame: placed.panelFrame), spot, "bubble gone: Corc stayed")
    content.bubbleContent = CGSize(width: 360, height: 400)
    content.layoutSubtreeIfNeeded()
    XCTAssertEqual(content.avatarScreenFrame(panelFrame: placed.panelFrame), spot, "bubble grew: Corc stayed")
  }

  func testTheRightAndTopArrangementsLayOutTheViewsInsideThePanel() {
    for (origin, expected) in [
      (CGPoint(x: 24, y: 300), Layout.Arrangement(side: .right, vertical: .bottom)),
      (CGPoint(x: 700, y: display.maxY - 110), Layout.Arrangement(side: .left, vertical: .top)),
      (CGPoint(x: 24, y: display.maxY - 110), Layout.Arrangement(side: .right, vertical: .top)),
    ] {
      let content = makeContent()
      content.bubbleContent = CGSize(width: 360, height: 300)
      let spot = corc(at: origin)
      let placed = apply(content, avatar: spot)
      XCTAssertEqual(placed.arrangement, expected)
      content.frame = CGRect(origin: .zero, size: placed.panelFrame.size)
      content.layoutSubtreeIfNeeded()
      let geometry = placed.geometry
      XCTAssertEqual(content.avatarView.frame, CGRect(origin: geometry.avatarOrigin, size: geometry.avatar), "\(expected)")
      XCTAssertEqual(content.interaction.frame, content.avatarView.frame, "\(expected): hits follow the avatar")
      XCTAssertEqual(content.bubbleView.frame, CGRect(origin: geometry.bubbleOrigin, size: geometry.bubble), "\(expected)")
      XCTAssertFalse(content.bubbleView.isHidden)
      let avatarFrame = content.avatarView.frame
      let artBox = CGRect(
        x: avatarFrame.minX + Layout.leftArtClear * avatarFrame.width, y: avatarFrame.minY,
        width: avatarFrame.width * (1 - Layout.leftArtClear - Layout.rightArtClear), height: avatarFrame.height)
      XCTAssertFalse(artBox.intersects(content.bubbleView.frame), "\(expected): the bubble never covers his art")
      XCTAssertEqual(content.avatarScreenFrame(panelFrame: placed.panelFrame), spot, "\(expected)")
    }
  }

  // MARK: - The bubble's SwiftUI follows its room

  private final class Seen: @unchecked Sendable { var cap: CGSize? }

  private struct Probe: View {
    let seen: Seen
    @Environment(\.corcBubbleCap) private var cap
    var body: some View {
      let _ = { seen.cap = cap }()
      Color.red.frame(width: min(360, cap?.width ?? .infinity), height: 420)
    }
  }

  func testTheBubbleViewIsToldItsRoomAndItsHostNeverMeasuresMoreThanThat() throws {
    let seen = Seen()
    let host = CorcBubbleHostingView(bubble: AnyView(Probe(seen: seen)))
    let wide = try XCTUnwrap(host.measuredContent())
    XCTAssertEqual(wide.width, 360)
    host.maxBubble = CGSize(width: 300, height: 200)
    let capped = try XCTUnwrap(host.measuredContent())
    XCTAssertEqual(seen.cap, CGSize(width: 300, height: 200), "the view is told its room")
    XCTAssertEqual(capped.width, 300, "the view wrapped to the room")
    XCTAssertLessThanOrEqual(capped.height, 200, "and the host stops at the room's height")
    host.maxBubble = nil
    XCTAssertEqual(try XCTUnwrap(host.measuredContent()).width, 360, "room back: the full width")
  }
}
