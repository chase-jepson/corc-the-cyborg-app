import AppKit
import XCTest

@testable import FileWorkspaceCore

/// #70 (CT-267, Chase 2026-11-12): VS Code's indentation defaults and the detection rule.
final class EditorIndentationTests: XCTestCase {
  private let standard = EditorIndentSettings()

  private func style(_ text: String, _ settings: EditorIndentSettings? = nil) -> EditorIndentStyle {
    EditorIndentation.style(for: text, settings: settings ?? standard)
  }

  // MARK: Defaults

  func testTheDefaultsAreFourSpacesWithDetectionOn() {
    XCTAssertEqual(standard.tabSize, 4)
    XCTAssertTrue(standard.insertsSpaces)
    XCTAssertTrue(standard.detectsIndentation)
    XCTAssertEqual(style("").unit, "    ")
  }

  func testAnEmptyOrUnindentedFileUsesTheSettings() {
    XCTAssertEqual(style("a\nb\n"), EditorIndentStyle(usesSpaces: true, width: 4))
    XCTAssertEqual(
      style("a\nb\n", EditorIndentSettings(tabSize: 2, insertsSpaces: false)), EditorIndentStyle(usesSpaces: false, width: 2))
  }

  // MARK: Detection

  func testAFileIndentedWithTabsKeepsTabs() {
    XCTAssertEqual(style("a {\n\tb\n\tc\n}\n"), EditorIndentStyle(usesSpaces: false, width: 4))
  }

  func testAFileIndentedWithTwoSpacesKeepsTwo() {
    XCTAssertEqual(style("a {\n  b {\n    c\n  }\n}\n"), EditorIndentStyle(usesSpaces: true, width: 2))
  }

  func testAFileIndentedWithEightSpacesKeepsEight() {
    XCTAssertEqual(style("a\n        b\nc\n        d\n"), EditorIndentStyle(usesSpaces: true, width: 8))
  }

  func testMoreTabLinesThanSpaceLinesMeansTabs() {
    XCTAssertEqual(style("a\n\tb\n\tc\n  d\n"), EditorIndentStyle(usesSpaces: false, width: 4))
  }

  func testEqualTabAndSpaceLinesFallBackToTheSettings() {
    let result = style("a\n\tb\n  c\n", EditorIndentSettings(tabSize: 3, insertsSpaces: true))
    XCTAssertEqual(result, EditorIndentStyle(usesSpaces: true, width: 3))
  }

  func testSpacesWithNoClearStepKeepTheSettingsWidth() {
    XCTAssertEqual(
      style("a\n  b\n", EditorIndentSettings(tabSize: 3)), EditorIndentStyle(usesSpaces: true, width: 2),
      "one two-space step is a clear step")
    XCTAssertEqual(
      style("  b\n  c\n", EditorIndentSettings(tabSize: 3)), EditorIndentStyle(usesSpaces: true, width: 3),
      "no step between neighbours: the setting's width")
  }

  func testDetectionOffIgnoresTheFile() {
    let off = EditorIndentSettings(tabSize: 4, insertsSpaces: true, detectsIndentation: false)
    XCTAssertEqual(style("a\n\tb\n\tc\n", off), EditorIndentStyle(usesSpaces: true, width: 4))
  }

  func testBlankLinesAndCRLFDoNotCount() {
    XCTAssertEqual(style("a\r\n\r\n  b\r\n\r\n    c\r\n"), EditorIndentStyle(usesSpaces: true, width: 2))
  }

  func testTabOverCRLFLinesIndentsEachLine() {
    let edit = tab("a\r\n\r\nb\r\n", NSRange(location: 0, length: 8))
    XCTAssertEqual(edit.replacement, "    a\r\n\r\n    b\r\n")
  }

  // MARK: Tab

  private func tab(_ text: String, _ selection: NSRange, _ indent: EditorIndentStyle? = nil) -> EditorIndentation.Edit {
    EditorIndentation.tab(in: text, selection: selection, style: indent ?? EditorIndentStyle(settings: standard))
  }

  func testTabAtTheStartOfALineInsertsFourSpaces() {
    let edit = tab("x", NSRange(location: 0, length: 0))
    XCTAssertEqual(edit.replacement, "    ")
    XCTAssertEqual(edit.selection, NSRange(location: 4, length: 0))
  }

  func testTabMovesToTheNextTabStop() {
    XCTAssertEqual(tab("ab", NSRange(location: 2, length: 0)).replacement, "  ")
    XCTAssertEqual(tab("a\nabcd", NSRange(location: 6, length: 0)).replacement, "    ")
  }

  func testTabWithInsertSpacesOffInsertsATabCharacter() {
    XCTAssertEqual(tab("x", NSRange(location: 0, length: 0), EditorIndentStyle(usesSpaces: false, width: 4)).replacement, "\t")
  }

  func testTabOverASelectionInOneLineReplacesIt() {
    let edit = tab("abc", NSRange(location: 1, length: 1))
    XCTAssertEqual(edit.range, NSRange(location: 1, length: 1))
    XCTAssertEqual(edit.replacement, "   ")
  }

  func testTabOverSeveralLinesIndentsEachButNotEmptyOnes() {
    let edit = tab("a\n\nb\nc", NSRange(location: 0, length: 4))
    XCTAssertEqual(edit.range, NSRange(location: 0, length: 5))
    XCTAssertEqual(edit.replacement, "    a\n\n    b\n")
  }

  func testASelectionThatEndsAtALineStartLeavesThatLineOut() {
    let edit = tab("a\nb\n", NSRange(location: 0, length: 4))
    XCTAssertEqual(edit.replacement, "    a\n    b\n")
    let partial = tab("a\nb\nc", NSRange(location: 0, length: 2))
    XCTAssertEqual(partial.replacement, "    a\n", "the selection ends where line b starts")
  }

  // MARK: Shift-Tab and Return

  func testBacktabTakesOffOneLevel() {
    let four = EditorIndentStyle(usesSpaces: true, width: 4)
    XCTAssertEqual(EditorIndentation.backtab(in: "      x", selection: NSRange(location: 6, length: 0), style: four).replacement, "  x")
    XCTAssertEqual(EditorIndentation.backtab(in: "  x", selection: NSRange(location: 2, length: 0), style: four).replacement, "x")
    XCTAssertEqual(EditorIndentation.backtab(in: "\tx", selection: NSRange(location: 1, length: 0), style: four).replacement, "x")
    XCTAssertEqual(EditorIndentation.backtab(in: "x", selection: NSRange(location: 0, length: 0), style: four).replacement, "x")
  }

  func testReturnKeepsTheIndentationOfTheLine() {
    XCTAssertEqual(EditorIndentation.newline(in: "    ab", selection: NSRange(location: 6, length: 0)), "\n    ")
    XCTAssertEqual(EditorIndentation.newline(in: "\t\tab", selection: NSRange(location: 4, length: 0)), "\n\t\t")
    XCTAssertEqual(EditorIndentation.newline(in: "ab", selection: NSRange(location: 2, length: 0)), "\n")
    XCTAssertEqual(
      EditorIndentation.newline(in: "    ab", selection: NSRange(location: 2, length: 0)), "\n  ",
      "a caret inside the indentation carries only the part before it")
  }
}

/// The keys on a real text view.
@MainActor
final class EditorIndentKeysTests: XCTestCase {
  private func makeView(_ text: String) -> NSTextView {
    let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
    view.isRichText = false
    view.string = text
    return view
  }

  func testTabInsertsFourSpacesByDefault() {
    let view = makeView("")
    let handled = EditorIndentKeys.handle(
      #selector(NSResponder.insertTab(_:)), in: view, style: EditorIndentStyle(settings: EditorIndentSettings()))
    XCTAssertTrue(handled)
    XCTAssertEqual(view.string, "    ")
    XCTAssertEqual(view.selectedRange(), NSRange(location: 4, length: 0))
  }

  func testTabInATabFileInsertsATabCharacter() {
    let view = makeView("\ta\n")
    view.setSelectedRange(NSRange(location: 3, length: 0))
    let style = EditorIndentation.style(for: view.string, settings: EditorIndentSettings())
    XCTAssertTrue(EditorIndentKeys.handle(#selector(NSResponder.insertTab(_:)), in: view, style: style))
    XCTAssertEqual(view.string, "\ta\n\t")
  }

  func testReturnKeepsIndentation() {
    let view = makeView("  ab")
    view.setSelectedRange(NSRange(location: 4, length: 0))
    XCTAssertTrue(
      EditorIndentKeys.handle(
        #selector(NSResponder.insertNewline(_:)), in: view, style: EditorIndentStyle(usesSpaces: true, width: 2)))
    XCTAssertEqual(view.string, "  ab\n  ")
  }

  func testShiftTabWithNothingToRemoveChangesNothing() {
    let view = makeView("x")
    XCTAssertTrue(
      EditorIndentKeys.handle(
        #selector(NSResponder.insertBacktab(_:)), in: view, style: EditorIndentStyle(usesSpaces: true, width: 4)))
    XCTAssertEqual(view.string, "x")
  }

  func testOtherKeysAndReadOnlyViewsAreLeftToAppKit() {
    let view = makeView("x")
    XCTAssertFalse(
      EditorIndentKeys.handle(
        #selector(NSResponder.moveLeft(_:)), in: view, style: EditorIndentStyle(usesSpaces: true, width: 4)))
    view.isEditable = false
    XCTAssertFalse(
      EditorIndentKeys.handle(
        #selector(NSResponder.insertTab(_:)), in: view, style: EditorIndentStyle(usesSpaces: true, width: 4)))
    XCTAssertEqual(view.string, "x")
  }
}

/// #70 (CT-262): the font family. An unknown family never crashes: it draws as today's font.
final class EditorFontFamilyTests: XCTestCase {
  func testAnInstalledFamilyIsUsed() {
    XCTAssertEqual(EditorStyle.font(ofSize: 14, family: "Menlo").familyName, "Menlo")
    XCTAssertEqual(EditorStyle.font(ofSize: 14, family: "Menlo").pointSize, 14)
  }

  func testAMissingOrBlankFamilyIsTheSystemMonospacedFont() {
    let system = EditorStyle.font(ofSize: 14)
    for family in [nil, "", "  ", "No Such Font Family 123"] {
      let font = EditorStyle.font(ofSize: 14, family: family)
      XCTAssertEqual(font.familyName, system.familyName, "\(String(describing: family))")
      XCTAssertEqual(font.pointSize, 14)
    }
  }

  func testTheStyleAndPlainTextCarryTheFamily() {
    let style = EditorStyle(appearance: .light, fontSize: 15, fontFamily: "Menlo")
    XCTAssertEqual(style.font.familyName, "Menlo")
    let plain = PlainTextStyler.attributedString(for: "x", style: style)
    XCTAssertEqual((plain.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.familyName, "Menlo")
    XCTAssertEqual(style.with(fontSize: 16).fontFamily, "Menlo")
    XCTAssertEqual(style.with(appearance: .dark).fontFamily, "Menlo")
  }

  func testTheHighlightNormalizerPutsTheFamilyOnEveryRun() {
    let source = NSMutableAttributedString(string: "let x")
    source.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 20), range: NSRange(location: 0, length: 3))
    let style = EditorStyle(appearance: .light, fontSize: 13, fontFamily: "Menlo")
    let result = HighlightNormalizer.normalized(source, style: style)
    for index in [0, 4] {
      XCTAssertEqual((result.attribute(.font, at: index, effectiveRange: nil) as? NSFont)?.familyName, "Menlo")
    }
    XCTAssertTrue(
      ((result.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.fontDescriptor.symbolicTraits ?? [])
        .contains(.bold))
  }

  @MainActor
  func testTheControllerReportsAFamilyChangeOnce() {
    let controller = EditorHighlightController(scheduler: ManualHighlightScheduler(), style: EditorStyle(appearance: .light))
    XCTAssertTrue(controller.setFontFamily("Menlo"))
    XCTAssertFalse(controller.setFontFamily("Menlo"))
    XCTAssertTrue(controller.setFontFamily(nil))
  }

  @MainActor
  func testOptionsPutTheFamilyOnTheTextView() {
    _ = NSApplication.shared
    let textView = CompositionTrackingTextView()
    textView.font = EditorStyle.font(ofSize: 13)
    let scrollView = NSScrollView()
    scrollView.documentView = textView
    let before = EditorViewOptions()
    before.apply(to: scrollView, replacing: nil)
    EditorViewOptions(fontFamily: "Menlo").apply(to: scrollView, replacing: before)
    XCTAssertEqual(textView.font?.familyName, "Menlo")
    EditorViewOptions(fontFamily: "No Such Font Family 123").apply(
      to: scrollView, replacing: EditorViewOptions(fontFamily: "Menlo"))
    XCTAssertEqual(textView.font?.familyName, EditorStyle.font(ofSize: 13).familyName, "an unknown family falls back")
  }
}
