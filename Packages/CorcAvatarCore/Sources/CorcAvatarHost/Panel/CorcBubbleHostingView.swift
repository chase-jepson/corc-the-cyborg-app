import AppKit
import SwiftUI

/// Hosts the bubble U2 builds (`CorcBubbleProviding.bubbleView()` in the shell) and says when SwiftUI changes its
/// size, so the panel grows and shrinks with it (`CorcBubbleMeasure`). An empty bubble measures zero: the panel is
/// just the avatar.
@MainActor
public final class CorcBubbleHostingView: NSHostingView<AnyView> {
  /// SwiftUI invalidated the bubble's size. `CorcBubbleMeasure` sets it when it is built.
  public var onSizeChange: (() -> Void)?

  /// The most room the display leaves the bubble (from `CorcPanelLayout.place`); nil for no limit. The bubble's own
  /// SwiftUI follows it (`corcBubbleCap`): it wraps to the width and scrolls past the height.
  public var maxBubble: CGSize? {
    didSet { if maxBubble != oldValue { rootView = Self.limited(bubble, cap: maxBubble, scroll: scroll, askScroll: askScroll) } }
  }

  private let bubble: AnyView

  /// Where the bubble's parts are scrolled to when they are taller than the room (`corcBubbleScrollFallback`).
  public let scroll: CorcBubbleScrollModel
  let askScroll: CorcBubbleScrollModel
  private var lastVisibleHeight: CGFloat?
  private enum WheelTarget { case asks, bubble }
  private var gestureTarget: WheelTarget?

  public init(bubble: AnyView) {
    let scroll = CorcBubbleScrollModel()
    let askScroll = CorcBubbleScrollModel()
    self.bubble = bubble
    self.scroll = scroll
    self.askScroll = askScroll
    super.init(rootView: Self.limited(bubble, cap: nil, scroll: scroll, askScroll: askScroll))
  }

  public required init(rootView: AnyView) {
    self.bubble = rootView
    self.scroll = CorcBubbleScrollModel()
    self.askScroll = CorcBubbleScrollModel()
    super.init(rootView: rootView)
  }

  @available(*, unavailable)
  public required init?(coder: NSCoder) { nil }

  /// The bubble never asks for more than the large size's width; its height follows its content up to the cap.
  private static func limited(_ bubble: AnyView, cap: CGSize?, scroll: CorcBubbleScrollModel,
                              askScroll: CorcBubbleScrollModel) -> AnyView {
    let limit = CorcPanelLayout.BubbleSize.large.limit
    return AnyView(
      bubble
        .environment(\.corcBubbleCap, cap)
        .environment(\.corcBubbleScroll, scroll)
        .environment(\.corcAskScroll, askScroll)
        .coordinateSpace(name: CorcAskScroll.space)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: min(limit.width, cap?.width ?? .infinity), maxHeight: min(limit.height, cap?.height ?? .infinity)))
  }

  /// The panel is never key for a button: a press on an ask's button acts at once, on the first click.
  public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  /// Docked, a press on what SwiftUI draws in the host itself (words, the background, a button outside a scroll view)
  /// never brings a window forward, as on Corc (`CorcInteractionView`); floating, AppKit brings only Corc forward.
  /// Separate native hits in the bubble (the question field and answer's scroll view) take their presses directly.
  public override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { isDocked }

  /// A press on what the host draws never needs the panel key, so AppKit's own key change for a press passes it by
  /// (`CorcPanelWindow.becomesKeyOnlyIfNeeded`). The question field is an AppKit text field that needs it itself.
  public override var needsPanelToBecomeKey: Bool { false }

  public override func mouseDown(with event: NSEvent) {
    if isDocked { NSApp.preventWindowOrdering() }
    super.mouseDown(with: event)
  }

  /// The panel is a child of the workspace window.
  private var isDocked: Bool { window?.parent != nil }

  /// Ordinary wheels over the asks give unused travel to the outer bubble. A trackpad gesture stays with the
  /// viewport it began in, including momentum after the fingers lift; AppKit keeps delivering those events to this
  /// host even if their reported pointer location moves. The answer's separate native scroll view keeps its own route.
  public override func scrollWheel(with event: NSEvent) {
    let phased = !event.phase.isEmpty || !event.momentumPhase.isEmpty
    let overAsks = askScroll.viewport.contains(convert(event.locationInWindow, from: nil))
    if event.phase.contains(.began) {
      gestureTarget = overAsks ? .asks : .bubble
    } else if event.phase.contains(.mayBegin) || !phased {
      // mayBegin is only a hint; the next began chooses the actual gesture's target.
      gestureTarget = nil
    } else if gestureTarget == nil {
      gestureTarget = overAsks ? .asks : .bubble
    }
    let target = gestureTarget ?? (overAsks ? WheelTarget.asks : .bubble)
    defer {
      if event.phase.contains(.cancelled) || event.momentumPhase.contains(.ended)
        || event.momentumPhase.contains(.cancelled) {
        gestureTarget = nil
      }
    }

    let travel = Self.wheelTravel(event)
    if travel != 0, target == .asks {
      // A removed ask cannot hand its still-running flick to the outer bubble. Before #81, the separate
      // inner NSScrollView also held phased events at either boundary; only ordinary wheels hand off.
      guard !askScroll.viewport.isEmpty else { return }
      if phased { _ = askScroll.scroll(by: travel) }
      else {
        let remainder = askScroll.scrollWithRemainder(travel)
        if remainder != 0 { _ = scroll.scroll(by: remainder) }
      }
      return
    }
    guard travel != 0, scroll.scroll(by: travel) else {
      super.scrollWheel(with: event)
      return
    }
  }

  /// Points one notch of a mouse wheel moves.
  private static let wheelLine: CGFloat = 10

  /// Positive moves down the bubble's content. The panel's inner-edge route and this original host path use the
  /// same precise-point and discrete-line conversion, so a wheel keeps its distance when it reaches the outer part.
  static func wheelTravel(_ event: NSEvent) -> CGFloat {
    let delta = event.scrollingDeltaY
    return -(event.hasPreciseScrollingDeltas ? delta : delta * wheelLine)
  }

  /// A bubble that shrinks never shows a gap. When its visible room shrinks, a focused field stays in view;
  /// ordinary layouts leave the owner's manual scroll position alone.
  public override func layout() {
    super.layout()
    let visibleHeight = scroll.visibleHeight
    let roomShrank = lastVisibleHeight.map { visibleHeight < $0 - 0.5 } ?? false
    lastVisibleHeight = visibleHeight
    scroll.clampToContent()
    askScroll.clampToContent()
    if roomShrank { scroll.revealFocused() }
  }

  public override func invalidateIntrinsicContentSize() {
    super.invalidateIntrinsicContentSize()
    onSizeChange?()
  }

  /// What the bubble wants now: its ideal size, or nil when it shows nothing. SwiftUI applies a model change at the
  /// host's next layout, so the host lays out first: without it, a measure on the turn after the change reads the
  /// old size (and SwiftUI sends no size invalidation for it).
  public func measuredContent() -> CGSize? {
    layoutSubtreeIfNeeded()
    let size = fittingSize
    return size.width > 0 && size.height > 0 ? size : nil
  }
}

private struct CorcBubbleCapKey: EnvironmentKey {
  static let defaultValue: CGSize? = nil
}

extension EnvironmentValues {
  /// The most room the display leaves the bubble, or nil for none: a bubble view reads it to wrap to the width and
  /// to scroll past the height, so what it draws always fits its host.
  public var corcBubbleCap: CGSize? {
    get { self[CorcBubbleCapKey.self] }
    set { self[CorcBubbleCapKey.self] = newValue }
  }
}
