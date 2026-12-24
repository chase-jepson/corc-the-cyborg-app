import AppKit
import Observation
import SwiftUI
import XCTest

@testable import CorcAvatarHost

@MainActor
final class CorcFocusedButtonRevealTests: XCTestCase {
  @Observable final class Content {
    var spacerHeight: CGFloat = 190
    var buttonFrame = CGRect.zero
  }

  private struct Bubble: View {
    let content: Content
    @State private var draft = ""

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        TextField("Question", text: $draft).frame(width: 230, height: 28)
        Color.clear.frame(width: 230, height: content.spacerHeight)
        Button("Help") {}
          .buttonStyle(CorcLinkButtonStyle())
          .corcRevealOnKeyboardFocus()
          .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(CorcBubbleScroll.space)) } action: {
            content.buttonFrame = $0
          }
          .frame(height: 28)
      }
      .corcBubbleScrollFallback()
    }
  }

  private func settle(_ host: CorcBubbleHostingView) {
    for _ in 0..<8 {
      host.layoutSubtreeIfNeeded()
      RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
  }

  func testNestedFocusRevealsOnlyTheButtonWhenTheInnerListIsTallerThanTheBubble() {
    let viewport = CGRect(x: 0, y: 100, width: 200, height: 80)
    let scroll = CorcBubbleScrollModel()
    scroll.measure.content = 400
    scroll.measure.visible = 40
    scroll.scroll(by: 130)

    let visible = CGRect(x: 10, y: 140, width: 70, height: 20)
    let target = CorcBubbleScroll.focusedButtonFrame(visible, in: viewport)
    XCTAssertEqual(target, visible)
    scroll.reveal(target)
    XCTAssertEqual(scroll.offset, 130, "a visible button should move neither scroll area")

    let below = visible.offsetBy(dx: 0, dy: 90)
    let bottom = CorcBubbleScroll.focusedButtonFrame(below, in: viewport)
    XCTAssertEqual(bottom, CGRect(x: 10, y: 160, width: 70, height: 20))
    scroll.reveal(bottom)
    XCTAssertLessThanOrEqual(bottom.maxY, scroll.offset + scroll.visibleHeight)
    XCTAssertGreaterThanOrEqual(bottom.minY, scroll.offset)

    let above = visible.offsetBy(dx: 0, dy: -90)
    let top = CorcBubbleScroll.focusedButtonFrame(above, in: viewport)
    XCTAssertEqual(top, CGRect(x: 10, y: 100, width: 70, height: 20))
    scroll.reveal(top)
    XCTAssertGreaterThanOrEqual(top.minY, scroll.offset)
    XCTAssertLessThanOrEqual(top.maxY, scroll.offset + scroll.visibleHeight)
  }

  func testNativeTabRevealsClippedButtonOnceAndLaterLayoutKeepsManualPosition() throws {
    _ = NSApplication.shared
    guard NSApp.isFullKeyboardAccessEnabled else {
      throw XCTSkip("Stock macOS keyboard settings do not include buttons in Tab traversal")
    }
    let content = Content()
    let host = CorcBubbleHostingView(bubble: AnyView(Bubble(content: content)))
    host.maxBubble = CGSize(width: 250, height: 150)
    let panelContent = CorcPanelContentView(avatarView: NSView(), bubbleView: host, avatarHeight: 100)
    panelContent.bubbleContent = host.measuredContent()
    let panel = CorcPanelWindow(contentView: panelContent)
    defer { panel.close() }
    panel.setFrame(
      CGRect(x: -30_000, y: -30_000, width: panelContent.preferredSize.width,
        height: panelContent.preferredSize.height), display: false)
    settle(host)

    XCTAssertTrue(panel.focusBubbleTextInput())
    settle(host)
    let fieldResponder = panel.firstResponder
    XCTAssertGreaterThan(content.buttonFrame.minY, host.scroll.offset + host.scroll.visibleHeight,
      "the button starts below the outer viewport")

    let tab = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: panel.windowNumber, context: nil, characters: "\t", charactersIgnoringModifiers: "\t",
      isARepeat: false, keyCode: 48))
    panel.sendEvent(tab)
    settle(host)
    let buttonResponder = try XCTUnwrap(panel.firstResponder as? NSView)
    XCTAssertFalse(panel.firstResponder === fieldResponder, "Tab reached the only button")
    XCTAssertGreaterThan(host.scroll.offset, 0)
    XCTAssertLessThanOrEqual(content.buttonFrame.maxY, host.scroll.offset + host.scroll.visibleHeight,
      "the production helper revealed the button in content coordinates")
    XCTAssertTrue(host.bounds.contains(host.convert(buttonResponder.bounds, from: buttonResponder)),
      "the native focused view is inside the measured viewport")

    host.scroll.scroll(by: -10_000)
    settle(host)
    XCTAssertEqual(host.scroll.offset, 0, "the owner can scroll the still-focused button away")
    content.spacerHeight += 20
    settle(host)
    XCTAssertTrue(panel.firstResponder === buttonResponder, "ordinary layout left focus on the button")
    XCTAssertEqual(host.scroll.offset, 0, "new geometry must not repeat a focus reveal")
    XCTAssertFalse(panel.isVisible)
    XCTAssertFalse(panel.isKeyWindow)
  }
}
