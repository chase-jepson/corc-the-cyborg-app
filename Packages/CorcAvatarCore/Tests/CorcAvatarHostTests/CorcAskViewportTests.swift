import AppKit
import Observation
import SwiftUI
import XCTest

@testable import CorcAvatarHost

@MainActor
final class CorcAskViewportTests: XCTestCase {
  @Observable final class State {
    var expanded = true
    var order = ["Show", "Later", "Details", "Open pane"]
    var buttonFrames: [String: CGRect] = [:]
    var actions: [String] = []
  }

  private struct Asks: View {
    let state: State
    @State private var draft = ""
    @State private var viewport = CGRect.zero

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        TextField("Question", text: $draft).frame(width: 220, height: 28)
        Color.clear.frame(height: 30)
        if state.expanded {
          VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(state.order.enumerated()), id: \.element) { _, name in
              Button(name) { state.actions.append(name) }
                .buttonStyle(CorcLinkButtonStyle())
                .corcRevealOnKeyboardFocus(in: viewport, revealOn: AnyHashable(state.order))
                .id(name)
                .frame(width: 220, height: 70, alignment: .topLeading)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(CorcBubbleScroll.space)) } action: {
                  state.buttonFrames[name] = $0
                }
            }
          }
          .corcAskViewport(bound: 110, resetOn: AnyHashable(state.order.first))
          .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(CorcBubbleScroll.space)) } action: {
            viewport = $0
          }
        } else {
          Button("Expand") { state.expanded = true }.buttonStyle(CorcLinkButtonStyle())
        }
        Color.clear.frame(height: 300)
      }
      .frame(width: 240)
      .corcBubbleScrollFallback()
    }
  }

  private struct Fixture {
    let state: State
    let host: CorcBubbleHostingView
    let panel: CorcPanelWindow
    let content: CorcPanelContentView
  }

  private func settle(_ f: Fixture) {
    for _ in 0..<8 {
      f.content.layoutSubtreeIfNeeded()
      f.host.layoutSubtreeIfNeeded()
      RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
  }

  private func fixture(cap: CGFloat = 170) -> Fixture {
    _ = NSApplication.shared
    let state = State()
    let host = CorcBubbleHostingView(bubble: AnyView(Asks(state: state)))
    host.maxBubble = CGSize(width: 260, height: cap)
    let content = CorcPanelContentView(avatarView: NSView(), bubbleView: host, avatarHeight: 100)
    content.bubbleContent = host.measuredContent()
    let panel = CorcPanelWindow(contentView: content)
    panel.setFrame(CGRect(x: -30_000, y: -30_000, width: content.preferredSize.width,
                          height: content.preferredSize.height), display: false)
    panel.orderBack(nil)
    let f = Fixture(state: state, host: host, panel: panel, content: content)
    settle(f)
    return f
  }

  private func wheel(_ delta: Int32, at point: CGPoint, phase: NSEvent.Phase = [],
                     momentum: NSEvent.Phase = []) throws -> NSEvent {
    let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                   wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0))
    // CoreGraphics' phase values differ from NSEvent.Phase (including the momentum end value).
    let direct: Int64 = switch phase {
    case .began: 1
    case .changed: 2
    case .ended: 4
    case .cancelled: 8
    case .mayBegin: 128
    default: 0
    }
    let kinetic: Int64 = switch momentum {
    case .began: 1
    case .changed: 2
    case .ended: 3
    default: 0
    }
    cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: direct)
    cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: kinetic)
    // As in CorcNestedWheelWiringTests, the never-shown window has no WindowServer association.
    // The process-local event reports this location directly in window coordinates.
    cg.location = CGPoint(x: point.x, y: (NSScreen.main?.frame.maxY ?? 0) - point.y)
    return try XCTUnwrap(NSEvent(cgEvent: cg))
  }

  private func askPoint(_ f: Fixture) -> CGPoint {
    f.host.convert(CGPoint(x: f.host.askScroll.viewport.midX, y: f.host.askScroll.viewport.midY), to: nil)
  }

  private func outerPoint(_ f: Fixture) -> CGPoint {
    f.host.convert(CGPoint(x: f.host.askScroll.viewport.midX, y: f.host.askScroll.viewport.minY - 10), to: nil)
  }

  func testPhasedAskKeepsItsTargetThroughMomentumAndNextGestureRechooses() throws {
    let f = fixture()
    defer { f.panel.close() }
    let ask = askPoint(f), outer = outerPoint(f)
    XCTAssertTrue(f.host.askScroll.viewport.contains(f.host.convert(ask, from: nil)))
    XCTAssertFalse(f.host.askScroll.viewport.contains(f.host.convert(outer, from: nil)))
    func send(_ delta: Int32, _ point: CGPoint, phase: NSEvent.Phase = [], momentum: NSEvent.Phase = []) throws {
      let event = try wheel(delta, at: point, phase: phase, momentum: momentum)
      XCTAssertEqual(event.phase, phase)
      XCTAssertEqual(event.momentumPhase, momentum)
      // Offscreen NSPanel.sendEvent does not replay synthetic momentum to its original hit view.
      // Deliver momentum to the host as AppKit does for a real flick; direct phases use panel dispatch.
      if momentum.isEmpty { f.panel.sendEvent(event) }
      else { f.host.scrollWheel(with: event) }
    }
    try send(-20, ask, phase: .began)
    try send(-20, outer, phase: .changed)
    try send(0, outer, phase: .ended)
    try send(-20, outer, momentum: .began)
    try send(-20, outer, momentum: .changed)
    try send(0, outer, momentum: .ended)
    XCTAssertEqual(f.host.askScroll.offset, 80, accuracy: 1)
    XCTAssertEqual(f.host.scroll.offset, 0, accuracy: 1)

    try send(-15, outer, phase: .began)
    try send(-15, ask, phase: .changed)
    try send(0, ask, phase: .ended)
    XCTAssertEqual(f.host.askScroll.offset, 80, accuracy: 1)
    XCTAssertEqual(f.host.scroll.offset, 30, accuracy: 1)
    try send(-10, ask) // A wheel without phases uses its own pointer after the gesture.
    XCTAssertEqual(f.host.askScroll.offset, 90, accuracy: 1)
    XCTAssertEqual(f.host.scroll.offset, 30, accuracy: 1)
  }

  func testPhasedAskHoldsBothEdgesInsteadOfTransferringRemainder() throws {
    let f = fixture()
    defer { f.panel.close() }
    let ask = askPoint(f), outer = outerPoint(f)
    f.host.askScroll.scroll(by: f.host.askScroll.overflow - 10)
    f.host.scrollWheel(with: try wheel(-40, at: ask, phase: .began))
    f.host.scrollWheel(with: try wheel(-40, at: outer, phase: .changed))
    f.host.scrollWheel(with: try wheel(0, at: outer, phase: .ended))
    f.host.scrollWheel(with: try wheel(-20, at: outer, momentum: .began))
    f.host.scrollWheel(with: try wheel(0, at: outer, momentum: .ended))
    XCTAssertEqual(f.host.askScroll.offset, f.host.askScroll.overflow, accuracy: 1)
    XCTAssertEqual(f.host.scroll.offset, 0, accuracy: 1)

    f.host.askScroll.scroll(by: -10_000)
    f.host.scroll.scroll(by: 80)
    f.host.scrollWheel(with: try wheel(40, at: ask, phase: .began))
    f.host.scrollWheel(with: try wheel(40, at: outer, phase: .changed))
    f.host.scrollWheel(with: try wheel(0, at: outer, phase: .ended))
    XCTAssertEqual(f.host.askScroll.offset, 0, accuracy: 1)
    XCTAssertEqual(f.host.scroll.offset, 80, accuracy: 1)
  }

  func testCancellationAndNoMomentumLetTheNextGestureChooseAgain() throws {
    let f = fixture()
    defer { f.panel.close() }
    let ask = askPoint(f), outer = outerPoint(f)
    f.host.scrollWheel(with: try wheel(-20, at: ask, phase: .began))
    f.host.scrollWheel(with: try wheel(0, at: outer, phase: .cancelled))
    let hint = try wheel(0, at: ask, phase: .mayBegin)
    XCTAssertEqual(hint.phase, .mayBegin)
    f.host.scrollWheel(with: hint) // A hint at the ask does not capture the gesture that begins outside it.
    f.host.scrollWheel(with: try wheel(-20, at: outer, phase: .began))
    f.host.scrollWheel(with: try wheel(0, at: ask, phase: .ended)) // No momentum follows.
    f.host.scrollWheel(with: try wheel(-10, at: ask))
    f.host.scrollWheel(with: try wheel(-20, at: ask, phase: .began))
    f.host.scrollWheel(with: try wheel(-20, at: outer, phase: .changed))
    f.host.scrollWheel(with: try wheel(0, at: outer, phase: .ended))
    XCTAssertEqual(f.host.askScroll.offset, 70, accuracy: 1)
    XCTAssertEqual(f.host.scroll.offset, 20, accuracy: 1)
  }

  func testCollapsedAskDoesNotSendItsMomentumToTheOuterBubbleInFloatingMode() throws {
    let f = fixture()
    defer { f.panel.close() }
    let ask = askPoint(f), outer = outerPoint(f)
    f.panel.apply(.floating(onTop: true))
    f.host.scrollWheel(with: try wheel(-20, at: ask, phase: .began))
    f.state.expanded = false
    settle(f)
    XCTAssertEqual(f.host.askScroll.viewport, .zero)
    f.host.scrollWheel(with: try wheel(-20, at: outer, phase: .ended))
    f.host.scrollWheel(with: try wheel(-20, at: outer, momentum: .began))
    f.host.scrollWheel(with: try wheel(0, at: outer, momentum: .ended))
    XCTAssertEqual(f.host.scroll.offset, 0, accuracy: 1)
    f.host.scrollWheel(with: try wheel(-20, at: outer, phase: .began))
    XCTAssertEqual(f.host.scroll.offset, 20, accuracy: 1)
    XCTAssertFalse(f.panel.canBecomeKey)
  }

  func testAskIndicatorTrackTakesPointerAndPagesOnlyTheAsks() throws {
    let f = fixture()
    defer { f.panel.close() }
    func bars(in view: NSView) -> [CorcBubbleScrollbarView] {
      (view as? CorcBubbleScrollbarView).map { [$0] } ?? view.subviews.flatMap(bars)
    }
    let bar = try XCTUnwrap(bars(in: f.host).first { $0.scroll === f.host.askScroll })
    XCTAssertGreaterThan(bar.bounds.height, 0)
    let point = bar.convert(CGPoint(x: bar.bounds.midX, y: bar.bounds.maxY - 5), to: nil)
    func event(_ type: NSEvent.EventType) throws -> NSEvent {
      try XCTUnwrap(NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: f.panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
        pressure: type == .leftMouseDown ? 1 : 0))
    }
    let down = try event(.leftMouseDown)
    let hit = try XCTUnwrap(f.panel.bubbleHit(down))
    XCTAssertTrue(hit === bar || hit.isDescendant(of: bar), "the shown ask track must receive its pointer hit")
    let responder = f.panel.firstResponder
    f.panel.sendEvent(down)
    f.panel.sendEvent(try event(.leftMouseUp))
    XCTAssertGreaterThan(f.host.askScroll.offset, 0)
    XCTAssertEqual(f.host.scroll.offset, 0, accuracy: 1)
    XCTAssertTrue(f.panel.firstResponder === responder)
  }

  private func press(_ hostPoint: CGPoint, in f: Fixture) {
    let point = f.host.convert(hostPoint, to: nil)
    func event(_ type: NSEvent.EventType, number: Int) -> NSEvent {
      NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: f.panel.windowNumber,
                         context: nil, eventNumber: number, clickCount: 1,
                         pressure: type == .leftMouseUp ? 0 : 1)!
    }
    let up = event(.leftMouseUp, number: 2)
    NSApp.postEvent(up, atStart: false)
    f.panel.sendEvent(event(.leftMouseDown, number: 1))
    f.panel.sendEvent(up)
    settle(f)
  }

  func testOrdinaryWheelTransfersUnusedTravelAcrossBothAskEdges() throws {
    let f = fixture()
    defer { f.panel.close() }
    XCTAssertGreaterThan(f.host.askScroll.overflow, 100)
    XCTAssertGreaterThan(f.host.scroll.overflow, 100)
    let point = f.host.convert(CGPoint(x: f.host.askScroll.viewport.midX,
                                       y: f.host.askScroll.viewport.midY), to: nil)
    let down = try wheel(-40, at: point)
    XCTAssertTrue(f.host.askScroll.viewport.contains(f.host.convert(down.locationInWindow, from: nil)))
    f.panel.sendEvent(down)
    XCTAssertEqual(f.host.askScroll.offset, 40, accuracy: 1)
    XCTAssertEqual(f.host.scroll.offset, 0, accuracy: 1)

    f.host.askScroll.scroll(by: -10_000)
    f.host.askScroll.scroll(by: f.host.askScroll.overflow - 15)
    let innerBottom = f.host.askScroll.overflow
    f.panel.sendEvent(down)
    XCTAssertEqual(f.host.askScroll.offset, innerBottom, accuracy: 1)
    XCTAssertEqual(f.host.scroll.offset, 25, accuracy: 1, "unused points continue into the outer bubble")

    f.host.askScroll.scroll(by: -10_000)
    f.host.scroll.scroll(by: -10_000)
    f.host.scroll.scroll(by: 80)
    settle(f)
    let topPoint = f.host.convert(CGPoint(x: f.host.askScroll.viewport.midX,
                                          y: f.host.askScroll.viewport.midY), to: nil)
    f.panel.sendEvent(try wheel(40, at: topPoint))
    XCTAssertEqual(f.host.askScroll.offset, 0, accuracy: 1)
    XCTAssertEqual(f.host.scroll.offset, 40, accuracy: 1)
  }

  func testCollapseAndReorderResetTheClippedAskPosition() {
    let f = fixture()
    defer { f.panel.close() }
    f.host.askScroll.scroll(by: 90)
    XCTAssertEqual(f.host.askScroll.offset, 90)
    f.state.expanded = false
    settle(f)
    XCTAssertEqual(f.host.askScroll.offset, 0)
    XCTAssertEqual(f.host.askScroll.viewport, .zero)
    f.state.expanded = true
    settle(f)
    f.host.askScroll.scroll(by: 80)
    f.state.order = ["Open pane", "Show", "Later", "Details"]
    settle(f)
    XCTAssertEqual(f.host.askScroll.offset, 0, "a new first ask opens at its top")
  }

  func testEveryMeasuredButtonCanBeRevealedThroughBothViewports() throws {
    let f = fixture()
    defer { f.panel.close() }
    XCTAssertEqual(Set(f.state.buttonFrames.keys), Set(f.state.order))
    for name in f.state.order {
      for startAtBottom in [false, true] {
        f.host.askScroll.scroll(by: -10_000)
        if startAtBottom { f.host.askScroll.scroll(by: 10_000) }
        f.host.scroll.scroll(by: -10_000)
        f.host.scroll.scroll(by: 60)
        settle(f)
        let frame = try XCTUnwrap(f.state.buttonFrames[name])
        let viewport = f.host.askScroll.viewport
        // The fixture's ask viewport starts at y=58 in the outer content, and is translated
        // by the outer offset only in hosting coordinates.
        let outerViewport = viewport.offsetBy(dx: 0, dy: f.host.scroll.offset)
        let inner = CorcBubbleScroll.askContentFrame(frame, in: outerViewport, offset: f.host.askScroll.offset)
        f.host.askScroll.reveal(inner)
        f.host.scroll.reveal(CorcBubbleScroll.focusedButtonFrame(frame, in: outerViewport))
        settle(f)
        let moved = try XCTUnwrap(f.state.buttonFrames[name])
        XCTAssertGreaterThanOrEqual(moved.minY, outerViewport.minY - 1, name)
        XCTAssertLessThanOrEqual(moved.maxY, outerViewport.maxY + 1, name)
        XCTAssertGreaterThanOrEqual(moved.minY, f.host.scroll.offset - 1, name)
        XCTAssertLessThanOrEqual(moved.maxY, f.host.scroll.offset + f.host.scroll.visibleHeight + 1, name)
      }
    }
  }

  func testTabTraversesAndRevealsEveryAskButton() throws {
    _ = NSApplication.shared
    guard NSApp.isFullKeyboardAccessEnabled else {
      throw XCTSkip("Buttons are absent from Tab traversal in the current macOS keyboard setting")
    }
    let f = fixture()
    defer { f.panel.close() }
    f.host.askScroll.scroll(by: -10_000)
    settle(f)
    XCTAssertEqual(f.host.askScroll.offset, 0)
    XCTAssertTrue(f.panel.focusBubbleTextInput())
    settle(f)
    let field = f.panel.firstResponder
    let tab = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: f.panel.windowNumber, context: nil, characters: "\t", charactersIgnoringModifiers: "\t",
      isARepeat: false, keyCode: 48))
    for (index, name) in (f.state.order + [f.state.order[0]]).enumerated() {
      f.panel.sendEvent(tab)
      settle(f)
      let responder = try XCTUnwrap(f.panel.firstResponder as? NSView)
      let focused = f.host.convert(responder.bounds, from: responder)
      let button = try XCTUnwrap(f.state.buttonFrames[name])
      XCTAssertTrue(button.contains(focused), "Tab \(index) must focus \(name), got \(focused) outside \(button)")
      XCTAssertGreaterThanOrEqual(focused.minY, f.host.scroll.offset - 1)
      XCTAssertLessThanOrEqual(focused.maxY, f.host.scroll.offset + f.host.scroll.visibleHeight + 1)
    }
    XCTAssertFalse(f.panel.firstResponder === field)
    f.host.askScroll.scroll(by: 10_000)
    let manual = f.host.askScroll.offset
    settle(f)
    XCTAssertEqual(f.host.askScroll.offset, manual, "manual scrolling does not repeat the focus reveal")
  }

  func testAReorderedFocusedButtonRemainsInTheAskViewport() throws {
    _ = NSApplication.shared
    guard NSApp.isFullKeyboardAccessEnabled else {
      throw XCTSkip("Buttons are absent from Tab traversal in the current macOS keyboard setting")
    }
    let f = fixture()
    defer { f.panel.close() }
    XCTAssertTrue(f.panel.focusBubbleTextInput())
    settle(f)
    let tab = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: f.panel.windowNumber, context: nil, characters: "\t", charactersIgnoringModifiers: "\t",
      isARepeat: false, keyCode: 48))
    f.panel.sendEvent(tab)
    f.panel.sendEvent(tab)
    settle(f)
    let before = try XCTUnwrap(f.panel.firstResponder as? NSView)
    XCTAssertTrue(try XCTUnwrap(f.state.buttonFrames["Later"]).contains(f.host.convert(before.bounds, from: before)))

    f.state.order = ["Open pane", "Details", "Show", "Later"]
    settle(f)
    let after = try XCTUnwrap(f.panel.firstResponder as? NSView)
    let focused = f.host.convert(after.bounds, from: after)
    let intended = try XCTUnwrap(f.state.buttonFrames["Later"])
    XCTAssertTrue(intended.contains(focused), "reordering must preserve the intended focused button")
    let viewport = f.host.askScroll.viewport.offsetBy(dx: 0, dy: f.host.scroll.offset)
    XCTAssertGreaterThanOrEqual(focused.minY + f.host.scroll.offset, viewport.minY - 1)
    XCTAssertLessThanOrEqual(focused.maxY + f.host.scroll.offset, viewport.maxY + 1)
  }

  func testFloatingTabAfterCollapseAndExpandUsesTheNewFirstAsk() throws {
    _ = NSApplication.shared
    guard NSApp.isFullKeyboardAccessEnabled else {
      throw XCTSkip("Buttons are absent from Tab traversal in the current macOS keyboard setting")
    }
    let f = fixture()
    defer { f.panel.close() }
    f.panel.apply(.floating(onTop: true))
    XCTAssertNil(f.panel.parent)
    XCTAssertEqual(f.panel.level, .floating)
    f.state.expanded = false
    settle(f)
    XCTAssertEqual(f.host.askScroll.viewport, .zero)
    f.state.order = ["Open pane", "Show", "Later", "Details"]
    f.state.expanded = true
    settle(f)
    XCTAssertEqual(f.host.askScroll.offset, 0)
    XCTAssertTrue(f.panel.focusBubbleTextInput())
    settle(f)
    let tab = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: f.panel.windowNumber, context: nil, characters: "\t", charactersIgnoringModifiers: "\t",
      isARepeat: false, keyCode: 48))
    f.panel.sendEvent(tab)
    settle(f)
    let responder = try XCTUnwrap(f.panel.firstResponder as? NSView)
    let first = try XCTUnwrap(f.state.buttonFrames["Open pane"])
    XCTAssertTrue(first.contains(f.host.convert(responder.bounds, from: responder)))
  }

  func testClippedAskDoesNotTakeAPressInTheVisibleSpaceBelowTheViewport() throws {
    let f = fixture(cap: 250)
    defer { f.panel.close() }
    let visible = try XCTUnwrap(f.state.buttonFrames["Show"])
    let hidden = try XCTUnwrap(f.state.buttonFrames["Details"])
    let viewport = f.host.askScroll.viewport
    XCTAssertLessThan(visible.minY, viewport.maxY)
    XCTAssertGreaterThan(hidden.minY, viewport.maxY)
    XCTAssertLessThan(hidden.minY, f.host.bounds.maxY)
    press(CGPoint(x: visible.minX + 12, y: visible.minY + 8), in: f)
    XCTAssertEqual(f.state.actions, ["Show"], "control: a visible button acts in the offscreen panel")
    press(CGPoint(x: hidden.minX + 12, y: hidden.minY + 8), in: f)
    XCTAssertEqual(f.state.actions, ["Show"], "the hidden button must not act through clipped content")
  }
}
