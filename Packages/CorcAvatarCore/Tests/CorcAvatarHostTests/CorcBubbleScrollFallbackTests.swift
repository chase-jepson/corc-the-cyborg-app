import Observation
import SwiftUI
import XCTest

@testable import CorcAvatarHost

/// Every control in the bubble stays reachable at any room: the bubble is bounded by its room and scrolls past it.
@MainActor
final class CorcBubbleScrollFallbackTests: XCTestCase {
  /// What the scrolled content measured for itself (its own height, however little of it shows).
  private final class Measured: @unchecked Sendable { var height: CGFloat = 0 }

  private struct Rows: View {
    let heights: [CGFloat]
    let measured: Measured
    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(heights.enumerated()), id: \.offset) { _, height in Color.blue.frame(width: 300, height: height) }
      }
      .background(GeometryReader { proxy in
        let _ = { measured.height = proxy.size.height }()
        Color.clear
      })
      .corcBubbleScrollFallback()
    }
  }

  private func host<V: View>(_ view: V, cap: CGSize? = nil) -> NSHostingView<AnyView> {
    _ = NSApplication.shared
    let host = NSHostingView(rootView: AnyView(view.environment(\.corcBubbleCap, cap)))
    host.frame = CGRect(origin: .zero, size: host.fittingSize)
    host.layoutSubtreeIfNeeded()
    return host
  }

  private func scrollView(in view: NSView) -> NSScrollView? {
    if let scroll = view as? NSScrollView { return scroll }
    for sub in view.subviews { if let found = scrollView(in: sub) { return found } }
    return nil
  }

  /// The review's cases: stack + answer + 3 topics (inner 524) at a 420 window, a lone 500 ask, asks only at room 380.
  func testTheBubbleStaysInsideItsRoomAndAllContentIsInsideTheScrollableArea() {
    for (name, rows, cap, bound) in [
      ("stack, answer and topics", [300, 120, 30, 30, 44] as [CGFloat], CGSize(width: 300, height: 420), 420.0),
      ("a lone 500 ask, no cap", [500], nil, 420.0),
      ("asks only at room 380", [520], CGSize(width: 300, height: 380), 380.0),
      ("a small cap", [400], CGSize(width: 300, height: 305), 305.0),
    ] as [(String, [CGFloat], CGSize?, CGFloat)] {
      let measured = Measured()
      let view = host(Rows(heights: rows, measured: measured), cap: cap)
      XCTAssertEqual(view.fittingSize.height, bound, "\(name): bounded by min(large limit, room)")
      XCTAssertEqual(measured.height, rows.reduce(0, +), accuracy: 0.5, "\(name): every row is inside the scrollable content")
      XCTAssertGreaterThan(measured.height, view.fittingSize.height, "\(name): more than shows, so it scrolls")
      XCTAssertNil(scrollView(in: view), "\(name): no AppKit scroll view wraps the bubble")
    }
  }

  /// A bubble that fits is exactly its content, with nothing to scroll.
  func testABubbleThatFitsKeepsItsSizeAndHasNothingToScroll() {
    for cap in [nil, CGSize(width: 300, height: 420), CGSize(width: 300, height: 260)] as [CGSize?] {
      let measured = Measured()
      let view = host(Rows(heights: [100, 60], measured: measured), cap: cap)
      XCTAssertEqual(view.fittingSize.height, 160, "cap \(String(describing: cap))")
      XCTAssertEqual(measured.height, 160, "nothing past the edge to scroll to")
    }
  }

  // MARK: - One view tree

  private final class Ids: @unchecked Sendable { var seen: [UUID] = [] }

  /// The view with state sits BELOW the fallback, as the question field and the ask stack do in the bubble.
  private struct Inner: View {
    let ids: Ids
    @State private var id = UUID()
    @State private var typed = ""
    @Environment(\.corcBubbleCap) private var cap
    var body: some View {
      let _ = { ids.seen.append(id); _ = cap }()
      TextField("q", text: $typed)
    }
  }

  private struct Stateful: View {
    let ids: Ids
    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        Inner(ids: ids)
        Color.blue.frame(width: 300, height: 500)
      }
      .corcBubbleScrollFallback()
    }
  }

  /// Crossing the threshold changes numbers only: the views below keep their state (typed text, focus, an
  /// expanded stack all live in @State).
  func testCrossingTheThresholdKeepsTheStateOfTheViewsBelow() {
    _ = NSApplication.shared
    let ids = Ids()
    let host = NSHostingView(rootView: AnyView(Stateful(ids: ids).environment(\.corcBubbleCap, nil)))
    host.frame = CGRect(origin: .zero, size: host.fittingSize)
    host.layoutSubtreeIfNeeded()
    for cap in [CGSize(width: 300, height: 200), CGSize(width: 300, height: 900), CGSize(width: 300, height: 250), nil] as [CGSize?] {
      host.rootView = AnyView(Stateful(ids: ids).environment(\.corcBubbleCap, cap))
      host.frame = CGRect(origin: .zero, size: host.fittingSize)
      host.layoutSubtreeIfNeeded()
    }
    XCTAssertGreaterThan(ids.seen.count, 3)
    XCTAssertEqual(Set(ids.seen).count, 1, "one identity across every threshold crossing: nothing was rebuilt")
  }

  // MARK: - Presses, the wheel and the offset

  private struct Pressable: View {
    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        Button("First") {}.buttonStyle(CorcLinkButtonStyle()).frame(width: 240, height: 40, alignment: .topLeading)
        Color.blue.frame(width: 240, height: 500)
      }
      .corcBubbleScrollFallback()
    }
  }

  private func overflowingPanel() -> (CorcPanelWindow, CorcPanelContentView, CorcBubbleHostingView) {
    _ = NSApplication.shared
    let host = CorcBubbleHostingView(bubble: AnyView(Pressable()))
    host.maxBubble = CGSize(width: 300, height: 200)
    let content = CorcPanelContentView(avatarView: NSView(), bubbleView: host, avatarHeight: 100)
    content.bubbleContent = host.measuredContent()
    let panel = CorcPanelWindow(contentView: content)
    panel.setFrame(CGRect(origin: CGPoint(x: -30_000, y: -30_000), size: content.preferredSize), display: false)
    content.layoutSubtreeIfNeeded()
    return (panel, content, host)
  }

  /// ⟲ THE GUARD for the docked-press regression: a press on a button in an OVERFLOWING bubble lands on the bubble
  /// host, which delays and cancels window ordering. A SwiftUI scroll view in the bubble becomes the hit view instead
  /// and every docked press raises the docked window.
  func testAPressOnAButtonInAnOverflowingBubbleLandsOnTheHostNotAScrollView() {
    let (panel, content, host) = overflowingPanel()
    defer { panel.close() }
    XCTAssertEqual(host.measuredContent()?.height ?? 0, 200, "bounded by the room, not by the 540 pt of content")
    XCTAssertGreaterThan(host.scroll.overflow, 0, "the bubble overflows")
    let words = CGPoint(x: host.frame.minX + 12, y: host.frame.maxY - 12)
    let hit = content.hitTest(words)
    XCTAssertTrue(hit === host, "the press lands on \(String(describing: hit)), not the host")
    // Further down, over the blue block, the host still takes it.
    XCTAssertTrue(content.hitTest(CGPoint(x: host.frame.minX + 12, y: host.frame.minY + 40)) === host)
  }

  func testTheWheelMovesAnOverflowingBubbleAndAFittingBubbleLeavesTheEventAlone() throws {
    let (panel, _, host) = overflowingPanel()
    defer { panel.close() }
    let recorder = WheelRecorder()
    host.nextResponder = recorder
    XCTAssertEqual(host.scroll.offset, 0)
    host.scrollWheel(with: try wheel(deltaY: -40))
    XCTAssertEqual(host.scroll.offset, 40, "a swipe up moves the parts up")
    XCTAssertEqual(recorder.count, 0, "the bubble took it")
    host.scrollWheel(with: try wheel(deltaY: 10_000))
    XCTAssertEqual(host.scroll.offset, 0, "never past the top")
    host.scrollWheel(with: try wheel(deltaY: -10_000))
    XCTAssertEqual(host.scroll.offset, host.scroll.overflow, "never past the end")

    let fitting = CorcBubbleHostingView(bubble: AnyView(Color.blue.frame(width: 240, height: 80)))
    fitting.frame = CGRect(origin: .zero, size: fitting.fittingSize)
    fitting.layoutSubtreeIfNeeded()
    let other = WheelRecorder()
    fitting.nextResponder = other
    fitting.scrollWheel(with: try wheel(deltaY: -40))
    XCTAssertEqual(other.count, 1, "a bubble that fits passes the event on")
    XCTAssertEqual(fitting.scroll.offset, 0)
  }

  func testTheOffsetFollowsAContentThatShrinksAndANewFieldIsRevealed() {
    let model = CorcBubbleScrollModel()
    model.measure.content = 500
    model.measure.visible = 200
    model.scroll(by: 300)
    XCTAssertEqual(model.offset, 300)
    model.measure.content = 250
    model.clampToContent()
    XCTAssertEqual(model.offset, 50, "no gap past the end of the shrunk content")
    model.measure.content = 150
    model.clampToContent()
    XCTAssertEqual(model.offset, 0, "a bubble that fits is not scrolled")
    model.measure.content = 500
    model.reveal(CGRect(x: 0, y: 400, width: 200, height: 30))
    XCTAssertEqual(model.offset, 400 + 30 - 200 + 4, "a field below the edge is brought into view")
    model.reveal(CGRect(x: 0, y: 10, width: 200, height: 30))
    XCTAssertEqual(model.offset, 6, "and one above it")
  }

  /// The layout never shows a gap even before the model catches up.
  func testTheLayoutClampsTheOffsetItself() {
    let measured = Measured()
    let model = CorcBubbleScrollModel()
    model.measure.content = 500
    model.measure.visible = 200
    model.scroll(by: 300)
    let top = MinYProbe()
    let host = host(
      ShrinkingRows(height: 250, top: top).environment(\.corcBubbleScroll, model), cap: CGSize(width: 300, height: 200))
    _ = measured
    XCTAssertEqual(host.fittingSize.height, 200)
    XCTAssertEqual(top.minY, -50, accuracy: 0.5, "content 250 in 200: at most 50 up, not 300")
  }

  private final class MinYProbe: @unchecked Sendable { var minY: CGFloat = .nan }

  private struct ShrinkingRows: View {
    let height: CGFloat
    let top: MinYProbe
    var body: some View {
      Color.blue.frame(width: 300, height: height)
        .background(GeometryReader { proxy in
          let _ = { top.minY = proxy.frame(in: .named("outer")).minY }()
          Color.clear
        })
        .corcBubbleScrollFallback()
        .coordinateSpace(name: "outer")
    }
  }

  private final class WheelRecorder: NSResponder {
    var count = 0
    override func scrollWheel(with event: NSEvent) { count += 1 }
  }

  private func wheel(deltaY: Int32) throws -> NSEvent {
    let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: deltaY, wheel2: 0, wheel3: 0))
    return try XCTUnwrap(NSEvent(cgEvent: cg))
  }

  /// No AppKit scroll view in the fallback: the source of the modifier holds none.
  func testTheFallbackSourceUsesNoScrollView() throws {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Sources/CorcAvatarHost/Panel/CorcBubbleScroll.swift")
    let code = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
      .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
    XCTAssertFalse(code.contains("ScrollView"), "a SwiftUI scroll view takes the hit and raises a docked window")
    XCTAssertFalse(code.contains("ViewThatFits"))
  }

  // MARK: - Round 6

  private func spin() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }

  private final class Probe: @unchecked Sendable { var minY: CGFloat = .nan; var width: CGFloat = .nan }

  /// A real wheel event visibly moves the content in the laid-out view (so `offset` must stay observed).
  func testARealWheelEventVisiblyMovesTheContent() throws {
    _ = NSApplication.shared
    let probe = Probe()
    struct Tall: View {
      let probe: Probe
      var body: some View {
        Color.blue.frame(width: 240, height: 500)
          .background(GeometryReader { proxy in
            let _ = { probe.minY = proxy.frame(in: .named("outer")).minY }()
            Color.clear
          })
          .corcBubbleScrollFallback()
          .coordinateSpace(name: "outer")
      }
    }
    let host = CorcBubbleHostingView(bubble: AnyView(Tall(probe: probe)))
    host.maxBubble = CGSize(width: 300, height: 200)
    host.frame = CGRect(origin: .zero, size: host.fittingSize)
    host.layoutSubtreeIfNeeded()
    XCTAssertEqual(probe.minY, 0, accuracy: 0.5)
    host.scrollWheel(with: try wheel(deltaY: -60))
    spin()
    host.layoutSubtreeIfNeeded()
    XCTAssertEqual(probe.minY, -60, accuracy: 0.5, "the content moved up on screen")
  }

  @Observable
  final class HeightBox { var value: CGFloat = 500 }

  /// The HOST's layout() trims the offset when the content shrinks (a bare model call is not the host).
  func testTheHostTrimsTheOffsetWhenItsContentShrinks() throws {
    _ = NSApplication.shared
    let box = HeightBox()
    struct Rows: View {
      let box: HeightBox
      var body: some View { Color.blue.frame(width: 240, height: box.value).corcBubbleScrollFallback() }
    }
    let host = CorcBubbleHostingView(bubble: AnyView(Rows(box: box)))
    host.maxBubble = CGSize(width: 300, height: 200)
    host.frame = CGRect(origin: .zero, size: host.fittingSize)
    host.layoutSubtreeIfNeeded()
    host.scrollWheel(with: try wheel(deltaY: -10_000))
    XCTAssertEqual(host.scroll.offset, 300)
    box.value = 250
    for _ in 0..<5 {
      spin()
      host.frame = CGRect(origin: .zero, size: host.fittingSize)
      host.layoutSubtreeIfNeeded()
      host.layout()
    }
    XCTAssertEqual(host.scroll.offset, 50, "trimmed to the shrunk content by the host's own layout")
  }

  /// The focused field's frame can stay put while the display room shrinks. The host must bring it
  /// back into view using the new visible height, without waiting for another key or click.
  func testTheHostRevealsAFocusedFieldWhenItsRoomShrinks() {
    _ = NSApplication.shared
    let host = CorcBubbleHostingView(
      bubble: AnyView(Color.blue.frame(width: 240, height: 500).corcBubbleScrollFallback()))
    host.maxBubble = CGSize(width: 300, height: 300)
    host.frame = CGRect(origin: .zero, size: host.fittingSize)
    host.layoutSubtreeIfNeeded()
    host.scroll.setFocus(CGRect(x: 0, y: 450, width: 200, height: 30))
    XCTAssertEqual(host.scroll.offset, 184)

    host.maxBubble = CGSize(width: 300, height: 100)
    for _ in 0..<5 {
      spin()
      host.frame = CGRect(origin: .zero, size: host.fittingSize)
      host.layoutSubtreeIfNeeded()
      host.layout()
    }
    XCTAssertEqual(host.scroll.visibleHeight, 100)
    XCTAssertEqual(host.scroll.offset, 384, "the focused field is visible after the room shrinks")
  }

  func testTheHostKeepsManualScrollingWithAFocusedFieldWhenRoomIsUnchanged() {
    _ = NSApplication.shared
    let host = CorcBubbleHostingView(
      bubble: AnyView(Color.blue.frame(width: 240, height: 500).corcBubbleScrollFallback()))
    host.maxBubble = CGSize(width: 300, height: 200)
    host.frame = CGRect(origin: .zero, size: host.fittingSize)
    host.layoutSubtreeIfNeeded()
    host.layout()
    host.scroll.setFocus(CGRect(x: 0, y: 450, width: 200, height: 30))
    XCTAssertEqual(host.scroll.offset, 284)

    host.scroll.scroll(by: -284)
    host.layoutSubtreeIfNeeded()
    host.layout()
    XCTAssertEqual(host.scroll.offset, 0, "an ordinary layout must not pull the field back over earlier asks")
  }

  /// A new ask opens at the top, a closed bubble forgets its offset, and a focused field still wins.
  func testANewAskOpensAtTheTopAndAClosedBubbleForgetsItsOffset() {
    _ = NSApplication.shared
    let model = CorcBubbleScrollModel()
    func view(key: Int, shown: Bool = true) -> AnyView {
      AnyView(
        Group {
          if shown { Color.blue.frame(width: 240, height: 500).corcBubbleScrollFallback(resetOn: AnyHashable(key)) }
        }
        .environment(\.corcBubbleScroll, model).environment(\.corcBubbleCap, CGSize(width: 300, height: 200)))
    }
    let host = NSHostingView(rootView: view(key: 1))
    host.frame = CGRect(origin: .zero, size: host.fittingSize)
    host.layoutSubtreeIfNeeded()
    model.scroll(by: 300)
    XCTAssertEqual(model.offset, 300)
    host.rootView = view(key: 2)
    spin(); host.layoutSubtreeIfNeeded(); spin()
    XCTAssertEqual(model.offset, 0, "the next ask opens at the top")
    model.scroll(by: 120)
    host.rootView = view(key: 2, shown: false)
    spin(); host.layoutSubtreeIfNeeded(); spin()
    XCTAssertEqual(model.offset, 0, "a close forgets the offset")
  }

  func testAFocusedFieldStaysInViewThroughAResetAndAClickOnCorc() {
    let model = CorcBubbleScrollModel()
    model.measure.content = 500
    model.measure.visible = 200
    model.setFocus(CGRect(x: 0, y: 450, width: 200, height: 30))
    XCTAssertEqual(model.offset, 450 + 30 - 200 + 4, "focus brings the field in")
    model.reset()
    XCTAssertEqual(model.offset, 284, "a new ask arrives: the focused field wins over the top")
    model.scroll(by: -284)
    model.revealFocused()
    XCTAssertEqual(model.offset, 284, "a click on Corc brings it back")
    model.setFocus(nil)
    model.reset()
    XCTAssertEqual(model.offset, 0, "with no field focused, the top wins")
  }

  /// A click on Corc with the cursor already in the field still brings the field into view.
  func testAClickOnCorcRevealsAFieldThatIsAlreadyFocused() {
    _ = NSApplication.shared
    struct Tall: View {
      @State private var text = ""
      var body: some View {
        VStack(alignment: .leading, spacing: 0) {
          TextField("q", text: $text).frame(width: 200, height: 30)
          Color.blue.frame(width: 240, height: 500)
        }
        .corcBubbleScrollFallback()
      }
    }
    let host = CorcBubbleHostingView(bubble: AnyView(Tall()))
    host.maxBubble = CGSize(width: 300, height: 200)
    let content = CorcPanelContentView(avatarView: NSView(), bubbleView: host, avatarHeight: 100)
    content.bubbleContent = host.measuredContent()
    let panel = CorcPanelWindow(contentView: content)
    defer { panel.close() }
    panel.setFrame(CGRect(origin: CGPoint(x: -30_000, y: -30_000), size: content.preferredSize), display: false)
    content.layoutSubtreeIfNeeded()
    host.scroll.setFocus(CGRect(x: 0, y: 0, width: 200, height: 30).offsetBy(dx: 0, dy: 450))
    host.scroll.scroll(by: -1000)
    XCTAssertEqual(host.scroll.offset, 0)
    _ = panel.focusBubbleTextInput()
    XCTAssertEqual(host.scroll.offset, 284, "revealed on the first click")
    host.scroll.scroll(by: -1000)
    _ = panel.focusBubbleTextInput()
    XCTAssertEqual(host.scroll.offset, 284, "and on a second one, with the cursor already in the field")
  }

  func testVoiceOverCanScrollThePartsAndTheBarSitsAtTheEdge() throws {
    let model = CorcBubbleScrollModel()
    model.measure.content = 500
    model.measure.visible = 200
    model.scrollPage(toward: .bottom)
    XCTAssertEqual(model.offset, 160)
    model.scrollPage(toward: .top)
    XCTAssertEqual(model.offset, 0)
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Sources/CorcAvatarHost/Panel/CorcBubbleScroll.swift")
    XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains(".accessibilityScrollAction { model.scrollPage(toward: $0) }"))
  }

  /// Tall content with a narrow child still fills the proposed width: the bar sits at the bubble's edge.
  func testTheFallbackTakesTheProposedWidthEvenForNarrowContent() {
    _ = NSApplication.shared
    let probe = Probe()
    struct Narrow: View {
      let probe: Probe
      var body: some View {
        Color.blue.frame(width: 100, height: 500)
          .corcBubbleScrollFallback()
          .background(GeometryReader { proxy in
            let _ = { probe.width = proxy.size.width }()
            Color.clear
          })
          .frame(width: 360)
      }
    }
    let host = NSHostingView(rootView: Narrow(probe: probe).environment(\.corcBubbleCap, CGSize(width: 360, height: 200)))
    host.frame = CGRect(origin: .zero, size: host.fittingSize)
    host.layoutSubtreeIfNeeded()
    XCTAssertEqual(probe.width, 360, "not the child's 100")
  }
}
