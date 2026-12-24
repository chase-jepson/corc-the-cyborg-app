import AppKit
import SwiftUI
import XCTest

@testable import CorcAvatarHost

/// The shown answer still uses a SwiftUI vertical ScrollView inside CorcBubbleHostingView.
/// Expanded asks use the clipped ask viewport instead (#81).
@MainActor
final class CorcNestedWheelWiringTests: XCTestCase {
  private struct NestedContent: View {
    let lineCount: Int
    let editableField: Bool
    @State private var draft = ""
    var body: some View {
      VStack(spacing: 0) {
        ScrollView(.vertical) {
          VStack(spacing: 0) {
            ForEach(0..<lineCount, id: \.self) { index in
              Text("Ask or answer line \(index)").frame(width: 240, height: 30)
            }
            if editableField { TextField("Question", text: $draft).frame(width: 200, height: 30) }
          }
        }
        .frame(height: 100)
        Color.blue.frame(width: 240, height: 400)
      }
      .frame(width: 260)
      .corcBubbleScrollFallback()
    }
  }

  private struct Fixture {
    let panel: CorcPanelWindow
    let content: CorcPanelContentView
    let host: CorcBubbleHostingView
    let inner: NSScrollView
    let point: CGPoint
  }

  private func allScrollViews(in view: NSView) -> [NSScrollView] {
    (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(allScrollViews)
  }

  private func belongs(_ hit: NSView?, to inner: NSScrollView) -> Bool {
    var view = hit
    while let current = view {
      if current === inner { return true }
      view = current.superview
    }
    return false
  }

  private func wheel(_ deltaY: Int32, at point: CGPoint, deltaX: Int32 = 0, precise: Bool = true,
                     flags: CGEventFlags = [], phase: Bool = false) throws -> NSEvent {
    let cg = try XCTUnwrap(CGEvent(
      scrollWheelEvent2Source: nil, units: precise ? .pixel : .line,
      wheelCount: 2, wheel1: deltaY, wheel2: deltaX, wheel3: 0))
    cg.flags = flags
    if phase { cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: 2) }
    // CGEvent uses display coordinates. NSEvent(cgEvent:) then reports this point in window coordinates.
    // No event is posted: the test sends it only to its own panel.
    cg.location = CGPoint(x: point.x, y: (NSScreen.main?.frame.maxY ?? 0) - point.y)
    return try XCTUnwrap(NSEvent(cgEvent: cg))
  }

  private func fixture(lineCount: Int = 20, editableField: Bool = false) throws -> Fixture {
    _ = NSApplication.shared
    let host = CorcBubbleHostingView(bubble: AnyView(NestedContent(lineCount: lineCount, editableField: editableField)))
    host.maxBubble = CGSize(width: 300, height: 200)
    let content = CorcPanelContentView(avatarView: NSView(), bubbleView: host, avatarHeight: 100)
    content.bubbleContent = try XCTUnwrap(host.measuredContent())
    let panel = CorcPanelWindow(contentView: content)
    var ready = false
    defer { if !ready { panel.close() } }
    panel.setFrame(CGRect(origin: CGPoint(x: -30_000, y: -30_000), size: content.preferredSize), display: false)
    // AppKit routes sendEvent only for an ordered window. Every pixel is far outside every display.
    panel.orderBack(nil)
    for _ in 0..<3 {
      RunLoop.main.run(until: Date().addingTimeInterval(0.02))
      content.layoutSubtreeIfNeeded()
      host.layoutSubtreeIfNeeded()
    }
    let inner = try XCTUnwrap(allScrollViews(in: host).only, "SwiftUI's one intended inner NSScrollView")
    if lineCount > 10 { XCTAssertGreaterThan(inner.documentView?.bounds.height ?? 0, inner.documentVisibleRect.height + 100) }
    XCTAssertGreaterThan(host.scroll.overflow, 0)
    // SwiftUI's flipped hosting coordinates do not reliably round-trip through NSView.convert here.
    // Find a point that AppKit actually hits inside the intended inner view.
    let points = stride(from: CGFloat(10), to: content.bounds.height, by: 10)
      .flatMap { y in stride(from: CGFloat(10), to: content.bounds.width, by: 10).map { CGPoint(x: $0, y: y) } }
      .filter { point in belongs(content.hitTest(point), to: inner) }
    let point = try XCTUnwrap(points.isEmpty ? nil : points[points.count / 2], "wheel point must hit the SwiftUI inner NSScrollView")
    XCTAssertTrue(belongs(panel.bubbleHit(try wheel(-40, at: point)), to: inner), "panel's own hit path reaches the inner scroll view")
    ready = true
    return Fixture(panel: panel, content: content, host: host, inner: inner, point: point)
  }

  /// The exact SwiftUI inner NSScrollView is hit and its public native clip view can move in both directions.
  /// Synthetic local wheels do not move SwiftUI's HostingScrollView offscreen (baseline-ready.md); the separate
  /// AppKit control proves that the wheel generator and panel route work. Physical SwiftUI wheel QA remains owed.
  func testSwiftUIInnerIsHitAndItsNativeClipMovesInBothDirections() throws {
    let f = try fixture()
    defer { f.panel.close() }
    let start = f.inner.documentVisibleRect.minY
    f.inner.contentView.scroll(to: CGPoint(x: 0, y: 40))
    f.inner.reflectScrolledClipView(f.inner.contentView)
    XCTAssertGreaterThan(f.inner.documentVisibleRect.minY, start + 1)
    f.panel.sendEvent(try wheel(-40, at: f.point))
    XCTAssertEqual(f.host.scroll.offset, 0, "panel leaves a movable inner view to native dispatch")
    f.inner.contentView.scroll(to: CGPoint(x: 0, y: 0))
    f.inner.reflectScrolledClipView(f.inner.contentView)
    XCTAssertEqual(f.inner.documentVisibleRect.minY, start, accuracy: 1)
  }

  /// Control for the offscreen event generator: AppKit must deliver the same synthetic event to a native inner
  /// scroll view through the panel and move its document in both directions. This does not replace the SwiftUI test.
  func testOffscreenPanelDispatchMovesANativeScrollViewInBothDirections() throws {
    _ = NSApplication.shared
    final class FlippedDocument: NSView { override var isFlipped: Bool { true } }
    let inner = NSScrollView(frame: CGRect(x: 0, y: 0, width: 240, height: 100))
    inner.documentView = FlippedDocument(frame: CGRect(x: 0, y: 0, width: 240, height: 600))
    inner.hasVerticalScroller = true
    let content = CorcPanelContentView(avatarView: NSView(), bubbleView: inner, avatarHeight: 100)
    content.bubbleContent = CGSize(width: 240, height: 100)
    let panel = CorcPanelWindow(contentView: content)
    defer { panel.close() }
    panel.setFrame(CGRect(origin: CGPoint(x: -30_000, y: -30_000), size: content.preferredSize), display: false)
    panel.orderBack(nil)
    content.layoutSubtreeIfNeeded()
    let point = CGPoint(x: inner.frame.midX, y: inner.frame.midY)
    XCTAssertTrue(belongs(panel.bubbleHit(try wheel(-40, at: point)), to: inner))
    for _ in 0..<3 {
      panel.sendEvent(try wheel(-40, at: point))
      RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    let down = inner.documentVisibleRect.minY
    XCTAssertGreaterThan(down, 1, "process-local panel dispatch moves the native inner view down")
    for _ in 0..<3 {
      panel.sendEvent(try wheel(40, at: point))
      RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    XCTAssertLessThan(inner.documentVisibleRect.minY, down - 1, "and back up")
  }

  func testPanelBubblesAtTheInnerBottomEdge() throws {
    let f = try fixture()
    defer { f.panel.close() }
    let bottom = f.inner.documentView!.bounds.height - f.inner.documentVisibleRect.height
    f.inner.contentView.scroll(to: CGPoint(x: 0, y: bottom))
    f.inner.reflectScrolledClipView(f.inner.contentView)
    XCTAssertEqual(f.inner.documentVisibleRect.minY, bottom, accuracy: 1, "real inner view is at its bottom edge")
    let start = f.host.scroll.offset
    f.panel.sendEvent(try wheel(-40, at: f.point))
    XCTAssertGreaterThan(f.host.scroll.offset, start, "outer bubble must get the next wheel at the inner edge")
    XCTAssertEqual(f.inner.documentVisibleRect.minY, bottom, accuracy: 1)
  }

  func testPanelBubblesAtTheInnerTopEdge() throws {
    let f = try fixture()
    defer { f.panel.close() }
    f.host.scroll.scroll(by: 80)
    XCTAssertEqual(f.host.scroll.offset, 80)
    XCTAssertEqual(f.inner.documentVisibleRect.minY, 0, accuracy: 1)
    f.panel.sendEvent(try wheel(40, at: f.point))
    XCTAssertEqual(f.host.scroll.offset, 40, accuracy: 1)
    XCTAssertEqual(f.inner.documentVisibleRect.minY, 0, accuracy: 1)
  }

  func testPanelBubblesWhenTheInnerContentFits() throws {
    let f = try fixture(lineCount: 2)
    defer { f.panel.close() }
    XCTAssertLessThanOrEqual(f.inner.documentView!.bounds.height, f.inner.documentVisibleRect.height + 1)
    f.panel.sendEvent(try wheel(-40, at: f.point))
    XCTAssertEqual(f.host.scroll.offset, 40, accuracy: 1)
  }

  func testDiscreteWheelUsesTheSameTenPointLineAsTheHost() throws {
    let f = try fixture()
    defer { f.panel.close() }
    let bottom = f.inner.documentView!.bounds.height - f.inner.documentVisibleRect.height
    f.inner.contentView.scroll(to: CGPoint(x: 0, y: bottom))
    f.inner.reflectScrolledClipView(f.inner.contentView)
    let event = try wheel(-2, at: f.point, precise: false)
    XCTAssertFalse(event.hasPreciseScrollingDeltas)
    f.panel.sendEvent(event)
    XCTAssertEqual(f.host.scroll.offset, 20, accuracy: 1)
  }

  func testOtherWheelKindsStayNative() throws {
    let f = try fixture()
    defer { f.panel.close() }
    let bottom = f.inner.documentView!.bounds.height - f.inner.documentVisibleRect.height
    f.inner.contentView.scroll(to: CGPoint(x: 0, y: bottom))
    f.inner.reflectScrolledClipView(f.inner.contentView)
    let horizontal = try wheel(0, at: f.point, deltaX: 40)
    let diagonal = try wheel(-40, at: f.point, deltaX: 10)
    let modified = try wheel(-40, at: f.point, flags: .maskShift)
    let phased = try wheel(-40, at: f.point, phase: true)
    XCTAssertNotEqual(phased.phase, [], "fixture must exercise a real phase")
    XCTAssertTrue(modified.modifierFlags.contains(.shift))
    for event in [horizontal, diagonal, modified, phased] {
      f.panel.sendEvent(event)
      XCTAssertEqual(f.host.scroll.offset, 0, "unaffected wheel kind: \(event)")
    }
  }

  func testWheelOverTheInnerScrollerStaysNative() throws {
    let f = try fixture()
    defer { f.panel.close() }
    f.inner.scrollerStyle = .legacy
    f.inner.hasVerticalScroller = true
    f.inner.autohidesScrollers = false
    f.inner.tile()
    f.content.layoutSubtreeIfNeeded()
    let scroller = try XCTUnwrap(f.inner.verticalScroller)
    let bottom = f.inner.documentView!.bounds.maxY - f.inner.documentVisibleRect.height
    f.inner.contentView.scroll(to: CGPoint(x: 0, y: bottom))
    f.inner.reflectScrolledClipView(f.inner.contentView)
    let knob = scroller.rect(for: .knob)
    XCTAssertGreaterThan(knob.height, 0)
    let point = scroller.convert(CGPoint(x: knob.midX, y: knob.midY), to: nil)
    let event = try wheel(-40, at: point)
    let hit = try XCTUnwrap(f.panel.bubbleHit(event))
    XCTAssertTrue(hit === scroller || hit.isDescendant(of: scroller), "the event must land on the native scroll thumb")
    f.panel.sendEvent(event)
    XCTAssertEqual(f.host.scroll.offset, 0)
  }

  func testCapsLockDoesNotChangeAnOrdinaryWheelAtTheInnerEdge() throws {
    let f = try fixture()
    defer { f.panel.close() }
    let bottom = f.inner.documentView!.bounds.maxY - f.inner.documentVisibleRect.height
    f.inner.contentView.scroll(to: CGPoint(x: 0, y: bottom))
    f.inner.reflectScrolledClipView(f.inner.contentView)
    let event = try wheel(-40, at: f.point, flags: .maskAlphaShift)
    XCTAssertTrue(event.modifierFlags.contains(.capsLock))
    f.panel.sendEvent(event)
    XCTAssertGreaterThan(f.host.scroll.offset, 0)
  }

  func testWheelOverAnEditableInnerFieldStaysNativeAndDoesNotTakeKey() throws {
    let f = try fixture(editableField: true)
    defer { f.panel.close() }
    let bottom = f.inner.documentView!.bounds.height - f.inner.documentVisibleRect.height
    f.inner.contentView.scroll(to: CGPoint(x: 0, y: bottom))
    f.inner.reflectScrolledClipView(f.inner.contentView)
    f.content.layoutSubtreeIfNeeded()
    let fieldPoint = try XCTUnwrap(stride(from: CGFloat(10), to: f.content.bounds.height, by: 5)
      .flatMap { y in stride(from: CGFloat(10), to: f.content.bounds.width, by: 5).map { CGPoint(x: $0, y: y) } }
      .first { point in
        let hit = f.content.hitTest(point)
        return belongs(hit, to: f.inner) && hit.map { CorcPanelWindow.isTextInput($0) } == true
      }, "the real SwiftUI inner text field must receive the wheel hit")
    f.panel.sendEvent(try wheel(-40, at: fieldPoint))
    XCTAssertEqual(f.host.scroll.offset, 0, "the outer route must not intercept editing")
    XCTAssertFalse(f.panel.canBecomeKey, "wheel input never takes typing from a pane")
  }

  func testNeitherViewCanMovePastItsBottom() throws {
    let f = try fixture()
    defer { f.panel.close() }
    let bottom = f.inner.documentView!.bounds.height - f.inner.documentVisibleRect.height
    f.inner.contentView.scroll(to: CGPoint(x: 0, y: bottom))
    f.inner.reflectScrolledClipView(f.inner.contentView)
    f.host.scroll.scroll(by: 10_000)
    let outerBottom = f.host.scroll.overflow
    XCTAssertEqual(f.host.scroll.offset, outerBottom)
    f.panel.sendEvent(try wheel(-40, at: f.point))
    XCTAssertEqual(f.host.scroll.offset, outerBottom)
    XCTAssertEqual(f.inner.documentVisibleRect.minY, bottom, accuracy: 1)
  }
}

private extension Array {
  var only: Element? { count == 1 ? first : nil }
}
