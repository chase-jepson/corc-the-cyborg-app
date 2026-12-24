import AppKit
import CorcAvatarHost
import SwiftUI

/// A press on any native part of an answer must leave a docked workspace behind the app in front.
/// AppKit still handles text selection, contextual Copy and scroller tracking itself.
@MainActor private func keepDockedAnswerBehind(_ view: NSView) {
  if view.window?.parent != nil { NSApp.preventWindowOrdering() }
}

@MainActor private func isDockedAnswer(_ view: NSView) -> Bool { view.window?.parent != nil }

final class CorcAnswerDocumentView: NSView {
  override var isFlipped: Bool { true }
  private(set) var lines: [String] = []
  private(set) var items: [CorcAnswerTextView] = []
  private var appliedFont: NSFont?

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override var needsPanelToBecomeKey: Bool { false }
  override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { isDockedAnswer(self) }
  override func mouseDown(with event: NSEvent) {
    keepDockedAnswerBehind(self)
    super.mouseDown(with: event)
  }
  override func rightMouseDown(with event: NSEvent) {
    keepDockedAnswerBehind(self)
    super.rightMouseDown(with: event)
  }

  /// Only a new answer replaces the native cells. Resizes preserve selection and scroll position.
  @discardableResult func configure(lines newLines: [String], font: NSFont) -> Bool {
    let changed = lines != newLines
    if changed {
      items.forEach { $0.removeFromSuperview() }
      lines = newLines
      items = newLines.map { _ in
        let text = CorcAnswerTextView()
        text.isEditable = false
        text.isSelectable = true
        text.isRichText = false
        text.drawsBackground = false
        text.isHorizontallyResizable = false
        text.isVerticallyResizable = false
        text.textContainerInset = .zero
        text.textContainer?.lineFragmentPadding = 0
        text.textContainer?.widthTracksTextView = true
        addSubview(text)
        return text
      }
    }
    if changed || appliedFont != font {
      for (text, line) in zip(items, lines) {
        if changed { text.string = line }
        let range = NSRange(location: 0, length: (line as NSString).length)
        text.textStorage?.addAttributes([.font: font, .foregroundColor: NSColor.labelColor], range: range)
      }
      appliedFont = font
    }
    return changed
  }

  /// TextKit measures at the text view's final width. The extra fragment keeps a trailing newline visible;
  /// the used rect also covers fallback-font lines whose ink extends below a SwiftUI Text estimate.
  @discardableResult func place(width: CGFloat, font: NSFont) -> CGFloat {
    var top: CGFloat = 0
    for (index, text) in items.enumerated() {
      text.setFrameSize(NSSize(width: width, height: max(text.frame.height, 1)))
      guard let container = text.textContainer, let layout = text.layoutManager else { continue }
      layout.ensureLayout(for: container)
      let used = layout.usedRect(for: container)
      let trailing = layout.extraLineFragmentRect
      let minimum = layout.defaultLineHeight(for: font)
      let height = ceil(max(used.maxY, trailing.maxY, minimum))
      text.frame = CGRect(x: 0, y: top, width: width, height: height)
      top += height + (index + 1 < items.count ? 4 : 0)
    }
    setFrameSize(NSSize(width: width, height: top))
    return top
  }
}

final class CorcAnswerClipView: NSClipView {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override var needsPanelToBecomeKey: Bool { false }
  override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { isDockedAnswer(self) }
  override func mouseDown(with event: NSEvent) {
    keepDockedAnswerBehind(self)
    super.mouseDown(with: event)
  }
  override func rightMouseDown(with event: NSEvent) {
    keepDockedAnswerBehind(self)
    super.rightMouseDown(with: event)
  }
}

final class CorcAnswerScroller: NSScroller {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override var needsPanelToBecomeKey: Bool { false }
  override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { isDockedAnswer(self) }
  override func mouseDown(with event: NSEvent) {
    keepDockedAnswerBehind(self)
    super.mouseDown(with: event)
  }
  override func rightMouseDown(with event: NSEvent) {
    keepDockedAnswerBehind(self)
    super.rightMouseDown(with: event)
  }
}

final class CorcAnswerScrollView: NSScrollView {
  private struct LayoutKey: Equatable {
    let lines: [String]
    let width: CGFloat
    let cap: CGFloat
    let font: NSFont
    let appearance: String
    let scrollerStyle: NSScroller.Style
  }

  private var key: LayoutKey?
  private var isMeasuring = false
  private(set) var naturalHeight: CGFloat = 0
  var lines: [String] = []
  var cap: CGFloat = 180
  var font = NSFont.preferredFont(forTextStyle: .body)
  var appearanceKey = ""
  /// Tests can supply both OS styles without changing the owner's global scrollbar preference.
  var preferredScrollerStyle: () -> NSScroller.Style = { NSScroller.preferredScrollerStyle }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override var needsPanelToBecomeKey: Bool { false }
  override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { isDockedAnswer(self) }
  override func mouseDown(with event: NSEvent) {
    keepDockedAnswerBehind(self)
    super.mouseDown(with: event)
  }
  override func rightMouseDown(with event: NSEvent) {
    keepDockedAnswerBehind(self)
    super.rightMouseDown(with: event)
  }

  override func layout() {
    super.layout()
    if !isMeasuring, frame.width > 0 { _ = measure(width: frame.width) }
  }

  /// The scroller is present only when the *current bubble budget* needs it. Tiling decides the clip width;
  /// a legacy scroller can narrow that width, so the cells are laid out again after it appears.
  @discardableResult func measure(width: CGFloat) -> CGFloat {
    guard width > 0, cap > 0, let document = documentView as? CorcAnswerDocumentView else { return 0 }
    let style = preferredScrollerStyle()
    let next = LayoutKey(lines: lines, width: width, cap: cap, font: font,
                         appearance: appearanceKey,
                         scrollerStyle: style)
    if key == next { return naturalHeight }
    guard !isMeasuring else { return naturalHeight }
    isMeasuring = true
    defer { isMeasuring = false }

    let previous = contentView.bounds.origin.y
    let changed = document.configure(lines: lines, font: font)
    scrollerStyle = style
    hasVerticalScroller = false
    setFrameSize(NSSize(width: width, height: cap))
    tile()
    var height = document.place(width: contentSize.width, font: font)
    if height > cap {
      hasVerticalScroller = true
      tile()
      height = document.place(width: contentSize.width, font: font)
    }
    setFrameSize(NSSize(width: width, height: min(height, cap)))
    tile()
    // A style change or final tiling can change the text container one more time.
    if document.frame.width != contentSize.width {
      height = document.place(width: contentSize.width, font: font)
      setFrameSize(NSSize(width: width, height: min(height, cap)))
      tile()
    }
    naturalHeight = height
    let limit = max(height - contentView.bounds.height, 0)
    contentView.scroll(to: NSPoint(x: 0, y: changed ? 0 : min(max(previous, 0), limit)))
    reflectScrolledClipView(contentView)
    key = next
    return height
  }
}

/// One native, read-only text cell per answer item. Internal newlines stay within their item; only item
/// boundaries get the four-point gap. The outer SwiftUI view still owns the field and Help buttons.
struct CorcSelectableAnswer: NSViewRepresentable {
  let lines: [String]
  let cap: CGFloat
  let onNaturalHeight: ([String], CGFloat) -> Void
  @Environment(\.colorScheme) private var colorScheme

  @MainActor final class Coordinator {
    var onNaturalHeight: ([String], CGFloat) -> Void = { _, _ in }
    private var last: ([String], CGFloat)?
    private var pending: ([String], CGFloat)?

    func report(_ height: CGFloat, lines: [String]) {
      if let last, last.0 == lines && last.1 == height { return }
      pending = (lines, height)
      DispatchQueue.main.async { [weak self] in
        guard let self, let pending = self.pending else { return }
        self.pending = nil
        self.last = pending
        self.onNaturalHeight(pending.0, pending.1)
      }
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> CorcAnswerScrollView {
    let scroll = CorcAnswerScrollView()
    scroll.drawsBackground = false
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = NSScroller.preferredScrollerStyle
    let clip = CorcAnswerClipView()
    clip.drawsBackground = false
    scroll.contentView = clip
    scroll.verticalScroller = CorcAnswerScroller()
    let document = CorcAnswerDocumentView()
    document.setAccessibilityElement(false)
    scroll.documentView = document
    return scroll
  }

  func updateNSView(_ scroll: CorcAnswerScrollView, context: Context) {
    configure(scroll, context: context)
    if scroll.frame.width > 0 {
      context.coordinator.report(scroll.measure(width: scroll.frame.width), lines: lines)
    }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: CorcAnswerScrollView,
                    context: Context) -> CGSize? {
    guard let width = proposal.width, width > 0 else { return nil }
    configure(scroll, context: context)
    let height = scroll.measure(width: width)
    context.coordinator.report(height, lines: lines)
    return CGSize(width: width, height: min(height, cap))
  }

  private func configure(_ scroll: CorcAnswerScrollView, context: Context) {
    scroll.lines = lines
    scroll.cap = cap
    if #available(macOS 26, *) {
      let environment = context.environment
      let font = environment.font ?? .body
      scroll.font = font.resolve(in: environment.fontResolutionContext).ctFont as NSFont
    } else {
      scroll.font = .preferredFont(forTextStyle: .body)
    }
    scroll.appearanceKey = String(describing: colorScheme)
    context.coordinator.onNaturalHeight = onNaturalHeight
  }
}
