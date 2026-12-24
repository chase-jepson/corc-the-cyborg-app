import SwiftUI

/// Reveals a newly focused button as soon as its frame is measured in the bubble's content coordinates.
/// After that first reveal the reader can scroll freely while the button keeps focus.
private struct CorcFocusedButtonReveal: ViewModifier {
  @Environment(\.corcBubbleScroll) private var scroll
  @Environment(\.corcAskScroll) private var askScroll
  @FocusState private var focused: Bool
  @State private var frame = CGRect.zero
  @State private var pending = false
  let innerViewport: CGRect?
  let scrollIntoView: (() -> Void)?
  let positionKey: AnyHashable

  func body(content: Content) -> some View {
    content
      .focused($focused)
      .onChange(of: focused) { _, nowFocused in
        pending = nowFocused
        if nowFocused { revealIfReady() }
      }
      .onChange(of: innerViewport) { revealIfReady() }
      .onChange(of: positionKey) { pending = focused }
      .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(CorcBubbleScroll.space)) } action: {
        frame = $0
        revealIfReady()
      }
  }

  private func revealIfReady() {
    guard focused, pending, frame.width > 0, frame.height > 0,
      frame.minX.isFinite, frame.minY.isFinite else { return }
    if let innerViewport, innerViewport.isEmpty { return }
    if let askScroll, innerViewport != nil, askScroll.visibleHeight <= 0 { return }
    pending = false
    guard let innerViewport else {
      scroll?.reveal(frame)
      return
    }
    let target = CorcBubbleScroll.focusedButtonFrame(frame, in: innerViewport)
    if let askScroll {
      let innerFrame = CorcBubbleScroll.askContentFrame(frame, in: innerViewport, offset: askScroll.offset)
      askScroll.reveal(innerFrame)
    } else if target.minY != frame.minY {
      scrollIntoView?()
    }
    scroll?.reveal(target)
  }
}

extension CorcBubbleScroll {
  /// Convert a focused button's outer-content frame to the ask viewport's scrollable content.
  static func askContentFrame(_ frame: CGRect, in viewport: CGRect, offset: CGFloat) -> CGRect {
    frame.offsetBy(dx: -viewport.minX, dy: offset - viewport.minY)
  }

  /// Bring the visible part of a nested button into the outer viewport, even when its list is taller than the bubble.
  static func focusedButtonFrame(_ frame: CGRect, in viewport: CGRect) -> CGRect {
    let y = max(viewport.minY, min(frame.minY, viewport.maxY - frame.height))
    return frame.offsetBy(dx: 0, dy: y - frame.minY).intersection(viewport)
  }
}

extension View {
  /// A button in a nested list supplies its viewport. A changed position key re-reveals a focused
  /// button after asks reorder, while ordinary manual scrolling leaves its position alone.
  public func corcRevealOnKeyboardFocus(
    in innerViewport: CGRect? = nil, scrollIntoView: (() -> Void)? = nil,
    revealOn positionKey: AnyHashable = AnyHashable(0)
  ) -> some View {
    modifier(CorcFocusedButtonReveal(innerViewport: innerViewport, scrollIntoView: scrollIntoView,
                                    positionKey: positionKey))
  }
}
