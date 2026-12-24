import AppKit
import XCTest

@testable import FileWorkspaceCore

/// QA pass 6 BUG-1: in the installed app, a click on the empty last line of "line one\nline two\n" — or
/// anywhere below it — left the caret on line 2 at the click's column (16), not at the end (18), so typed
/// text landed mid-word. Measured live with AX at x = 400: every y from the empty line down gave 16.
/// Off-screen, AppKit itself gets the end right, so these tests start from the selection AppKit left
/// live and pin the correction `HighlightingTextView.mouseDown` applies after it.
@MainActor
final class EmptyLastLineClickTests: XCTestCase {
  private var window: NSWindow!
  private var textView: NSTextView!

  override func tearDown() async throws {
    window?.close()
    window = nil
    try await super.tearDown()
  }

  /// A wrapped editor holding `text` at 13 pt, as the app builds it, in an off-screen window.
  private func makeEditor(_ text: String, width: CGFloat = 400) {
    _ = NSApplication.shared
    window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: width, height: 300), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    textView = NSTextView()
    textView.isRichText = false
    textView.textContainerInset = NSSize(width: 6, height: 8)
    textView.textStorage?.setAttributedString(PlainTextStyler.attributedString(for: text))
    textView.isVerticallyResizable = true
    textView.minSize = .zero
    textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    let scrollView = NSScrollView()
    scrollView.documentView = textView
    EditorViewOptions().apply(to: scrollView, replacing: nil)
    window.contentView = scrollView
    textView.layoutManager?.ensureLayout(for: textView.textContainer!)
  }

  /// The middle of line `number` (1-based, 16 pt lines), `x` points into the text.
  private func point(line number: Int, x: CGFloat = 54) -> NSPoint {
    let origin = textView.textContainerOrigin
    return NSPoint(x: origin.x + x, y: origin.y + (CGFloat(number) - 0.5) * 16)
  }

  /// A plain single click at `point`, after AppKit left the caret at `appKitCaret`.
  private func caret(clickAt point: NSPoint, appKitCaret: Int, clickCount: Int = 1,
                     modifiers: NSEvent.ModifierFlags = []) -> Int? {
    textView.setSelectedRange(NSRange(location: appKitCaret, length: 0))
    return EmptyLastLineClick.caret(afterClickAt: point, in: textView, clickCount: clickCount, modifiers: modifiers)
  }

  // MARK: - The empty last line and below it

  func testAClickOnTheEmptyLastLineGoesToTheEnd() {
    makeEditor("line one\nline two\n")

    XCTAssertEqual(caret(clickAt: point(line: 3), appKitCaret: 16), 18)
  }

  func testAClickBelowTheTextGoesToTheEnd() {
    makeEditor("line one\nline two\n")

    XCTAssertEqual(caret(clickAt: point(line: 8), appKitCaret: 16), 18)
  }

  /// QA's probe file: 32 characters, the caret left at 16 for every y from the empty line down.
  func testQAsProbeFileGoesToItsEnd() {
    makeEditor("line one\nline twqa6 saved lineo\n")

    for line in [3, 4, 6] {
      XCTAssertEqual(caret(clickAt: point(line: line), appKitCaret: 16), 32, "line \(line)")
    }
  }

  /// The empty line's band starts right under the last line of text.
  func testTheTopEdgeOfTheEmptyLineCounts() {
    makeEditor("line one\nline two\n")
    let top = NSPoint(x: point(line: 3).x, y: textView.textContainerOrigin.y + 32)

    XCTAssertEqual(caret(clickAt: top, appKitCaret: 16), 18)
  }

  /// A CRLF file's empty last line too.
  func testACRLFFileGoesToTheEnd() {
    makeEditor("line one\r\nline two\r\n")

    XCTAssertEqual(caret(clickAt: point(line: 3), appKitCaret: 17), 20)
  }

  // MARK: - Where AppKit's caret stays

  func testAClickOnALineOfTextIsLeftAlone() {
    makeEditor("line one\nline two\n")

    XCTAssertNil(caret(clickAt: point(line: 2), appKitCaret: 16))
    XCTAssertNil(caret(clickAt: point(line: 1), appKitCaret: 7))
  }

  /// No trailing line break: there is no empty line, and a click below the text keeps AppKit's column
  /// on the last line (QA's control file, CLAUDE.md: col 3 of line 3 — fine).
  func testWithoutATrailingLineBreakTheColumnIsKept() {
    makeEditor("# Agents\nqa6 agents file\nqa6 claude line")

    XCTAssertNil(caret(clickAt: point(line: 5), appKitCaret: 28))
  }

  /// A long last line wraps: a click on its second row is on text, not below it.
  func testTheWrappedRowsOfTheLastLineAreText() {
    makeEditor("short\n" + String(repeating: "word ", count: 30) + "\n", width: 200)
    let rows = textView.layoutManager!.usedRect(for: textView.textContainer!).height / 16
    XCTAssertGreaterThan(rows, 3, "the last line does not wrap")

    XCTAssertNil(caret(clickAt: point(line: 3), appKitCaret: 20))
  }

  /// Shift-click extends, ⌘/⌥-click do their own thing, a double click selects a word, and a drag
  /// selected a range: AppKit's result stands.
  func testOnlyAPlainSingleClickIsCorrected() {
    makeEditor("line one\nline two\n")
    let below = point(line: 3)

    XCTAssertNil(caret(clickAt: below, appKitCaret: 16, modifiers: .shift))
    XCTAssertNil(caret(clickAt: below, appKitCaret: 16, modifiers: .command))
    XCTAssertNil(caret(clickAt: below, appKitCaret: 16, modifiers: .option))
    XCTAssertNil(caret(clickAt: below, appKitCaret: 16, clickCount: 2))
    textView.setSelectedRange(NSRange(location: 9, length: 7))
    XCTAssertNil(EmptyLastLineClick.caret(afterClickAt: below, in: textView, clickCount: 1, modifiers: []))
  }

  /// Caps Lock is a state, not a modifier the user holds for a click.
  func testCapsLockStillCorrects() {
    makeEditor("line one\nline two\n")

    XCTAssertEqual(caret(clickAt: point(line: 3), appKitCaret: 16, modifiers: .capsLock), 18)
  }

  /// AppKit already put the caret at the end (as off-screen): nothing to do.
  func testACaretAlreadyAtTheEndIsLeftAlone() {
    makeEditor("line one\nline two\n")

    XCTAssertNil(caret(clickAt: point(line: 3), appKitCaret: 18))
  }

  /// Review L6: the full layout the check needs ran for nearly every plain click — 0.6 s on the first
  /// click into a 3.6 M-character file. A caret AppKit left anywhere but the last line of text returns
  /// before any layout.
  func testACaretOffTheLastLineLaysNothingOut() {
    makeEditor((1...2_000).map { "line \($0)" }.joined(separator: "\n") + "\n")
    textView.setSelectedRange(NSRange(location: 5, length: 0))
    var layouts = 0

    let caret = EmptyLastLineClick.caret(
      afterClickAt: point(line: 3), in: textView, clickCount: 1, modifiers: []
    ) { layoutManager, container in
      layouts += 1
      layoutManager.ensureLayout(for: container)
    }

    XCTAssertNil(caret)
    XCTAssertEqual(layouts, 0, "a click off the last line laid the whole file out")
  }

  /// The live misplacement — the caret on the last line of text — still gets its one layout and the fix.
  func testACaretOnTheLastLineIsStillCorrected() {
    makeEditor("line one\nline two\n")
    textView.setSelectedRange(NSRange(location: 16, length: 0))
    var layouts = 0

    let caret = EmptyLastLineClick.caret(
      afterClickAt: point(line: 3), in: textView, clickCount: 1, modifiers: []
    ) { layoutManager, container in
      layouts += 1
      layoutManager.ensureLayout(for: container)
    }

    XCTAssertEqual(caret, 18)
    XCTAssertEqual(layouts, 1)
  }

  /// A click while an input method is composing is the input method's: nothing moves.
  func testAClickDuringACompositionIsLeftAlone() {
    makeEditor("line one\nline two")
    textView.setSelectedRange(NSRange(location: 17, length: 0))
    textView.insertText("\n", replacementRange: textView.selectedRange())
    textView.setSelectedRange(NSRange(location: 16, length: 0))
    textView.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertTrue(textView.hasMarkedText())
    textView.setSelectedRange(NSRange(location: 16, length: 0))

    XCTAssertNil(EmptyLastLineClick.caret(afterClickAt: point(line: 3), in: textView, clickCount: 1, modifiers: []))
  }

  func testAnEmptyFileIsLeftAlone() {
    makeEditor("")

    XCTAssertNil(caret(clickAt: point(line: 2), appKitCaret: 0))
  }
}
