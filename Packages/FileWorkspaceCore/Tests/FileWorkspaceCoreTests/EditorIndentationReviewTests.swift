import AppKit
import XCTest

@testable import FileWorkspaceCore

/// Review round (review-settings-1112): the selection an indent edit leaves, IME, the no-op Shift-Tab,
/// line ends other than LF, the detection cap, tab width on screen, fonts off the main thread.
final class EditorIndentSelectionTests: XCTestCase {
  private let four = EditorIndentStyle(usesSpaces: true, width: 4)

  func testShiftTabWithACaretKeepsACaretOnItsLine() {
    let edit = EditorIndentation.backtab(in: "    hello\nworld\n", selection: NSRange(location: 6, length: 0), style: four)
    XCTAssertEqual(edit.replacement, "hello\n")
    XCTAssertEqual(edit.selection, NSRange(location: 2, length: 0))
  }

  func testShiftTabWithNothingToRemoveLeavesTheSelectionAlone() {
    let edit = EditorIndentation.backtab(in: "abc\nnext\n", selection: NSRange(location: 1, length: 0), style: four)
    XCTAssertEqual(edit.replacement, "abc\n")
    XCTAssertEqual(edit.selection, NSRange(location: 1, length: 0))
  }

  func testShiftTabWithACaretInsideTheRemovedIndentGoesToTheLineStart() {
    let edit = EditorIndentation.backtab(in: "x\n    hello\n", selection: NSRange(location: 4, length: 0), style: four)
    XCTAssertEqual(edit.selection, NSRange(location: 2, length: 0))
  }

  func testTabOverLinesKeepsTheSelectionEndWhereTheUsersWas() {
    // "a\nb\nc": select from a's start to the middle of c's line end... "a\nb\nc" length 5, select 0..5
    let edit = EditorIndentation.tab(in: "a\nb\nc", selection: NSRange(location: 0, length: 5), style: four)
    XCTAssertEqual(edit.replacement, "    a\n    b\n    c")
    XCTAssertEqual(edit.selection, NSRange(location: 4, length: 13), "starts after the first indent, ends at the end of c (17)")
    let part = EditorIndentation.tab(in: "ab\ncd\n", selection: NSRange(location: 1, length: 3), style: four)
    XCTAssertEqual(part.selection, NSRange(location: 5, length: 7), "both ends move by the indents before them")
  }

  func testASelectionEndingAtALineStartDoesNotGrowOntoTheNextLine() {
    let edit = EditorIndentation.tab(in: "a\nb\nc", selection: NSRange(location: 0, length: 4), style: four)
    XCTAssertEqual(edit.replacement, "    a\n    b\n")
    XCTAssertEqual(edit.selection, NSRange(location: 4, length: 8), "ends at the start of c, shifted by two indents")
  }

  func testASelectionOverAWholeLinesTextIndentsTheLine() {
    let edit = EditorIndentation.tab(in: "abc\nxyz", selection: NSRange(location: 0, length: 3), style: four)
    XCTAssertEqual(edit.replacement, "    abc\n")
    XCTAssertEqual(edit.range, NSRange(location: 0, length: 4))
    let partial = EditorIndentation.tab(in: "abc\nxyz", selection: NSRange(location: 0, length: 2), style: four)
    XCTAssertEqual(partial.replacement, "    ", "part of a line is replaced, as before")
  }

  func testCROnlyAndUnicodeLineEndsAreLines() {
    XCTAssertEqual(
      EditorIndentation.tab(in: "a\rb\rc", selection: NSRange(location: 0, length: 5), style: four).replacement,
      "    a\r    b\r    c")
    XCTAssertEqual(
      EditorIndentation.tab(in: "a\u{2028}b", selection: NSRange(location: 0, length: 3), style: four).replacement,
      "    a\u{2028}    b")
    XCTAssertEqual(
      EditorIndentation.backtab(in: "    a\r    b", selection: NSRange(location: 0, length: 11), style: four).replacement,
      "a\rb")
    XCTAssertEqual(
      EditorIndentation.newline(in: "  a\rb", selection: NSRange(location: 5, length: 0)), "\n", "line b has no indent")
  }

  func testDetectionSeesCROnlyLines() {
    let text = "a\r  b\r    c\r  d\r"
    XCTAssertEqual(
      EditorIndentation.style(for: text, settings: EditorIndentSettings(tabSize: 4)),
      EditorIndentStyle(usesSpaces: true, width: 2))
  }
}

final class EditorIndentDetectionCapTests: XCTestCase {
  func testOnlyTheFirstTenThousandLinesAreRead() {
    let many = String(repeating: "x\n", count: 25_000)
    XCTAssertEqual(EditorIndentation.linesRead(in: many), EditorIndentation.maxLinesRead)
    XCTAssertEqual(EditorIndentation.linesRead(in: "a\nb"), 2)
    XCTAssertEqual(EditorIndentation.linesRead(in: ""), 0)
  }

  func testIndentationPastTheCapIsNotSeen() {
    let text = String(repeating: "x\n", count: EditorIndentation.maxLinesRead) + String(repeating: "\ty\n", count: 50)
    XCTAssertEqual(
      EditorIndentation.style(for: text, settings: EditorIndentSettings()), EditorIndentStyle(usesSpaces: true, width: 4))
  }
}

@MainActor
final class EditorIndentKeysReviewTests: XCTestCase {
  private let four = EditorIndentStyle(usesSpaces: true, width: 4)
  private var window: NSWindow!
  private var view: NSTextView!
  private var delegate: Delegate!

  @MainActor private final class Delegate: NSObject, NSTextViewDelegate {
    let undo = UndoManager()
    var changes = 0
    func undoManager(for view: NSTextView) -> UndoManager? { undo }
    func textDidChange(_ notification: Notification) { changes += 1 }
  }

  override func setUp() async throws {
    _ = NSApplication.shared
    window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 400, height: 200), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    view = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
    view.isRichText = false
    view.allowsUndo = true
    delegate = Delegate()
    view.delegate = delegate
    window.contentView?.addSubview(view)
    window.makeFirstResponder(view)
  }

  override func tearDown() async throws {
    window.close()
    window = nil
    view = nil
    delegate = nil
  }

  private func press(_ selector: Selector) -> Bool {
    EditorIndentKeys.handle(selector, in: view, style: four)
  }

  private func type(_ text: String) {
    view.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
  }

  func testTypingAfterShiftTabChangesOnlyTheExpectedText() {
    view.string = "    hello\nworld\n"
    view.setSelectedRange(NSRange(location: 6, length: 0))
    XCTAssertTrue(press(#selector(NSResponder.insertBacktab(_:))))
    XCTAssertEqual(view.string, "hello\nworld\n")
    XCTAssertEqual(view.selectedRange(), NSRange(location: 2, length: 0))
    type("x")
    XCTAssertEqual(view.string, "hexllo\nworld\n", "no line is lost")
  }

  func testTypingAfterATabOverLinesReplacesNothingPastTheSelection() {
    view.string = "a\nb\nc\n"
    view.setSelectedRange(NSRange(location: 0, length: 3))
    XCTAssertTrue(press(#selector(NSResponder.insertTab(_:))))
    XCTAssertEqual(view.string, "    a\n    b\nc\n")
    XCTAssertEqual(view.selectedRange(), NSRange(location: 4, length: 7))
    type("Z")
    XCTAssertEqual(view.string, "    Z\nc\n", "only the selected text goes, as it would have")
  }

  func testMarkedTextLeavesTheKeysToTheInputMethod() {
    view.string = "  a"
    view.setSelectedRange(NSRange(location: 3, length: 0))
    view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    let before = view.string
    XCTAssertFalse(press(#selector(NSResponder.insertNewline(_:))))
    XCTAssertFalse(press(#selector(NSResponder.insertTab(_:))))
    XCTAssertEqual(view.string, before)
  }

  func testShiftTabWithNothingToRemoveIsNoChangeAtAll() {
    view.string = "abc\nnext\n"
    view.setSelectedRange(NSRange(location: 1, length: 0))
    delegate.undo.removeAllActions()
    let changesBefore = delegate.changes
    XCTAssertTrue(press(#selector(NSResponder.insertBacktab(_:))))
    XCTAssertEqual(view.string, "abc\nnext\n")
    XCTAssertEqual(view.selectedRange(), NSRange(location: 1, length: 0))
    XCTAssertFalse(delegate.undo.canUndo, "no undo step")
    XCTAssertEqual(delegate.changes, changesBefore, "no textDidChange")
  }
}

@MainActor
final class EditorTabWidthTests: XCTestCase {
  private func xAfterTab(tabSize: Int) -> (x: CGFloat, column: CGFloat) {
    _ = NSApplication.shared
    let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 200))
    textView.isRichText = false
    textView.textContainerInset = .zero
    textView.textContainer?.lineFragmentPadding = 0
    textView.textStorage?.setAttributedString(
      PlainTextStyler.attributedString(for: "\tX\n", fontSize: 13, fontFamily: "Menlo", tabSize: tabSize))
    let layout = textView.layoutManager!
    layout.ensureLayout(for: textView.textContainer!)
    let font = EditorStyle.font(ofSize: 13, family: "Menlo")
    return (
      layout.location(forGlyphAt: layout.glyphIndexForCharacter(at: 1)).x,
      font.advancement(forGlyph: font.glyph(withName: "space")).width
    )
  }

  func testATabCharacterDrawsTabSizeColumnsWide() {
    for size in [2, 4, 8] {
      let measured = xAfterTab(tabSize: size)
      XCTAssertEqual(measured.x, CGFloat(size) * measured.column, accuracy: 0.5, "tab size \(size)")
    }
  }

  func testTheStyleAndTheHighlightCarryTheTabWidth() {
    let style = EditorStyle(appearance: .light, fontSize: 13, fontFamily: "Menlo", tabSize: 8)
    let plain = PlainTextStyler.attributedString(for: "\tx", style: style)
    let interval = (plain.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.defaultTabInterval
    XCTAssertEqual(interval ?? 0, 8 * style.font.advancement(forGlyph: style.font.glyph(withName: "space")).width, accuracy: 0.01)
    let highlighted = HighlightNormalizer.normalized(NSAttributedString(string: "\tx"), style: style)
    XCTAssertEqual(
      (highlighted.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.defaultTabInterval, interval)
    XCTAssertEqual(style.with(tabSize: 2).tabSize, 2)
    XCTAssertEqual(style.with(fontSize: 14).tabSize, 8)
  }

  func testOptionsPutTheTabWidthOnTypedText() {
    _ = NSApplication.shared
    let textView = CompositionTrackingTextView()
    let scrollView = NSScrollView()
    scrollView.documentView = textView
    EditorViewOptions(tabSize: 8).apply(to: scrollView, replacing: nil)
    XCTAssertEqual(
      (textView.typingAttributes[.paragraphStyle] as? NSParagraphStyle)?.defaultTabInterval,
      EditorStyle.paragraphStyle(tabSize: 8, font: EditorStyle.font(ofSize: 13)).defaultTabInterval)
    EditorViewOptions(tabSize: 2).apply(to: scrollView, replacing: EditorViewOptions(tabSize: 8))
    XCTAssertEqual(
      (textView.defaultParagraphStyle)?.defaultTabInterval,
      EditorStyle.paragraphStyle(tabSize: 2, font: EditorStyle.font(ofSize: 13)).defaultTabInterval)
  }
}

final class EditorFontThreadTests: XCTestCase {
  func testAFamilyResolvesOffTheMainThread() async {
    let result = await Task.detached { () -> (String?, String?, String?) in
      (
        EditorStyle.font(ofSize: 13, family: "Menlo").familyName,
        EditorStyle.font(ofSize: 13, weight: .bold, family: "Menlo").familyName,
        EditorStyle.font(ofSize: 13, family: "No Such Font Family 123").familyName
      )
    }.value
    XCTAssertEqual(result.0, "Menlo")
    XCTAssertEqual(result.1, "Menlo")
    XCTAssertNotEqual(result.2, "No Such Font Family 123")
  }

  /// `NSFontManager` is main-thread only and `EditorStyle.font` runs on the highlight queue's task: the
  /// font comes from descriptors (CoreText). A thread test cannot go red on a lucky run, so the source is pinned.
  func testEditorStyleDoesNotUseTheFontManager() throws {
    let source = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Sources/FileWorkspaceCore/Highlight/EditorStyle.swift")
    let code = try String(contentsOf: source, encoding: .utf8)
      .split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
      .joined(separator: "\n")
    XCTAssertFalse(code.contains("NSFontManager"))
    XCTAssertTrue(code.contains("NSFontDescriptor(fontAttributes:"))
  }

  func testTheBoldFaceIsBold() {
    let bold = EditorStyle.font(ofSize: 13, weight: .bold, family: "Menlo")
    XCTAssertTrue(bold.fontDescriptor.symbolicTraits.contains(.bold))
  }
}

@MainActor
final class EditorTextSyncFamilyTests: XCTestCase {
  func testTheFallbackKeepsTheSeededFamilyWhateverTheFirstCharacterIs() {
    _ = NSApplication.shared
    let textView = CompositionTrackingTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
    textView.isRichText = false
    let sync = EditorTextSync(report: { _, _ in })
    let seeded = PlainTextStyler.attributedString(for: "😀 hello\n", fontSize: 13, fontFamily: "Menlo")
    sync.seed(seeded, expectedText: nil, fontSize: 13, fontFamily: "Menlo", tabSize: 4, contentGeneration: 0, in: textView)
    textView.layoutManager?.ensureLayout(for: textView.textContainer!)
    let stale = PlainTextStyler.attributedString(for: "old", fontSize: 13, fontFamily: "Menlo")
    sync.update(stale, contentGeneration: 1, expectedText: "😀 reloaded\n", in: textView)
    let atWord = textView.textStorage?.attribute(.font, at: 3, effectiveRange: nil) as? NSFont
    XCTAssertEqual(atWord?.familyName, "Menlo")
  }
}
