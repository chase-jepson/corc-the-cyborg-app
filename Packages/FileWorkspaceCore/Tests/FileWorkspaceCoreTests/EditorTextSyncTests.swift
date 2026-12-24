import AppKit
import XCTest

@testable import FileWorkspaceCore

/// Forwards the text view's change notification the way `CodeEditorView.Coordinator` does.
@MainActor
private final class ForwardingDelegate: NSObject, NSTextViewDelegate {
  let sync: EditorTextSync

  init(sync: EditorTextSync) {
    self.sync = sync
  }

  func textDidChange(_ notification: Notification) {
    guard let textView = notification.object as? NSTextView else { return }
    sync.textDidChange(in: textView)
  }

  func undoManager(for view: NSTextView) -> UndoManager? {
    sync.undoManager
  }
}

/// A real `CompositionTrackingTextView` in an off-screen window, driven through the calls an input
/// method makes. A commit (insertText) posts a text change; a cancel (setMarkedText with an empty
/// string) posts none.
@MainActor
final class EditorTextSyncTests: XCTestCase {
  private var window: NSWindow!
  private var textView: CompositionTrackingTextView!
  private var sync: EditorTextSync!
  private var delegate: ForwardingDelegate!
  private var reported: [String] = []
  private var reportedGenerations: [Int] = []
  private let none = NSRange(location: NSNotFound, length: 0)

  override func setUp() async throws {
    _ = NSApplication.shared
    window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 400, height: 200), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    textView = CompositionTrackingTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
    textView.isRichText = false
    textView.allowsUndo = true
    textView.textColor = .textColor
    window.contentView?.addSubview(textView)
    window.makeFirstResponder(textView)
    sync = EditorTextSync { [unowned self] text, generation in
      reported.append(text)
      reportedGenerations.append(generation)
    }
    delegate = ForwardingDelegate(sync: sync)
    textView.delegate = delegate
    sync.attach(to: textView)
  }

  override func tearDown() async throws {
    window.close()
    window = nil
    textView = nil
    sync = nil
    delegate = nil
  }

  private func styled(_ text: String) -> NSAttributedString {
    NSAttributedString(string: text, attributes: [.foregroundColor: NSColor.systemRed])
  }

  private func cancelComposition() {
    textView.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: none)
  }

  /// A composition started over a selection replaces it; cancelling leaves the selection gone from the
  /// screen with no text change posted. The model must still learn the text on screen, or ⌘S writes
  /// back the vanished characters — and the tab never shows as dirty.
  func testCancellingACompositionThatReplacedASelectionReportsTheScreenText() {
    textView.insertText("abcxyz", replacementRange: none)
    textView.setSelectedRange(NSRange(location: 3, length: 3))
    textView.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)

    cancelComposition()

    XCTAssertFalse(textView.hasMarkedText(), "precondition: the composition ended")
    XCTAssertEqual(textView.string, "abc", "precondition: the selection is gone from the screen")
    XCTAssertEqual(reported.last, "abc")
  }

  /// A style that landed mid-composition was skipped. When the composition is cancelled no highlight
  /// is scheduled (the text is back to what the model has), so the skipped style must land now — after
  /// an appearance switch it is the only one in the new theme.
  func testAStyleSkippedDuringACompositionLandsWhenTheCompositionIsCancelled() {
    textView.insertText("abc", replacementRange: none)
    textView.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
    sync.show(styled("abc"), in: textView)
    XCTAssertEqual(
      textView.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor,
      .textColor, "precondition: skipped while composing")

    cancelComposition()

    XCTAssertEqual(textView.string, "abc")
    XCTAssertEqual(
      textView.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor,
      .systemRed)
  }

  /// `unmarkText` accepts the marked text as it stands. When that leaves the text the model already
  /// has (a reconversion committed unchanged), the model schedules no highlight, so the skipped style
  /// must land here.
  func testAStyleSkippedDuringACompositionLandsWhenTheCompositionIsAcceptedAsIs() {
    textView.insertText("abc", replacementRange: none)
    textView.setMarkedText("x", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
    sync.show(styled("abcx"), in: textView)

    textView.unmarkText()

    XCTAssertEqual(textView.string, "abcx")
    XCTAssertEqual(
      textView.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor,
      .systemRed)
  }

  func testACommittedCompositionIsReported() {
    textView.insertText("abc", replacementRange: none)
    textView.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: none)

    textView.insertText("日本", replacementRange: none)

    XCTAssertEqual(textView.string, "abc日本")
    XCTAssertEqual(reported.last, "abc日本")
  }

  func testTypingIsReportedAsItHappens() {
    textView.insertText("a", replacementRange: none)
    textView.insertText("b", replacementRange: none)

    XCTAssertEqual(reported, ["a", "ab"])
  }

  // MARK: - Adopting text replaced from outside

  /// One key event: the keystroke, then one run-loop pass (no waiting) to close its undo group.
  private func type(_ text: String) {
    textView.insertText(text, replacementRange: none)
    RunLoop.current.run(mode: .default, before: .distantPast)
  }

  func testAMovedGenerationAdoptsTheModelsTextAndKeepsTheCaret() {
    textView.insertText("LOCAL # proj\n", replacementRange: none)
    textView.setSelectedRange(NSRange(location: 3, length: 0))
    let reportedBefore = reported

    sync.update(styled("# proj\nEXTERNAL\n"), contentGeneration: 1, in: textView)

    XCTAssertEqual(textView.string, "# proj\nEXTERNAL\n")
    XCTAssertEqual(textView.selectedRange(), NSRange(location: 3, length: 0))
    XCTAssertEqual(reported, reportedBefore, "the model already has this text")
  }

  func testTheCaretIsClampedWhenTheAdoptedTextIsShorter() {
    textView.insertText("a long local line", replacementRange: none)

    sync.update(styled("short"), contentGeneration: 1, in: textView)

    XCTAssertEqual(textView.selectedRange(), NSRange(location: 5, length: 0))
  }

  /// Review L2: the caret of the replaced text can fall between the CR and the LF of the adopted text.
  /// NSTextView leaves it there, and typing split the line break ("a\rx\nb", a lone CR). It goes onto
  /// the CR instead, and typing lands before the whole break.
  func testAnAdoptedCaretNeverSplitsACRLFLineBreak() {
    textView.insertText("abcd", replacementRange: none)
    textView.setSelectedRange(NSRange(location: 2, length: 0))

    sync.update(styled("a\r\nb"), contentGeneration: 1, in: textView)
    textView.insertText("x", replacementRange: textView.selectedRange())

    XCTAssertEqual(Array(textView.string.utf8), Array("ax\r\nb".utf8))
  }

  /// A highlight for other text, or the plain seed after a keystroke, only ever restyles: an unmoved
  /// generation never replaces what the user typed.
  func testAnUnmovedGenerationNeverReplacesTheText() {
    textView.insertText("typed", replacementRange: none)

    sync.update(styled("something else"), contentGeneration: 0, in: textView)

    XCTAssertEqual(textView.string, "typed")
  }

  func testUndoAfterAnAdoptionCannotBringBackTheReplacedText() {
    type("LOCAL")
    XCTAssertTrue(sync.undoManager.canUndo, "precondition: typing is undoable")

    sync.update(styled("EXTERNAL"), contentGeneration: 1, in: textView)

    XCTAssertFalse(sync.undoManager.canUndo)
    XCTAssertFalse(textView.undoManager?.canUndo ?? true)
    XCTAssertEqual(textView.string, "EXTERNAL")
  }

  /// The composition's text belonged to the old content; it must not be committed into the new one,
  /// and nothing of the old content may be reported.
  func testAdoptingDuringACompositionDropsTheComposition() {
    textView.insertText("abc", replacementRange: none)
    textView.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: none)
    let reportedBefore = reported

    sync.update(styled("EXTERNAL"), contentGeneration: 1, in: textView)

    XCTAssertEqual(textView.string, "EXTERNAL")
    XCTAssertFalse(textView.hasMarkedText())
    XCTAssertEqual(reported, reportedBefore)
  }

  /// NSTextView posts no text change for undo or redo. The model must still get the text on screen, or
  /// ⌘S saves what the user just undid.
  func testUndoAndRedoAreReported() {
    type("A")
    type("B")
    XCTAssertEqual(reported.last, "AB", "precondition")

    window.tryToPerform(Selector(("undo:")), with: nil)
    XCTAssertEqual(textView.string, "", "precondition: ⌘Z's action undid the typing")
    XCTAssertEqual(reported.last, "")

    window.tryToPerform(Selector(("redo:")), with: nil)
    XCTAssertEqual(reported.last, "AB")
  }

  /// A report carries the content generation the screen was showing when the text was typed, so the
  /// model can refuse text typed into content it has since replaced.
  func testAReportCarriesTheGenerationTheScreenShows() {
    type("a")
    sync.update(styled("EXTERNAL"), contentGeneration: 1, in: textView)
    type("b")

    XCTAssertEqual(reportedGenerations, [0, 1])
  }

  /// The second guard against a stale styled string: content that isn't the text the model expects
  /// for the new generation is never adopted — the expected text is, plain.
  func testContentThatIsNotTheExpectedTextIsNeverAdopted() {
    textView.insertText("LOCAL", replacementRange: none)

    sync.update(styled("v1 stale"), contentGeneration: 1, expectedText: "v2 current", in: textView)

    XCTAssertEqual(textView.string, "v2 current")
    XCTAssertEqual(
      textView.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor,
      .textColor, "adopted plain")
  }

  /// Adopted plain at the editor's font size (Settings ▸ Editor), not at the 13 pt default.
  func testTheExpectedTextIsAdoptedAtTheEditorsFontSize() {
    textView.font = EditorStyle.font(ofSize: 18)
    textView.insertText("LOCAL", replacementRange: none)

    sync.update(styled("v1 stale"), contentGeneration: 1, expectedText: "v2 current", in: textView)

    let font = textView.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
    XCTAssertEqual(font?.pointSize, 18)
  }

  func testContentMatchingTheExpectedTextIsAdoptedWithItsStyle() {
    textView.insertText("LOCAL", replacementRange: none)

    sync.update(styled("v2"), contentGeneration: 1, expectedText: "v2", in: textView)

    XCTAssertEqual(
      textView.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor,
      .systemRed)
  }
}
