import AppKit
import SwiftUI

/// The painted thumb and its pointer target read the same top-down geometry.
struct CorcBubbleThumb {
  let height: CGFloat
  let travel: CGFloat
  let top: CGFloat

  init?(visible: CGFloat, content: CGFloat, offset: CGFloat) {
    guard visible > 0, content > visible else { return nil }
    height = min(visible, max(visible * visible / content, 16))
    travel = visible - height
    top = travel * CorcBubbleScrollModel.clamped(offset, content: content, visible: visible) / (content - visible)
  }
}

/// A transparent mouse target inside the trailing padding. SwiftUI still draws the thumb.
struct CorcBubbleScrollbar: NSViewRepresentable {
  let scroll: CorcBubbleScrollModel

  func makeNSView(context: Context) -> CorcBubbleScrollbarView {
    CorcBubbleScrollbarView(scroll: scroll)
  }

  func updateNSView(_ view: CorcBubbleScrollbarView, context: Context) {
    view.scroll = scroll
  }
}

@MainActor
final class CorcBubbleScrollbarView: NSView {
  var scroll: CorcBubbleScrollModel
  private var grabFraction: CGFloat?

  init(scroll: CorcBubbleScrollModel) {
    self.scroll = scroll
    super.init(frame: .zero)
    setAccessibilityElement(false)
  }

  required init?(coder: NSCoder) { nil }

  override var isFlipped: Bool { true }
  override var needsPanelToBecomeKey: Bool { false }
  override var mouseDownCanMoveWindow: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { window?.parent != nil }

  private var thumb: CorcBubbleThumb? {
    guard !bounds.isEmpty, !isHiddenOrHasHiddenAncestor else { return nil }
    return CorcBubbleThumb(visible: scroll.visibleHeight, content: scroll.contentHeight, offset: scroll.offset)
  }

  override func mouseDown(with event: NSEvent) {
    if window?.parent != nil { NSApp.preventWindowOrdering() }
    grabFraction = nil
    guard !event.modifierFlags.contains(.control), let thumb else { return }
    let y = convert(event.locationInWindow, from: nil).y - bounds.minY
    if thumb.travel > 0, (thumb.top...thumb.top + thumb.height).contains(y) {
      grabFraction = (y - thumb.top) / thumb.height
    } else {
      scroll.scrollPage(toward: y < thumb.top + thumb.height / 2 ? .top : .bottom)
    }
  }

  override func mouseDragged(with event: NSEvent) {
    guard let grip = grabFraction else { return }
    guard let thumb, thumb.travel > 0 else {
      grabFraction = nil
      return
    }
    let y = convert(event.locationInWindow, from: nil).y - bounds.minY
    let target = (y - grip * thumb.height) / thumb.travel * scroll.overflow
    scroll.scroll(to: target)
  }

  override func mouseUp(with event: NSEvent) { grabFraction = nil }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    if newSize.height <= 0 || newSize.width <= 0 { grabFraction = nil }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    grabFraction = nil
  }
}
