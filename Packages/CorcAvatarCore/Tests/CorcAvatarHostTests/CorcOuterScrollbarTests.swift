import AppKit
import SwiftUI
import XCTest

@testable import CorcAvatarHost

@MainActor
final class CorcOuterScrollbarTests: XCTestCase {
  private func panel(contentHeight: CGFloat = 600) -> (CorcPanelWindow, CorcBubbleHostingView) {
    _ = NSApplication.shared
    let bubble = VStack(spacing: 0) {
      TextField("Question", text: .constant("reading")).frame(height: 24)
      Color.blue
    }
    .padding(.horizontal, CorcBubbleBudget.edge)
    .frame(width: 260, height: contentHeight)
    .corcBubbleScrollFallback(trailingPadding: CorcBubbleBudget.edge)
    let host = CorcBubbleHostingView(bubble: AnyView(bubble))
    host.maxBubble = CGSize(width: 260, height: 150)
    let content = CorcPanelContentView(avatarView: NSView(), bubbleView: host, avatarHeight: 100)
    content.bubbleContent = host.measuredContent()
    let panel = CorcPanelWindow(contentView: content)
    panel.setFrame(CGRect(origin: CGPoint(x: -30_000, y: -30_000), size: content.preferredSize), display: false)
    panel.orderBack(nil)
    content.layoutSubtreeIfNeeded()
    host.layoutSubtreeIfNeeded()
    return (panel, host)
  }

  private func mouse(_ type: NSEvent.EventType, yFromTop: CGFloat, xFromRight: CGFloat = 4.5, in host: CorcBubbleHostingView,
                     panel: CorcPanelWindow) throws -> NSEvent {
    let y = host.isFlipped ? host.bounds.minY + yFromTop : host.bounds.maxY - yFromTop
    let point = host.convert(CGPoint(x: host.bounds.maxX - xFromRight, y: y), to: nil)
    return try XCTUnwrap(NSEvent.mouseEvent(
      with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
  }

  func testPrimaryPressBelowThumbMovesTheBubbleAndPressAboveMovesItBack() throws {
    let (panel, host) = panel()
    defer { panel.close() }
    XCTAssertEqual(host.scroll.visibleHeight, 150, accuracy: 0.5)
    XCTAssertGreaterThan(host.scroll.overflow, 0)
    let responder = panel.firstResponder
    let down = try mouse(.leftMouseDown, yFromTop: 125, in: host, panel: panel)
    let hit = try XCTUnwrap(panel.bubbleHit(down))
    XCTAssertTrue(down.window === panel)
    XCTAssertTrue(hit is CorcBubbleScrollbarView)
    panel.sendEvent(down)
    panel.sendEvent(try mouse(.leftMouseUp, yFromTop: 125, in: host, panel: panel))
    XCTAssertEqual(host.scroll.offset, 120)
    panel.sendEvent(down)
    panel.sendEvent(try mouse(.leftMouseUp, yFromTop: 125, in: host, panel: panel))
    XCTAssertEqual(host.scroll.offset, 240)
    panel.sendEvent(try mouse(.leftMouseDown, yFromTop: 3, in: host, panel: panel))
    panel.sendEvent(try mouse(.leftMouseUp, yFromTop: 3, in: host, panel: panel))
    XCTAssertEqual(host.scroll.offset, 120)
    panel.sendEvent(try mouse(.leftMouseDown, yFromTop: 3, in: host, panel: panel))
    panel.sendEvent(try mouse(.leftMouseUp, yFromTop: 3, in: host, panel: panel))
    XCTAssertEqual(host.scroll.offset, 0)
    XCTAssertTrue(panel.firstResponder === responder)
    XCTAssertFalse(panel.isKeyWindow)
  }

  func testDraggingTheThumbPreservesTheGrabPointAndReachesBothEnds() throws {
    let (panel, host) = panel()
    defer { panel.close() }
    let grip: CGFloat = 25
    let responder = panel.firstResponder
    panel.sendEvent(try mouse(.leftMouseDown, yFromTop: grip, in: host, panel: panel))
    XCTAssertEqual(host.scroll.offset, 0, "grabbing the thumb should leave it in place")
    panel.sendEvent(try mouse(.leftMouseDragged, yFromTop: grip + 10, in: host, panel: panel))
    XCTAssertEqual(host.scroll.offset, 40, accuracy: 0.5, "600 points of content in 150 points of track")
    panel.sendEvent(try mouse(.leftMouseDragged, yFromTop: 180, xFromRight: 90, in: host, panel: panel))
    XCTAssertEqual(host.scroll.offset, host.scroll.overflow)
    panel.sendEvent(try mouse(.leftMouseDragged, yFromTop: -20, in: host, panel: panel))
    XCTAssertEqual(host.scroll.offset, 0)
    panel.sendEvent(try mouse(.leftMouseUp, yFromTop: -20, in: host, panel: panel))
    XCTAssertTrue(panel.firstResponder === responder)
    XCTAssertFalse(panel.isKeyWindow)
  }

  func testTrackStaysInPaddingAndDoesNotEndFieldEditing() throws {
    let (panel, host) = panel()
    defer { panel.close() }
    let fieldMouse = try mouse(.leftMouseDown, yFromTop: 12, xFromRight: 25, in: host, panel: panel)
    XCTAssertTrue(CorcPanelWindow.isTextInput(try XCTUnwrap(panel.bubbleHit(fieldMouse))))
    XCTAssertTrue(panel.focusBubbleTextInput())
    let editor = try XCTUnwrap(panel.firstResponder as? NSTextView)
    let wasKey = panel.isKeyWindow
    let event = try mouse(.leftMouseDown, yFromTop: 120, in: host, panel: panel)
    let bar = try XCTUnwrap(panel.bubbleHit(event) as? CorcBubbleScrollbarView)
    let frame = host.convert(bar.bounds, from: bar)
    XCTAssertEqual(frame.minX, host.bounds.maxX - CorcBubbleBudget.edge, accuracy: 0.5)
    XCTAssertEqual(frame.maxX, host.bounds.maxX, accuracy: 0.5)
    XCTAssertTrue(bar.acceptsFirstMouse(for: event))
    XCTAssertFalse(bar.needsPanelToBecomeKey)
    XCTAssertFalse(bar.shouldDelayWindowOrdering(for: event))
    panel.sendEvent(event)
    panel.sendEvent(try mouse(.leftMouseUp, yFromTop: 120, in: host, panel: panel))
    XCTAssertGreaterThan(host.scroll.offset, 0)
    XCTAssertTrue(panel.firstResponder === editor)
    XCTAssertEqual(panel.isKeyWindow, wasKey)
  }

  func testFittingAndHiddenBubblesHaveNoScrollbarTarget() throws {
    let (panel, host) = panel(contentHeight: 100)
    defer { panel.close() }
    XCTAssertEqual(host.scroll.overflow, 0)
    let down = try mouse(.leftMouseDown, yFromTop: 60, in: host, panel: panel)
    XCTAssertTrue(panel.bubbleHit(down) === host, "the trailing padding passes through when the bubble fits")
    let content = try XCTUnwrap(panel.contentView as? CorcPanelContentView)
    content.bubbleContent = nil
    content.layoutSubtreeIfNeeded()
    XCTAssertNil(panel.bubbleHit(down))
  }

  func testDraggingUsesTheCurrentViewportAndStopsWhenTheTrackDisappears() throws {
    let (panel, host) = panel(contentHeight: 300)
    defer { panel.close() }
    let content = try XCTUnwrap(panel.contentView as? CorcPanelContentView)
    func resize(to height: CGFloat) {
      host.maxBubble = CGSize(width: 260, height: height)
      content.bubbleContent = host.measuredContent()
      panel.setFrame(CGRect(origin: panel.frame.origin, size: content.preferredSize), display: false)
      content.layoutSubtreeIfNeeded()
      host.layoutSubtreeIfNeeded()
    }
    panel.sendEvent(try mouse(.leftMouseDown, yFromTop: 37.5, in: host, panel: panel))
    resize(to: 100)
    panel.sendEvent(try mouse(.leftMouseDragged, yFromTop: 50, in: host, panel: panel))
    XCTAssertEqual(host.scroll.offset, 100, accuracy: 0.5, "the same grip is halfway down the resized thumb")
    resize(to: 360)
    XCTAssertEqual(host.scroll.overflow, 0)
    resize(to: 100)
    panel.sendEvent(try mouse(.leftMouseDragged, yFromTop: 90, in: host, panel: panel))
    XCTAssertEqual(host.scroll.offset, 0, "a drag on the previous track has ended")
    panel.sendEvent(try mouse(.leftMouseUp, yFromTop: 90, in: host, panel: panel))
  }

  func testADockedTrackDelaysOrderingAndScrollsWithoutTakingKey() throws {
    let (panel, host) = panel()
    let parent = NSWindow(contentRect: panel.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    parent.isReleasedWhenClosed = false
    parent.addChildWindow(panel, ordered: .above)
    defer {
      parent.removeChildWindow(panel)
      panel.close()
      parent.close()
    }
    let event = try mouse(.leftMouseDown, yFromTop: 120, in: host, panel: panel)
    let bar = try XCTUnwrap(panel.bubbleHit(event) as? CorcBubbleScrollbarView)
    let responder = panel.firstResponder
    XCTAssertTrue(bar.shouldDelayWindowOrdering(for: event))
    XCTAssertFalse(bar.needsPanelToBecomeKey)
    panel.sendEvent(event)
    panel.sendEvent(try mouse(.leftMouseUp, yFromTop: 120, in: host, panel: panel))
    XCTAssertGreaterThan(host.scroll.offset, 0)
    XCTAssertTrue(panel.firstResponder === responder)
    XCTAssertFalse(panel.isKeyWindow)
  }

  func testAWheelOverTheTrackStillScrollsTheBubble() throws {
    let (panel, host) = panel()
    defer { panel.close() }
    let point = try mouse(.leftMouseDown, yFromTop: 80, in: host, panel: panel).locationInWindow
    let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
      wheel1: -24, wheel2: 0, wheel3: 0))
    cg.location = CGPoint(x: point.x, y: (NSScreen.main?.frame.maxY ?? 0) - point.y)
    let wheel = try XCTUnwrap(NSEvent(cgEvent: cg))
    XCTAssertTrue(panel.bubbleHit(wheel) is CorcBubbleScrollbarView)
    panel.sendEvent(wheel)
    XCTAssertEqual(host.scroll.offset, 24, accuracy: 0.5)
  }

  func testClosingAndReopeningTheBubbleCancelsAnUnfinishedThumbDrag() throws {
    let (panel, host) = panel()
    defer { panel.close() }
    let content = try XCTUnwrap(panel.contentView as? CorcPanelContentView)
    panel.sendEvent(try mouse(.leftMouseDown, yFromTop: 12, in: host, panel: panel))
    content.bubbleContent = nil
    content.layoutSubtreeIfNeeded()
    XCTAssertTrue(host.isHidden)
    content.bubbleContent = host.measuredContent()
    content.layoutSubtreeIfNeeded()
    XCTAssertFalse(host.isHidden)
    panel.sendEvent(try mouse(.leftMouseDragged, yFromTop: 95, in: host, panel: panel))
    XCTAssertEqual(host.scroll.offset, 0)
    panel.sendEvent(try mouse(.leftMouseUp, yFromTop: 95, in: host, panel: panel))
  }
}
