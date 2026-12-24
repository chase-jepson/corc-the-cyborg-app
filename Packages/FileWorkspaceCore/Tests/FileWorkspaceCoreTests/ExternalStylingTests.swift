import AppKit
import XCTest

@testable import FileWorkspaceCore

/// A real, non-rich NSTextView — configured like `CodeEditorView`'s — in an off-screen window, driven
/// through the same text-input calls an input method and the keyboard use.
@MainActor
final class ExternalStylingTests: XCTestCase {
  private var window: NSWindow!
  private var textView: NSTextView!
  private let none = NSRange(location: NSNotFound, length: 0)

  override func setUp() async throws {
    _ = NSApplication.shared
    window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 400, height: 200), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
    textView.isRichText = false
    textView.allowsUndo = true
    textView.font = EditorStyle.font(ofSize: EditorStyle.defaultFontSize)
    textView.textColor = .textColor
    window.contentView?.addSubview(textView)
    window.makeFirstResponder(textView)
  }

  override func tearDown() async throws {
    window.close()
    window = nil
    textView = nil
  }

  private func styled(_ text: String, color: NSColor = .systemRed) -> NSAttributedString {
    NSAttributedString(
      string: text,
      attributes: [.font: EditorStyle.font(ofSize: 13), .foregroundColor: color])
  }

  /// The input method has "にほ" marked (uncommitted) after "abc" when a highlight of that text
  /// lands, then commits the conversion "日本". The bytes must be "abc日本".
  func testAStyleLandingDuringIMECompositionLeavesTheCompositionIntact() {
    textView.insertText("abc", replacementRange: none)
    textView.setMarkedText(
      "にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: none)
    XCTAssertTrue(textView.hasMarkedText(), "precondition: composing")

    let applied = ExternalStyling.apply(styled("abcにほ"), to: textView)
    textView.insertText("日本", replacementRange: none)

    XCTAssertFalse(applied)
    XCTAssertEqual(textView.string, "abc日本")
  }

  /// Ending the composition changes the text, so a fresh highlight is computed — and that one lands.
  func testTheNextStyleAfterTheCompositionEndsIsApplied() {
    textView.insertText("abc", replacementRange: none)
    textView.setMarkedText(
      "にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: none)
    ExternalStyling.apply(styled("abcにほ"), to: textView)
    textView.insertText("日本", replacementRange: none)

    let applied = ExternalStyling.apply(styled("abc日本"), to: textView)

    XCTAssertTrue(applied)
    XCTAssertEqual(
      textView.textStorage?.attribute(.foregroundColor, at: 4, effectiveRange: nil) as? NSColor,
      .systemRed)
  }

  func testAStyleForTextTheUserHasTypedPastIsSkipped() {
    textView.insertText("let xy", replacementRange: none)

    XCTAssertFalse(ExternalStyling.apply(styled("let x"), to: textView))
    XCTAssertEqual(textView.string, "let xy")
  }

  func testApplyingAStyleKeepsTheSelection() {
    textView.insertText("let x = 1", replacementRange: none)
    textView.setSelectedRange(NSRange(location: 4, length: 1))

    XCTAssertTrue(ExternalStyling.apply(styled("let x = 1"), to: textView))
    XCTAssertEqual(textView.selectedRange(), NSRange(location: 4, length: 1))
  }

  /// Why the editor has no "reset typing attributes on an empty restyle" step: a non-rich text view
  /// never copies a styled run's attributes into its typing attributes, so text typed after a
  /// restyle — even into an emptied document — uses the plain font and dynamic color it was given.
  func testTypedTextKeepsThePlainTypingAttributesAfterAStyledRestyle() {
    textView.insertText("abc", replacementRange: none)
    ExternalStyling.apply(styled("abc"), to: textView)
    textView.setSelectedRange(NSRange(location: 3, length: 0))
    XCTAssertEqual(textView.typingAttributes[.foregroundColor] as? NSColor, .textColor)

    textView.selectAll(nil)
    textView.deleteBackward(nil)
    textView.insertText("z", replacementRange: none)

    XCTAssertEqual(
      textView.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor,
      .textColor)
  }

  /// A style whose text is the same only up to Unicode normalization would replace the user's bytes.
  func testAStyleInAnotherNormalizationFormIsSkipped() {
    textView.insertText("cafe\u{301}", replacementRange: none)

    XCTAssertFalse(ExternalStyling.apply(styled("caf\u{E9}"), to: textView))
    XCTAssertTrue(textView.string.utf8.elementsEqual("cafe\u{301}".utf8))
  }
}
