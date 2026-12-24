import AppKit
import XCTest

@testable import FileWorkspaceCore

/// Settings ▸ Editor's view options on a real editor built as `CodeEditorView.makeNSView` builds it —
/// text view, scroll view, line-number ruler, `EditorTextSync` — in an off-screen window (memory note
/// headless-appkit-geometry-tests). Geometry is read from the layout manager, never from pixels.
@MainActor
final class EditorViewOptionsTests: XCTestCase, NSTextViewDelegate {
  private var window: NSWindow!
  private var scrollView: NSScrollView!
  private var textView: CompositionTrackingTextView!
  private var ruler: LineNumberRulerView!
  private var sync: EditorTextSync!
  private var reports: [String] = []

  override func tearDown() async throws {
    window?.close()
    window = nil
    try await super.tearDown()
  }

  /// The editor as `CodeEditorView.makeNSView` builds it, holding `text`, with `options` applied.
  private func makeEditor(_ text: String, options: EditorViewOptions = EditorViewOptions()) {
    _ = NSApplication.shared
    window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 400, height: 300), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    textView = CompositionTrackingTextView()
    textView.isRichText = false
    textView.allowsUndo = true
    textView.textContainerInset = NSSize(width: 6, height: 8)
    textView.font = EditorStyle.font(ofSize: options.fontSize)
    sync = EditorTextSync { [unowned self] text, _ in reports.append(text) }
    textView.delegate = self
    textView.textStorage?.setAttributedString(PlainTextStyler.attributedString(for: text, fontSize: options.fontSize))
    sync.attach(to: textView)
    textView.isVerticallyResizable = true
    textView.autoresizingMask = [.width]
    textView.minSize = .zero
    textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    scrollView = NSScrollView()
    scrollView.hasVerticalScroller = true
    scrollView.documentView = textView
    ruler = LineNumberRulerView(textView: textView, scrollView: scrollView)
    scrollView.hasVerticalRuler = true
    scrollView.verticalRulerView = ruler
    ruler.invalidateLineNumbers()
    options.apply(to: scrollView, replacing: nil)
    window.contentView = scrollView
    window.makeFirstResponder(textView)
    layOut()
  }

  // The text view's delegate, as `CodeEditorView.Coordinator` is: changes and undo go through the sync.

  func textDidChange(_ notification: Notification) {
    sync.textDidChange(in: textView)
  }

  func undoManager(for view: NSTextView) -> UndoManager? {
    sync.undoManager
  }

  private func layOut() {
    scrollView.tile()
    textView.layoutManager?.ensureLayout(for: textView.textContainer!)
  }

  /// How many lines the layout gives the text's line `number` (1-based): 1 unless it wraps.
  private func fragments(ofLine number: Int) -> Int {
    let text = textView.string as NSString
    var range = NSRange(location: 0, length: 0)
    for _ in 1...number {
      range = text.lineRange(for: NSRange(location: NSMaxRange(range), length: 0))
    }
    let layoutManager = textView.layoutManager!
    let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
    var count = 0
    layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, _, _ in count += 1 }
    return count
  }

  /// One key at a time, as a person types, each followed by a run-loop pass (undo coalescing needs it).
  private func type(_ text: String, at offset: Int) {
    textView.setSelectedRange(NSRange(location: offset, length: 0))
    for character in text {
      textView.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
      RunLoop.current.run(mode: .default, before: .distantPast)
    }
  }

  private let longLine = String(repeating: "wrap me ", count: 60)

  /// The width of the text column: the clip view's, less the gutter (a content inset of the clip view).
  private var textColumnWidth: CGFloat {
    let insets = scrollView.contentView.contentInsets
    return scrollView.contentSize.width - insets.left - insets.right
  }

  // MARK: Wrapping

  func testUnwrappedLinesStayOneLineAndWrappingFoldsThemBack() {
    makeEditor("short\n\(longLine)\n")
    XCTAssertGreaterThan(fragments(ofLine: 2), 1, "wrapped by default, as before Settings")
    XCTAssertEqual(textView.frame.width, textColumnWidth, accuracy: 1)

    EditorViewOptions(wrapsLines: false).apply(to: scrollView, replacing: EditorViewOptions())
    layOut()
    XCTAssertEqual(fragments(ofLine: 2), 1)
    XCTAssertGreaterThan(textView.frame.width, textColumnWidth, "the long line scrolls sideways")
    XCTAssertTrue(scrollView.hasHorizontalScroller)

    EditorViewOptions().apply(to: scrollView, replacing: EditorViewOptions(wrapsLines: false))
    layOut()
    XCTAssertGreaterThan(fragments(ofLine: 2), 1)
    XCTAssertEqual(textView.frame.width, textColumnWidth, accuracy: 1)
    XCTAssertFalse(scrollView.hasHorizontalScroller)
  }

  // MARK: Line numbers and font size

  func testLineNumbersHideAndShowTheGutter() {
    makeEditor("one\ntwo\n")
    let width = scrollView.contentSize.width
    XCTAssertTrue(scrollView.rulersVisible)
    XCTAssertEqual(textView.frame.width, width - ruler.ruleThickness, accuracy: 0.5, "the gutter takes its width")

    EditorViewOptions(showsLineNumbers: false).apply(to: scrollView, replacing: EditorViewOptions())
    layOut()
    XCTAssertFalse(scrollView.rulersVisible)
    XCTAssertNil(ruler.superview)
    XCTAssertEqual(textView.frame.width, width, accuracy: 0.5)

    EditorViewOptions().apply(to: scrollView, replacing: EditorViewOptions(showsLineNumbers: false))
    layOut()
    XCTAssertTrue(scrollView.rulersVisible)
    XCTAssertEqual(textView.frame.width, width - ruler.ruleThickness, accuracy: 0.5)
  }

  /// Typed text takes the new size, and the gutter's numbers grow with it (10 pt beside 13 pt text).
  func testAFontSizeReachesTypedTextAndTheGutter() {
    makeEditor("one\n")
    let gutterAt13 = ruler.ruleThickness

    EditorViewOptions(fontSize: 18).apply(to: scrollView, replacing: EditorViewOptions())
    type("x", at: 4)

    let typed = textView.textStorage!.attribute(.font, at: 4, effectiveRange: nil) as? NSFont
    XCTAssertEqual(typed?.pointSize, 18)
    XCTAssertEqual(textView.font?.pointSize, 18)
    XCTAssertGreaterThan(ruler.ruleThickness, gutterAt13)
    XCTAssertEqual(LineNumberRulerView.numberFont(forEditorSize: 13).pointSize, 10, "today's gutter")
  }

  /// A new editor's text arrives highlighted at the size already set; applying the options must not
  /// flatten its bold runs to the plain font.
  func testTextAlreadyAtTheSizeKeepsItsHighlightFonts() {
    makeEditor("let x\n")
    let bold = EditorStyle.font(ofSize: 13, weight: .bold)
    textView.textStorage?.addAttribute(.font, value: bold, range: NSRange(location: 0, length: 3))

    EditorViewOptions().apply(to: scrollView, replacing: nil)

    XCTAssertEqual(textView.textStorage!.attribute(.font, at: 0, effectiveRange: nil) as? NSFont, bold)
  }

  // MARK: Unsaved edits

  /// The unsaved-edits guard: every option change, and back, keeps the SAME text view with the typed
  /// text, the caret, and the undo history — and reports no text change, so the buffer is untouched.
  func testEveryOptionChangeKeepsTheTextViewItsUnsavedTextCaretAndUndo() {
    makeEditor("saved line\n\(longLine)\n")
    type("DRAFT ", at: 0)
    let typed = textView.string
    let caret = textView.selectedRange()
    let reported = reports.count
    XCTAssertEqual(reports.last, typed)

    var current = EditorViewOptions()
    for next in [
      EditorViewOptions(fontSize: 18), EditorViewOptions(fontSize: 18, wrapsLines: false),
      EditorViewOptions(fontSize: 18, wrapsLines: false, showsLineNumbers: false),
      EditorViewOptions(fontSize: 9, wrapsLines: true, showsLineNumbers: false), EditorViewOptions(),
    ] {
      next.apply(to: scrollView, replacing: current)
      current = next
      layOut()
      XCTAssertTrue(scrollView.documentView === textView, "\(next): the text view was replaced")
      XCTAssertTrue(textView.string.utf8.elementsEqual(typed.utf8), "\(next): the text changed")
      XCTAssertEqual(textView.selectedRange(), caret, "\(next): the caret moved")
    }
    XCTAssertEqual(reports.count, reported, "an option change reported a text change")

    XCTAssertTrue(window.tryToPerform(Selector(("undo:")), with: nil))
    XCTAssertEqual(textView.string, "saved line\n\(longLine)\n", "⌘Z still undoes the typing")
    XCTAssertEqual(reports.last, textView.string)
  }
}
