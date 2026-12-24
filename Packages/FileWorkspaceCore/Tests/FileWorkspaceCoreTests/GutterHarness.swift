import AppKit
import XCTest

@testable import FileWorkspaceCore

/// A real NSScrollView + NSTextView + LineNumberRulerView, configured like `CodeEditorView`, hosted
/// in a borderless off-screen window that is never ordered front. Drives scrolling and edits
/// headlessly so the gutter's geometry can be asserted without launching the app.
@MainActor
final class GutterHarness {
  let window: NSWindow
  let scrollView: NSScrollView
  let textView: NSTextView
  let layoutManager = CountingLayoutManager()
  let ruler: LineNumberRulerView
  let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)

  init(text: String, width: CGFloat = 500, height: CGFloat = 300) {
    _ = NSApplication.shared
    window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: width, height: height),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .aqua)

    // The same TextKit 1 stack the app's text view falls back to once anything reads its
    // `layoutManager`, built by hand so the layout manager can count its queries.
    let storage = NSTextStorage()
    storage.addLayoutManager(layoutManager)
    let container = NSTextContainer(
      size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    layoutManager.addTextContainer(container)
    textView = NSTextView(frame: .zero, textContainer: container)
    textView.isRichText = false
    textView.allowsUndo = true
    textView.textContainerInset = NSSize(width: 6, height: 8)
    textView.isVerticallyResizable = true
    textView.isHorizontallyResizable = false
    textView.autoresizingMask = [.width]
    textView.minSize = NSSize(width: 0, height: 0)
    textView.maxSize = NSSize(
      width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    textView.textContainer?.widthTracksTextView = true

    scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: height))
    scrollView.hasVerticalScroller = true
    scrollView.hasHorizontalScroller = false
    scrollView.documentView = textView

    ruler = LineNumberRulerView(textView: textView, scrollView: scrollView)
    scrollView.hasVerticalRuler = true
    scrollView.rulersVisible = true
    scrollView.verticalRulerView = ruler

    window.contentView?.addSubview(scrollView)
    textView.frame.size.width = scrollView.contentSize.width
    reload(text)
  }

  /// Plain `line N` rows: no descenders, no wrapping, so line N's band is pure arithmetic.
  nonisolated static func numberedLines(_ count: Int) -> String {
    (1...count).map { "line \($0)" }.joined(separator: "\n") + "\n"
  }

  var lineHeight: CGFloat { textView.layoutManager!.defaultLineHeight(for: font) }
  var containerTop: CGFloat { textView.textContainerOrigin.y }
  var scrollY: CGFloat { scrollView.contentView.bounds.minY }

  /// Where line `number`'s top sits in the gutter's coordinates at the current scroll position.
  func expectedTop(ofLine number: Int) -> CGFloat {
    containerTop + CGFloat(number - 1) * lineHeight - scrollY
  }

  /// Replaces the whole document, as a file reload or a highlight result landing does.
  func reload(_ text: String) {
    textView.textStorage?.setAttributedString(
      NSAttributedString(string: text, attributes: [.font: font]))
    settle()
  }

  func scroll(toY y: CGFloat) {
    scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
    scrollView.reflectScrolledClipView(scrollView.contentView)
  }

  /// Types `text` at the start of line `number`, the way a keystroke or a paste arrives.
  func type(_ text: String, atStartOfLine number: Int) {
    let offset = GoToLine.offset(forLine: number, in: textView.string)
    textView.setSelectedRange(NSRange(location: offset, length: 0))
    textView.insertText(text, replacementRange: textView.selectedRange())
    settle()
  }

  /// Completes layout and resizes the document view, as AppKit does before the next draw. The gutter
  /// resizes first: a new thickness retiles the scroll view and narrows the text view, which
  /// invalidates any layout done before it.
  func settle() {
    ruler.invalidateLineNumbers()
    textView.layoutManager?.ensureLayout(for: textView.textContainer!)
    textView.sizeToFit()
  }

  /// Every label a full redraw of the gutter paints right now.
  func visibleLabels() -> [LineNumberLabel] {
    ruler.labelPlacements(in: ruler.bounds)
  }

  /// The first label whose line band is entirely inside the gutter.
  func firstFullyVisibleLabel() -> LineNumberLabel? {
    visibleLabels().first { $0.lineTop >= -0.5 }
  }
}

/// Counts line-fragment lookups — one per line the gutter walks — so a test can pin how much layout
/// a redraw touches without timing it.
final class CountingLayoutManager: NSLayoutManager {
  private(set) var lineFragmentQueries = 0

  override func lineFragmentRect(
    forGlyphAt glyphIndex: Int, effectiveRange effectiveGlyphRange: NSRangePointer?
  ) -> NSRect {
    lineFragmentQueries += 1
    return super.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: effectiveGlyphRange)
  }
}
