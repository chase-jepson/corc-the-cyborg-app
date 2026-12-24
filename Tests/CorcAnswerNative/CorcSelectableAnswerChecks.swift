import AppKit
import CorcAvatarHost
import SwiftUI

/// Compile with CorcSelectableAnswer.swift and run offscreen. No app bundle or global pasteboard is used.
@main @MainActor
enum CorcSelectableAnswerChecks {
  private static var checks = 0

  private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    precondition(condition(), message)
    checks += 1
  }

  private static func scroll(_ lines: [String], cap: CGFloat = 180,
                             style: NSScroller.Style = .legacy) -> CorcAnswerScrollView {
    let scroll = CorcAnswerScrollView()
    scroll.drawsBackground = false
    scroll.autohidesScrollers = true
    let clip = CorcAnswerClipView()
    clip.drawsBackground = false
    scroll.contentView = clip
    scroll.verticalScroller = CorcAnswerScroller()
    let document = CorcAnswerDocumentView()
    document.setAccessibilityElement(false)
    scroll.documentView = document
    scroll.lines = lines
    scroll.cap = cap
    scroll.preferredScrollerStyle = { style }
    return scroll
  }

  private static func document(_ scroll: CorcAnswerScrollView) -> CorcAnswerDocumentView {
    scroll.documentView as! CorcAnswerDocumentView
  }

  private static func copy(_ text: CorcAnswerTextView, phrase: String) {
    let range = (text.string as NSString).range(of: phrase)
    expect(range.location != NSNotFound, "selection exists in original text")
    text.setSelectedRange(range)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let plain = NSPasteboard.PasteboardType(rawValue: "NSStringPboardType")
    expect(text.writeSelection(to: board, type: plain), "native plain text Copy succeeds")
    expect(board.string(forType: plain) == phrase, "Copy preserves exact grapheme-safe bytes")
    expect(!text.writeSelection(to: board, type: .rtf), "answer Copy has no rich-text payload")
  }

  @available(macOS 26, *)
  private static func checkInheritedFont() {
    let line = "Reading position in a long selectable answer with enough words to wrap."
    func content(_ size: CGFloat) -> some View {
      CorcSelectableAnswer(lines: [line], cap: 120) { _, _ in }
        .font(.system(size: size))
        .frame(width: 180)
    }
    func nativeScroll(in view: NSView) -> CorcAnswerScrollView? {
      if let scroll = view as? CorcAnswerScrollView { return scroll }
      return view.subviews.lazy.compactMap { nativeScroll(in: $0) }.first
    }
    let host = NSHostingView(rootView: content(13))
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 180, height: 160),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    let scroll = nativeScroll(in: host)!
    let text = document(scroll).items[0]
    let firstHeight = scroll.naturalHeight
    let selected = (line as NSString).range(of: "position")
    text.setSelectedRange(selected)
    host.rootView = content(24)
    host.layoutSubtreeIfNeeded()
    _ = host.fittingSize
    expect(scroll.font.pointSize == 24, "selectable answer uses the enclosing SwiftUI font")
    expect((text.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize == 24,
           "TextKit uses the larger font")
    expect(scroll.naturalHeight > firstHeight, "changing the font updates the wrapped answer height")
    expect(text.selectedRange() == selected, "a font change keeps the native selection")
  }

  static func main() {
    _ = NSApplication.shared
    if #available(macOS 26, *) { checkInheritedFont() }
    let reporter = CorcSelectableAnswer.Coordinator()
    var measured: [([String], CGFloat)] = []
    reporter.onNaturalHeight = { measured.append(($0, $1)) }
    reporter.report(16, lines: ["First"])
    reporter.report(32, lines: ["Second"])
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    expect(measured.count == 1 && measured[0].0 == ["Second"] && measured[0].1 == 32,
           "each deferred height belongs to the answer that produced it")

    for lines in [
      ["One short answer."],
      ["First paragraph.\nSecond paragraph.\n\nFourth paragraph."],
      ["One line.\n"],
      ["", "Second item after an explicit blank item."],
      ["Claude is signed out.", "Sign in to Claude or Codex for typed answers."],
      ["naïve résumé 👨🏿‍🚀 🏳️‍🌈 ありがとう שלום e\u{301}\n\nA B, tabs\there, العربية العبرية हिंदी Ελληνικά."],
    ] {
      let view = scroll(lines, style: .overlay)
      let height = view.measure(width: 236)
      let doc = document(view)
      expect(doc.items.count == lines.count, "one native cell per answer item")
      expect(doc.lines == lines, "items retain exact newlines and Unicode")
      let axChildren = doc.accessibilityChildren() as? [NSView]
      expect(axChildren?.count == lines.count, "accessibility keeps every item")
      expect(zip(axChildren ?? [], doc.items).allSatisfy { $0 === $1 }, "accessibility follows item order")
      expect(view.contentSize.width == 236, "overlay uses tiled clip width")
      expect(doc.frame.height == height, "natural document height is reported separately")
      expect(view.frame.height == min(height, 180), "viewport follows the answer cap")
      let cellHeight = doc.items.reduce(CGFloat(0)) { $0 + $1.frame.height }
      expect(height == cellHeight + CGFloat(max(lines.count - 1, 0)) * 4, "only item boundaries add four points")
      for text in doc.items {
        expect(text.isSelectable && !text.isEditable && !text.drawsBackground, "real transparent selectable text")
        expect(text.frame.width == view.contentSize.width, "cell has final tile width")
        let layout = text.layoutManager!
        let container = text.textContainer!
        layout.ensureLayout(for: container)
        expect(text.frame.height >= ceil(layout.usedRect(for: container).maxY), "fallback glyph ink is not clipped")
        expect(text.accessibilityLabel() == nil && text.accessibilityValue() == text.string,
               "each cell exposes its text once through native accessibility")
      }
      if lines.count > 1 {
        let first = doc.items[0]
        let gap = NSPoint(x: 2, y: first.frame.maxY + 2)
        expect(doc.hitTest(gap) === doc, "document owns the inter-item blank hit")
      }
    }

    let sentence = "Selectable answer line 1: drag to select and Copy this real text."
    let long = (1...12).map { "Selectable answer line \($0): drag to select and Copy this real text." }.joined(separator: "\n")
    let legacy = scroll([long], cap: 90, style: .legacy)
    let natural = legacy.measure(width: 236)
    expect(natural > 90, "long answer overflows actual cap")
    expect(legacy.hasVerticalScroller, "overflow has a native thumb")
    expect(document(legacy).items[0].frame.width == legacy.contentSize.width, "legacy cell uses narrowed tile width")
    expect(legacy.contentSize.width < 236, "legacy scroller reserves its own width")
    copy(document(legacy).items[0], phrase: "nd Copy this ")
    expect(document(legacy).items[0].string.hasPrefix(sentence), "full long answer remains present")

    legacy.contentView.scroll(to: NSPoint(x: 0, y: 40))
    legacy.reflectScrolledClipView(legacy.contentView)
    expect(legacy.contentView.bounds.minY == 40, "inner clip can move")
    expect(legacy.measure(width: 236) == natural && legacy.contentView.bounds.minY == 40,
           "same-answer layout retains inner position")
    legacy.cap = 70
    _ = legacy.measure(width: 236)
    expect(legacy.contentView.bounds.minY == 40, "budget change retains inner position")
    legacy.lines = ["New answer."]
    _ = legacy.measure(width: 236)
    expect(legacy.contentView.bounds.minY == 0, "new answer starts at top")
    expect(!legacy.hasVerticalScroller, "fitting answer has no thumb")

    let unicode = scroll(["Before 👨🏿‍🚀 🏳️‍🌈 after"], style: .overlay)
    _ = unicode.measure(width: 236)
    copy(document(unicode).items[0], phrase: "👨🏿‍🚀 🏳️‍🌈")
    let text = document(unicode).items[0]
    text.setSelectedRange(NSRange(location: 0, length: 0))
    text.moveToBeginningOfDocument(nil)
    text.moveRightAndModifySelection(nil)
    expect(text.selectedRange().length > 0, "native keyboard selection works")

    print("PASS CorcSelectableAnswerChecks \(checks) assertions")
  }
}
