import AppKit
import Observation
import SwiftUI

/// Where the bubble's parts are scrolled to. The bubble is as tall as its content up to its room; past that, the
/// parts move up behind the bubble's edge and the wheel (`CorcBubbleHostingView.scrollWheel`) moves them. NO AppKit
/// scroll view wraps the bubble: SwiftUI's own scroll view becomes the hit view for a press, so the host's window
/// ordering rules (`shouldDelayWindowOrdering`, `preventWindowOrdering`) never run and a docked press raises the
/// docked window. The scrollbar takes presses only in the trailing padding.
@MainActor
@Observable
public final class CorcBubbleScrollModel {
  /// How far the parts are moved up. Clamped to the content on every change (`clampToContent`).
  public private(set) var offset: CGFloat = 0
  /// What the layout measured last (not observed: the layout writes it while it runs).
  @ObservationIgnored let measure = CorcBubbleScrollMeasure()

  /// The focused question field's frame in the content's coordinates, while it has focus (nil otherwise). A field
  /// that has focus stays in view: whenever the parts move or change, `revealFocused` brings it back.
  @ObservationIgnored public private(set) var focusRect: CGRect?

  /// The expanded ask viewport in the hosting view's coordinates. Only the host uses this to route a wheel.
  @ObservationIgnored var viewport: CGRect = .zero

  public init() {}

  public var contentHeight: CGFloat { measure.content }
  public var visibleHeight: CGFloat { measure.visible }
  /// How much of the content is out of view (0 when the bubble fits).
  public var overflow: CGFloat { Self.overflow(content: measure.content, visible: measure.visible) }

  public nonisolated static func overflow(content: CGFloat, visible: CGFloat) -> CGFloat {
    visible > 0 ? max(content - visible, 0) : 0
  }

  public nonisolated static func clamped(_ offset: CGFloat, content: CGFloat, visible: CGFloat) -> CGFloat {
    min(max(offset, 0), overflow(content: content, visible: visible))
  }

  /// Moves the parts by `delta` points (positive: further down the content). Returns false when the bubble fits.
  @discardableResult
  public func scroll(by delta: CGFloat) -> Bool {
    guard overflow > 0 else { return false }
    scroll(to: offset + delta)
    return true
  }

  /// Consume the travel this viewport can use and give the remainder to its containing bubble.
  func scrollWithRemainder(_ travel: CGFloat) -> CGFloat {
    let before = offset
    scroll(to: before + travel)
    return travel - (offset - before)
  }

  /// A new ask (or none) opens at the top. A focused field still wins: with text being typed it stays in view.
  public func reset() {
    scroll(to: 0)
    revealFocused()
  }

  /// Registers the focused field's frame (nil: no field has focus) and brings it into view.
  public func setFocus(_ rect: CGRect?) {
    focusRect = rect
    revealFocused()
  }

  /// Brings the focused field, if any, into view (a click on Corc, text typed, a frame that moved).
  public func revealFocused() {
    if let focusRect { reveal(focusRect) }
  }

  /// A page toward `edge` (VoiceOver's scroll action): `.top` shows what is above, `.bottom` what is below.
  public func scrollPage(toward edge: Edge) {
    let page = max(visibleHeight * 0.8, 40)
    switch edge {
    case .top: scroll(by: -page)
    case .bottom: scroll(by: page)
    default: break
    }
  }

  /// A bubble that shrinks never shows a gap: the offset follows the content.
  public func clampToContent() {
    scroll(to: offset)
  }

  /// Moves the parts just far enough that `rect` (in the content's coordinates, `CorcBubbleScroll.space`) shows.
  public func reveal(_ rect: CGRect, margin: CGFloat = 4) {
    guard overflow > 0, rect.height > 0 else { return }
    if rect.minY < offset {
      scroll(to: rect.minY - margin)
    } else if rect.maxY > offset + visibleHeight {
      scroll(to: rect.maxY - visibleHeight + margin)
    }
  }

  func scroll(to value: CGFloat) {
    let next = Self.clamped(value, content: measure.content, visible: measure.visible)
    if next != offset { offset = next }
  }
}

/// The layout's measurements, written while it lays out and read by the model.
final class CorcBubbleScrollMeasure: @unchecked Sendable {
  var content: CGFloat = 0
  var visible: CGFloat = 0
}

/// The scrollable parts, the drawn thumb, and its mouse target. Proposes the child its ideal height, is as tall as that up to `bound`,
/// and places the child `offset` points up (clamped here too, so no frame shows a gap). The indicator is drawn only
/// while the bubble overflows.
struct CorcBubbleScrollLayout: Layout {
  var bound: CGFloat
  var trailingPadding: CGFloat
  var offset: CGFloat
  let measure: CorcBubbleScrollMeasure

  static let indicatorWidth: CGFloat = 3
  static let indicatorInset: CGFloat = 3

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let content = subviews.first else { return .zero }
    let size = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
    // The width asked for, so the bar sits at the bubble's edge even when the content is narrower.
    return CGSize(width: proposal.width ?? size.width, height: min(size.height, bound))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    guard let content = subviews.first else { return }
    let size = content.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
    measure.content = size.height
    measure.visible = bounds.height
    let moved = CorcBubbleScrollModel.clamped(offset, content: size.height, visible: bounds.height)
    content.place(
      at: CGPoint(x: bounds.minX, y: bounds.minY - moved), anchor: .topLeading,
      proposal: ProposedViewSize(width: bounds.width, height: size.height))
    guard subviews.count == 3 else { return }
    guard let thumb = CorcBubbleThumb(visible: bounds.height, content: size.height, offset: moved) else {
      for view in subviews.dropFirst() {
        view.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: 0, height: 0))
      }
      return
    }
    subviews[1].place(
      at: CGPoint(x: bounds.maxX - Self.indicatorInset - Self.indicatorWidth, y: bounds.minY + thumb.top),
      anchor: .topLeading, proposal: ProposedViewSize(width: Self.indicatorWidth, height: thumb.height))
    let railWidth = min(trailingPadding, bounds.width)
    subviews[2].place(
      at: CGPoint(x: bounds.maxX - railWidth, y: bounds.minY), anchor: .topLeading,
      proposal: ProposedViewSize(width: railWidth, height: bounds.height))
  }
}

public enum CorcBubbleScroll {
  /// The coordinate space of the scrolled parts: a view inside reads its frame there, whatever the offset.
  public static let space = "corcBubbleContent"
}

enum CorcAskScroll {
  /// The hosting view's coordinate space, used only to locate the expanded ask viewport for wheel routing.
  static let space = "corcAskHost"
}

private struct CorcAskViewportModifier: ViewModifier {
  @Environment(\.corcAskScroll) private var injected
  @State private var local = CorcBubbleScrollModel()
  let bound: CGFloat
  let resetKey: AnyHashable

  func body(content: Content) -> some View {
    let model = injected ?? local
    CorcBubbleScrollLayout(bound: max(bound, 0), trailingPadding: CorcBubbleBudget.edge, offset: model.offset,
                           measure: model.measure) {
      content.padding(.trailing, CorcBubbleBudget.edge)
      Capsule().fill(.secondary.opacity(0.55)).allowsHitTesting(false).accessibilityHidden(true)
      CorcBubbleScrollbar(scroll: model).accessibilityHidden(true)
    }
    .clipped()
    .contentShape(Rectangle())
    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(CorcAskScroll.space)) } action: {
      model.viewport = $0
      model.clampToContent()
    }
    .onChange(of: resetKey) { model.reset() }
    .onDisappear { model.viewport = .zero; model.reset() }
    .accessibilityScrollAction { model.scrollPage(toward: $0) }
  }
}

extension View {
  /// Clips the expanded asks to their own scrollable room, with a scrollbar in reserved trailing space.
  public func corcAskViewport(bound: CGFloat, resetOn key: AnyHashable) -> some View {
    modifier(CorcAskViewportModifier(bound: bound, resetKey: key))
  }
}

private struct CorcBubbleScrollModifier: ViewModifier {
  @Environment(\.corcBubbleCap) private var cap
  @Environment(\.corcBubbleScroll) private var injected
  @State private var local = CorcBubbleScrollModel()
  let resetKey: AnyHashable
  let trailingPadding: CGFloat

  func body(content: Content) -> some View {
    let model = injected ?? local
    let bound = min(CorcPanelLayout.BubbleSize.large.limit.height, cap?.height ?? .infinity)
    CorcBubbleScrollLayout(bound: bound, trailingPadding: trailingPadding, offset: model.offset, measure: model.measure) {
      content.coordinateSpace(name: CorcBubbleScroll.space)
      Capsule().fill(.secondary.opacity(0.55)).allowsHitTesting(false).accessibilityHidden(true)
      CorcBubbleScrollbar(scroll: model).accessibilityHidden(true)
    }
    .clipped()
    // A new ask, or none, opens at the top: the offset of the last one would hide its first lines.
    .onChange(of: resetKey) { model.reset() }
    .onDisappear { model.reset() }
    // VoiceOver has no wheel: the parts scroll by its scroll action.
    .accessibilityScrollAction { model.scrollPage(toward: $0) }
  }
}

extension View {
  /// Keeps every control in the bubble reachable at any room: the parts are as tall as they need up to the room,
  /// then move behind the edge with the wheel or the thin outer scrollbar. ONE view tree whatever the
  /// room, so the question field's text, its focus and an expanded stack keep their state. No scroll view.
  /// `resetOn` names what the parts show (the top ask): when it changes the offset returns to 0.
  /// Set `trailingPadding` to the empty space reserved by the caller for pointer input. A full-width control
  /// such as an inner scroller keeps its entire hit area when no padding was reserved.
  public func corcBubbleScrollFallback(resetOn key: AnyHashable = AnyHashable(0), trailingPadding: CGFloat = 0) -> some View {
    modifier(CorcBubbleScrollModifier(resetKey: key, trailingPadding: max(0, trailingPadding)))
  }
}

private struct CorcBubbleScrollKey: EnvironmentKey {
  static var defaultValue: CorcBubbleScrollModel? { nil }
}

private struct CorcAskScrollKey: EnvironmentKey {
  static var defaultValue: CorcBubbleScrollModel? { nil }
}

extension EnvironmentValues {
  /// The model the bubble's host owns, so the host's wheel handling and the views inside share one offset.
  public var corcBubbleScroll: CorcBubbleScrollModel? {
    get { self[CorcBubbleScrollKey.self] }
    set { self[CorcBubbleScrollKey.self] = newValue }
  }

  var corcAskScroll: CorcBubbleScrollModel? {
    get { self[CorcAskScrollKey.self] }
    set { self[CorcAskScrollKey.self] = newValue }
  }
}
